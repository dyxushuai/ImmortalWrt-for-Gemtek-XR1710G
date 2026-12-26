#!/usr/bin/env bash
# Two-stage offline qemu-aarch64 GCC PGO+LTO builder for HAProxy on XR1710G.
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
staging_dir=""
build_dir=""
out_binary=""
jobs=""
min_gcda=100
dry_run=0

usage() {
	cat <<'USAGE_TXT'
Usage: scripts/pgo-haproxy.sh [options]

Options:
  --jobs <N>           Parallel make jobs (default: nproc)
  --repo-root <dir>    Firmware repo root (default: parent of scripts/)
  --staging-dir <dir>  OpenWrt staging_dir (default: <repo-root>/staging_dir)
  --build-dir <dir>    OpenWrt build_dir (default: <repo-root>/build_dir)
  --out-binary <path>  Write stripped PGO binary here and skip OpenWrt repack
  --min-gcda <N>       Minimum required .gcda files from QEMU sampling (default: 100)
  --dry-run            Print planned steps without building
  -h, --help           Show this help message
USAGE_TXT
}

while (( $# > 0 )); do
	case "$1" in
		--jobs)
			(( $# >= 2 )) || { echo "missing value for --jobs" >&2; exit 2; }
			jobs="$2"; shift 2 ;;
		--repo-root)
			(( $# >= 2 )) || { echo "missing value for --repo-root" >&2; exit 2; }
			repo_root="$2"; shift 2 ;;
		--staging-dir)
			(( $# >= 2 )) || { echo "missing value for --staging-dir" >&2; exit 2; }
			staging_dir="$2"; shift 2 ;;
		--build-dir)
			(( $# >= 2 )) || { echo "missing value for --build-dir" >&2; exit 2; }
			build_dir="$2"; shift 2 ;;
		--out-binary)
			(( $# >= 2 )) || { echo "missing value for --out-binary" >&2; exit 2; }
			out_binary="$2"; shift 2 ;;
		--min-gcda)
			(( $# >= 2 )) || { echo "missing value for --min-gcda" >&2; exit 2; }
			min_gcda="$2"; shift 2 ;;
		--dry-run)
			dry_run=1; shift ;;
		-h|--help)
			usage; exit 0 ;;
		*)
			echo "unknown option: $1" >&2
			usage >&2
			exit 2 ;;
	esac
done

repo_root="$(realpath "$repo_root")"
staging_dir="${staging_dir:-$repo_root/staging_dir}"
build_dir="${build_dir:-$repo_root/build_dir}"
jobs="${jobs:-$(nproc 2>/dev/null || echo 4)}"
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "invalid --jobs: $jobs" >&2; exit 2; }
[[ "$min_gcda" =~ ^[1-9][0-9]*$ ]] || { echo "invalid --min-gcda: $min_gcda" >&2; exit 2; }

if (( dry_run == 1 )); then
	echo "[DRY-RUN] pgo-haproxy: repo=$repo_root staging=$staging_dir build=$build_dir jobs=$jobs min_gcda=$min_gcda out=${out_binary:-<in-tree-repack>}"
	echo "[DRY-RUN] 1. Stage-1 compile HAProxy with -O2 -mcpu=cortex-a53+crc -flto=auto -fprofile-generate"
	echo "[DRY-RUN] 2. Sample HTTP+TCP traffic under qemu-aarch64 with LD_LIBRARY_PATH=<root-airoha>, stop via SIGUSR1, assert >=$min_gcda .gcda files"
	echo "[DRY-RUN] 3. Stage-2 compile with -fprofile-use -fprofile-correction; fail closed on coverage-mismatch>0 or __gcov_init present"
	if [[ -n "$out_binary" ]]; then
		echo "[DRY-RUN] 4. Strip and write PGO binary to $out_binary"
	else
		echo "[DRY-RUN] 4. Replace HAProxy binary, clear ipkg/.pkgdir/.apk, and run make package/feeds/packages/haproxy/install, package/install, target/install"
	fi
	exit 0
fi

tc_matches=("$staging_dir"/toolchain-aarch64_cortex-a53_gcc-*_musl)
tc_dir=""
if (( ${#tc_matches[@]} == 1 )) && [[ -d "${tc_matches[0]}" ]]; then
	tc_dir="${tc_matches[0]}"
elif (( ${#tc_matches[@]} > 1 )); then
	for cfg_candidate in "$repo_root/.config" "$(dirname "$staging_dir")/.config"; do
		if [[ -f "$cfg_candidate" ]]; then
			cfg_gcc="$(awk -F'"' '/^CONFIG_GCC_VERSION=/{print $2; exit}' "$cfg_candidate" || true)"
			if [[ -n "$cfg_gcc" && -d "$staging_dir/toolchain-aarch64_cortex-a53_gcc-${cfg_gcc}_musl" ]]; then
				tc_dir="$staging_dir/toolchain-aarch64_cortex-a53_gcc-${cfg_gcc}_musl"
				break
			fi
		fi
	done
	if [[ -z "$tc_dir" ]]; then
		tc_dir="$(printf '%s\n' "${tc_matches[@]}" | sort -V | tail -n 1)"
	fi
fi
[[ -n "$tc_dir" && -d "$tc_dir" ]] || { echo "no toolchain dir found under $staging_dir" >&2; exit 1; }
echo "Using toolchain: $tc_dir"

tgt_dir="$staging_dir/target-aarch64_cortex-a53_musl"
root_fs="$build_dir/target-aarch64_cortex-a53_musl/root-airoha"
hp_matches=("$build_dir"/target-aarch64_cortex-a53_musl/haproxy-ssl/haproxy-*)
(( ${#hp_matches[@]} == 1 )) && [[ -d "${hp_matches[0]}" ]] || { echo "expected 1 haproxy source dir, found: ${hp_matches[*]}" >&2; exit 1; }
hp_src_dir="${hp_matches[0]}"

[[ -e "$root_fs/lib/ld-musl-aarch64.so.1" ]] || { echo "missing musl loader in $root_fs" >&2; exit 1; }
command -v qemu-aarch64 >/dev/null || { echo "qemu-aarch64 not found on PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found on PATH" >&2; exit 1; }

export STAGING_DIR="$tgt_dir"
export PATH="$tc_dir/bin:$PATH"
for tool in \
	aarch64-openwrt-linux-musl-gcc \
	aarch64-openwrt-linux-musl-gcc-ar \
	aarch64-openwrt-linux-musl-nm \
	aarch64-openwrt-linux-musl-strip \
	aarch64-openwrt-linux-musl-size; do
	command -v "$tool" >/dev/null || { echo "missing toolchain binary: $tool" >&2; exit 1; }
done

CC=aarch64-openwrt-linux-musl-gcc
AR=aarch64-openwrt-linux-musl-gcc-ar
NM=aarch64-openwrt-linux-musl-nm
STRIP=aarch64-openwrt-linux-musl-strip
SIZE=aarch64-openwrt-linux-musl-size

if [[ -f "$hp_src_dir/VERSION" ]]; then
	hp_ver="$(tr -d '[:space:]' < "$hp_src_dir/VERSION")"
else
	hp_ver="$(basename "$hp_src_dir")"
	hp_ver="${hp_ver#haproxy-}"
fi
hp_rel="1"
if [[ -f "$repo_root/feeds/packages/net/haproxy/Makefile" ]]; then
	parsed_rel="$(awk -F':=' '/^PKG_RELEASE:=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' "$repo_root/feeds/packages/net/haproxy/Makefile")"
	[[ -n "$parsed_rel" ]] && hp_rel="$parsed_rel"
fi
if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
	verdate="$(date -u -d "@$SOURCE_DATE_EPOCH" '+%Y/%m/%d')"
else
	verdate="$(date -u '+%Y/%m/%d')"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/xr1710g-haproxy-pgo.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/gcda"
cp -a "$hp_src_dir" "$work/src"

BASE_CFLAGS="-pipe -fno-caller-saves -fno-plt -Wformat -Werror=format-security -fstack-protector -D_FORTIFY_SOURCE=1 -fno-strict-aliasing -Wdeclaration-after-statement -Wno-unused-label -Wno-sign-compare -Wno-unused-parameter -Wno-clobbered -Wno-missing-field-initializers -Wno-cast-function-type -Wno-address-of-packed-member -Wtype-limits -Wshift-negative-value -Wshift-overflow=2 -Wduplicated-cond -Wnull-dereference -fwrapv -fasynchronous-unwind-tables -Wno-null-dereference -I$tgt_dir/usr/include"
BASE_LDFLAGS="-L$tgt_dir/usr/lib -L$tgt_dir/lib -Wl,-rpath-link=$tgt_dir/usr/lib:$tgt_dir/lib -Wl,-z,max-page-size=4096 -Wl,-z,now -Wl,-z,relro -Wl,-z,pack-relative-relocs"
COMMON_ARGS=(
	TARGET=linux-musl
	CC="$CC" LD="$CC" AR="$AR"
	PCREDIR="$tgt_dir/usr/"
	USE_LUA=1 LUA_LIB_NAME=lua5.4
	LUA_INC="$tgt_dir/usr/include/lua5.4"
	LUA_LIB="$tgt_dir/usr/lib"
	USE_ZLIB=1 USE_PCRE2=1 USE_PCRE2_JIT=1
	USE_LIBATOMIC=1 USE_PROMEX=1
	USE_OPENSSL=1 ADDLIB="-lcrypto -lm" USE_QUIC=1
	VERSION="$hp_ver" SUBVERS="-$hp_rel" VERDATE="$verdate" IGNOREGIT=1
)

echo "=== [1/4] Stage-1 PGO instrumented build (haproxy $hp_ver-$hp_rel) ==="
OPT_GEN="-O2 -mcpu=cortex-a53+crc -flto=auto -fprofile-generate=$work/gcda"
make -C "$work/src" clean >/dev/null
make -C "$work/src" -j"$jobs" "${COMMON_ARGS[@]}" \
	OPT_CFLAGS="$OPT_GEN" \
	CFLAGS="$BASE_CFLAGS $OPT_GEN" \
	LDFLAGS="$BASE_LDFLAGS $OPT_GEN" \
	>"$work/stage1.log" 2>&1 || { tail -n 40 "$work/stage1.log" >&2; exit 1; }
cp "$work/src/haproxy" "$work/haproxy-pgo-gen"

echo "=== [2/4] Offline qemu-aarch64 profile sampling ==="
python3 - "$root_fs" "$work/haproxy-pgo-gen" "$work" <<'PY'
import signal, socket, subprocess, sys, threading, time
from pathlib import Path

root_fs, hp_bin, work_dir = sys.argv[1], sys.argv[2], Path(sys.argv[3])

def pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])

echo_port = pick_free_port()
http_port = pick_free_port()
tcp_port = pick_free_port()
cfg_path = work_dir / "qemu-bench.cfg"
cfg_path.write_text(
    f"""global
    nbthread 1
    maxconn 4096

defaults
    timeout connect 5s
    timeout client 30s
    timeout server 30s

frontend bench_http
    bind 127.0.0.1:{http_port}
    mode http
    option http-keep-alive
    acl is_api path_beg /api/
    acl has_req hdr(X-Req-Id) -m found
    http-request set-header X-Matched 1 if is_api has_req
    http-request return status 200 content-type text/plain hdr X-Bench hit string "OK-BENCH\\n"

listen bench_tcp
    bind 127.0.0.1:{tcp_port}
    mode tcp
    server echo 127.0.0.1:{echo_port}
""",
    encoding="utf-8",
)

stop_echo = threading.Event()
def echo_conn(conn: socket.socket) -> None:
    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    try:
        while not stop_echo.is_set():
            data = conn.recv(16384)
            if not data:
                break
            conn.sendall(data)
    except OSError:
        pass
    finally:
        conn.close()

def echo_srv() -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", echo_port))
    srv.listen(128)
    srv.settimeout(0.2)
    while not stop_echo.is_set():
        try:
            c, _ = srv.accept()
        except socket.timeout:
            continue
        except OSError:
            break
        threading.Thread(target=echo_conn, args=(c,), daemon=True).start()
    srv.close()

srv_th = threading.Thread(target=echo_srv, daemon=True)
srv_th.start()

hp_log_path = work_dir / "qemu-hp.log"
hp_log = hp_log_path.open("w", encoding="utf-8")
hp = subprocess.Popen(
    [
        "qemu-aarch64",
        "-L", root_fs,
        "-E", f"LD_LIBRARY_PATH={root_fs}/usr/lib:{root_fs}/lib",
        hp_bin, "-f", str(cfg_path),
    ],
    stdout=hp_log, stderr=subprocess.STDOUT,
)
try:
    for _ in range(100):
        try:
            with socket.create_connection(("127.0.0.1", http_port), timeout=0.5):
                break
        except OSError:
            if hp.poll() is not None:
                raise RuntimeError(f"qemu haproxy exited early (rc={hp.returncode}):\n{hp_log_path.read_text()}")
            time.sleep(0.1)
    else:
        raise RuntimeError("qemu haproxy did not bind http port")

    http_ok = 0
    tcp_ok = 0
    errors: list[BaseException] = []
    lock = threading.Lock()

    def http_w(wid: int, n_reqs: int) -> None:
        global http_ok
        ok = 0
        try:
            with socket.create_connection(("127.0.0.1", http_port), timeout=10) as s:
                s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                for i in range(n_reqs):
                    s.sendall(
                        f"GET /api/train HTTP/1.1\r\nHost: bench\r\nX-Req-Id: {wid}-{i}\r\nConnection: keep-alive\r\n\r\n".encode()
                    )
                    buf = b""
                    while b"OK-BENCH\n" not in buf:
                        chunk = s.recv(4096)
                        if not chunk:
                            raise RuntimeError("HTTP EOF")
                        buf += chunk
                    ok += 1
        except BaseException as exc:
            with lock:
                errors.append(exc)
        with lock:
            http_ok += ok

    def tcp_w(wid: int, n_msgs: int) -> None:
        global tcp_ok
        ok = 0
        payload = f"{wid:04d}".encode() + b"A" * 252
        try:
            with socket.create_connection(("127.0.0.1", tcp_port), timeout=10) as s:
                s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                for _ in range(n_msgs):
                    s.sendall(payload)
                    got = b""
                    while len(got) < 256:
                        chunk = s.recv(256 - len(got))
                        if not chunk:
                            raise RuntimeError("TCP EOF")
                        got += chunk
                    if got != payload:
                        raise RuntimeError("TCP echo mismatch")
                    ok += 1
        except BaseException as exc:
            with lock:
                errors.append(exc)
        with lock:
            tcp_ok += ok

    t0 = time.monotonic()
    ths = [threading.Thread(target=http_w, args=(i, 400)) for i in range(16)]
    for t in ths: t.start()
    for t in ths: t.join()
    t1 = time.monotonic()
    ths = [threading.Thread(target=tcp_w, args=(i, 400)) for i in range(16)]
    for t in ths: t.start()
    for t in ths: t.join()
    t2 = time.monotonic()
    if errors:
        raise RuntimeError(f"QEMU training errors ({len(errors)}): {errors[0]}")
    print(f"QEMU sampling complete: http_ok={http_ok} ({t1-t0:.2f}s), tcp_ok={tcp_ok} ({t2-t1:.2f}s)")
finally:
    hp.send_signal(signal.SIGUSR1)
    try:
        hp.wait(timeout=15)
    except subprocess.TimeoutExpired:
        hp.terminate()
        hp.wait(timeout=5)
    hp_log.close()
    stop_echo.set()
    srv_th.join(timeout=2)
PY

gcda_count="$(find "$work/gcda" -type f -name '*.gcda' | wc -l | tr -d ' ')"
echo "Collected gcda_count=$gcda_count"
if (( gcda_count < min_gcda )); then
	echo "ERROR: expected >= $min_gcda .gcda files, got $gcda_count" >&2
	exit 1
fi

echo "=== [3/4] Stage-2 PGO+LTO build and fail-closed verification ==="
OPT_USE="-O2 -mcpu=cortex-a53+crc -flto=auto -fprofile-use=$work/gcda -fprofile-correction"
make -C "$work/src" clean >/dev/null
make -C "$work/src" -j"$jobs" "${COMMON_ARGS[@]}" \
	OPT_CFLAGS="$OPT_USE" \
	CFLAGS="$BASE_CFLAGS $OPT_USE" \
	LDFLAGS="$BASE_LDFLAGS $OPT_USE" \
	>"$work/stage2.log" 2>&1 || { tail -n 40 "$work/stage2.log" >&2; exit 1; }

mismatch_count="$(grep -c 'coverage-mismatch' "$work/stage2.log" || true)"
missing_count="$(grep -c 'missing-profile' "$work/stage2.log" || true)"
echo "Stage-2 warnings: coverage-mismatch=$mismatch_count, missing-profile=$missing_count"
if (( mismatch_count > 0 )); then
	echo "ERROR: Stage-2 build had $mismatch_count coverage-mismatch warning(s)" >&2
	grep 'coverage-mismatch' "$work/stage2.log" >&2
	exit 1
fi

gcov_nm="$("$NM" "$work/src/haproxy" | grep -c '__gcov_init' || true)"
if (( gcov_nm > 0 )) || grep -aFq '__gcov_init' "$work/src/haproxy"; then
	echo "ERROR: Stage-2 HAProxy binary still contains __gcov_init (nm=$gcov_nm)" >&2
	exit 1
fi

echo "=== [4/4] Install / repack ==="
if [[ -n "$out_binary" ]]; then
	mkdir -p "$(dirname "$out_binary")"
	cp "$work/src/haproxy" "$out_binary"
	"$STRIP" "$out_binary"
	if grep -aFq '__gcov_init' "$out_binary"; then
		echo "ERROR: stripped output still contains __gcov_init" >&2
		exit 1
	fi
	"$SIZE" "$out_binary"
	echo "PGO_HAPROXY_STANDALONE_PASS: $out_binary"
	exit 0
fi

cp "$work/src/haproxy" "$hp_src_dir/haproxy"
touch "$hp_src_dir/.built" "$hp_src_dir/.built_check"
rm -rf "$hp_src_dir/ipkg-aarch64_cortex-a53/haproxy" "$hp_src_dir/.pkgdir/haproxy" "$hp_src_dir/.pkgdir/haproxy.installed"
rm -f "$repo_root"/bin/packages/aarch64_cortex-a53/packages/haproxy-*.apk
make -C "$repo_root" package/feeds/packages/haproxy/install -j"$jobs"
make -C "$repo_root" package/install -j"$jobs"
make -C "$repo_root" target/install -j"$jobs"
echo "PGO_HAPROXY_REPACK_PASS"
