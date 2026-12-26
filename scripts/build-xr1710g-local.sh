#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dockerfile_hash="$(sha256sum "$repo_root/tools/docker/openwrt-build/Dockerfile" | cut -c1-12)"
image_tag="xr1710g-openwrt-builder:ubuntu-24.04-${dockerfile_hash}"
config_seed="1710.config"
dl_dir=""
ccache_dir=""
prepare_only=0
skip_download=0
skip_feeds_update=0
rebuild_image=0
in_container=0
dry_run=0
allow_dirty=0
enable_pgo=1
jobs=""

usage() {
	cat <<'USAGE_TXT'
Usage: scripts/build-xr1710g-local.sh [options]

Options:
  --config-seed <path>  Config seed path inside repo root (relative or absolute; default: 1710.config)
  --dl-dir <path>       Bind-mount shared download cache into /workspace/dl
  --ccache-dir <path>   Bind-mount shared ccache directory into /workspace/.ccache
  --prepare-only        Stop after kernel prepare and Airoha macvlan offload checks
  --skip-download       Skip `make download` (reuse populated dl/)
  --skip-feeds-update   Skip `./scripts/feeds update -a` (reuse current feeds)
  --jobs <N>            Parallel make jobs (default: nproc)
  --docker              Run inside Docker builder image (default on host)
  --in-container        Run build steps directly in current environment
  --rebuild-image       Force rebuilding the Docker builder image
  --no-pgo              Skip automated two-stage QEMU PGO+LTO rebuild for HAProxy
  --allow-dirty         Allow building with uncommitted changes to tracked files
  --dry-run             Print ordered pipeline commands without executing them
  -h, --help            Show this help message
USAGE_TXT
}

while (( $# > 0 )); do
	case "$1" in
		--config-seed)
			(( $# >= 2 )) || { echo "missing value for --config-seed" >&2; exit 2; }
			config_seed="$2"
			shift 2
			;;
		--dl-dir)
			(( $# >= 2 )) || { echo "missing value for --dl-dir" >&2; exit 2; }
			dl_dir="$2"
			shift 2
			;;
		--ccache-dir)
			(( $# >= 2 )) || { echo "missing value for --ccache-dir" >&2; exit 2; }
			ccache_dir="$2"
			shift 2
			;;
		--prepare-only)
			prepare_only=1
			shift
			;;
		--skip-download)
			skip_download=1
			shift
			;;
		--skip-feeds-update)
			skip_feeds_update=1
			shift
			;;
		--jobs)
			(( $# >= 2 )) || { echo "missing value for --jobs" >&2; exit 2; }
			jobs="$2"
			shift 2
			;;
		--docker)
			in_container=0
			shift
			;;
		--in-container)
			in_container=1
			shift
			;;
		--rebuild-image)
			rebuild_image=1
			shift
			;;
		--no-pgo)
			enable_pgo=0
			shift
			;;
		--allow-dirty)
			allow_dirty=1
			shift
			;;
		--dry-run)
			dry_run=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			echo "unknown option: $1" >&2
			usage >&2
			exit 2
			;;
	esac
done

if [[ -z "$jobs" ]]; then
	jobs="$(nproc 2>/dev/null || echo 4)"
fi
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "invalid --jobs value: $jobs" >&2; exit 2; }

repo_real="$(realpath "$repo_root")"
if [[ "$config_seed" = /* ]]; then
	seed_candidate="$config_seed"
else
	seed_candidate="$repo_root/$config_seed"
fi
[[ -f "$seed_candidate" ]] || { echo "config seed not found: $seed_candidate" >&2; exit 1; }
seed_real="$(realpath "$seed_candidate")"
case "$seed_real" in
	"$repo_real"/*)
		config_seed="${seed_real#"$repo_real"/}"
		seed_path="$repo_root/$config_seed"
		;;
	*)
		echo "ERROR: --config-seed must resolve inside repo root ($repo_real): $config_seed" >&2
		exit 1
		;;
esac

run_step() {
	if (( dry_run == 1 )); then
		printf '[DRY-RUN]'
		printf ' %q' "$@"
		printf '\n'
	else
		"$@"
	fi
}

# Enforce clean tracked worktree unless --allow-dirty is explicitly set.
if ! git -C "$repo_root" diff --quiet || ! git -C "$repo_root" diff --cached --quiet; then
	if (( dry_run == 1 )); then
		echo "[DRY-RUN] tracked files have uncommitted changes (would fail without --allow-dirty)"
	elif (( allow_dirty == 0 )); then
		echo "ERROR: tracked files have uncommitted changes; commit changes or pass --allow-dirty" >&2
		exit 1
	else
		echo "WARNING: proceeding with uncommitted tracked changes (--allow-dirty)" >&2
	fi
elif (( dry_run == 1 )); then
	echo "[DRY-RUN] tracked worktree clean"
fi
untracked_count="$(git -C "$repo_root" ls-files --others --exclude-standard | wc -l | tr -d ' ')"
if (( untracked_count > 0 )); then
	if (( dry_run == 1 )); then
		echo "[DRY-RUN] ${untracked_count} untracked file(s) present (allowed)"
	else
		echo "INFO: ${untracked_count} untracked file(s) present (allowed)" >&2
	fi
fi

if (( in_container == 0 && dry_run == 0 )); then
	if (( rebuild_image == 1 )) || ! docker image inspect "$image_tag" >/dev/null 2>&1; then
		docker build --tag "$image_tag" "$repo_root/tools/docker/openwrt-build"
	fi
	docker_args=(
		--rm
		--user "$(id -u):$(id -g)"
		--env HOME=/tmp
		--volume "$repo_root:/workspace"
		--workdir /workspace
	)
	if [[ -f "$repo_root/.git" ]]; then
		git_common_dir="$(git -C "$repo_root" rev-parse --path-format=absolute --git-common-dir)"
		if [[ -d "$git_common_dir" ]]; then
			docker_args+=(--volume "$git_common_dir:$git_common_dir:ro")
		fi
	fi
	if [[ -n "$dl_dir" ]]; then
		dl_abs="$(realpath "$dl_dir")"
		[[ -d "$dl_abs" ]] || { echo "--dl-dir does not exist: $dl_dir" >&2; exit 1; }
		mkdir -p "$repo_root/dl"
		docker_args+=(--volume "$dl_abs:/workspace/dl")
	fi
	if [[ -n "$ccache_dir" ]]; then
		cc_abs="$(realpath "$ccache_dir")"
		[[ -d "$cc_abs" ]] || { echo "--ccache-dir does not exist: $ccache_dir" >&2; exit 1; }
		mkdir -p "$repo_root/.ccache"
		docker_args+=(--volume "$cc_abs:/workspace/.ccache")
	fi
	forward_args=(
		--in-container
		--config-seed "$config_seed"
		--jobs "$jobs"
	)
	(( prepare_only == 1 )) && forward_args+=(--prepare-only)
	(( skip_download == 1 )) && forward_args+=(--skip-download)
	(( skip_feeds_update == 1 )) && forward_args+=(--skip-feeds-update)
	(( enable_pgo == 0 )) && forward_args+=(--no-pgo)
	(( allow_dirty == 1 )) && forward_args+=(--allow-dirty)
	exec docker run "${docker_args[@]}" "$image_tag" \
		bash ./scripts/build-xr1710g-local.sh "${forward_args[@]}"
fi

cd "$repo_root"

# Guard against host-polluted staging_dir/host symlinks when switching into Docker.
if [[ -L staging_dir/host/bin/ldconfig ]]; then
	ld_target="$(readlink staging_dir/host/bin/ldconfig)"
	if [[ "$ld_target" == /* && "$ld_target" != "$repo_root/"* ]]; then
		if (( dry_run == 1 )); then
			echo "[DRY-RUN] rm -rf staging_dir/host tmp/.prereq* (ldconfig -> $ld_target)"
		else
			echo "Removing host-polluted staging_dir/host (ldconfig -> $ld_target)"
			rm -rf staging_dir/host tmp/.prereq*
		fi
	fi
fi

# 1-5: import migration packages, update/install feeds, select providers, apply patches
run_step ./scripts/import-migration-packages.sh
if (( skip_feeds_update == 0 )); then
	run_step ./scripts/feeds update -a
fi
run_step ./scripts/feeds install -a
if [[ -f scripts/fix-stale-golang-host.sh ]]; then
	run_step bash scripts/fix-stale-golang-host.sh
fi
if (( dry_run == 1 )); then
	echo "[DRY-RUN] FEED_PATCHES_STRICT=1 bash scripts/select-feed-providers.sh"
	echo "[DRY-RUN] FEED_PATCHES_STRICT=1 bash scripts/apply-feed-patches.sh"
else
	FEED_PATCHES_STRICT=1 bash scripts/select-feed-providers.sh
	FEED_PATCHES_STRICT=1 bash scripts/apply-feed-patches.sh
fi

# 6: pre-config validation tests
run_step ./tests/validate-config-selection.sh
run_step ./tests/validate-migration-package-imports.sh
run_step python3 tests/validate-xr1710g-layout.py --config-seed "$config_seed"
run_step sh scripts/check-pon-link-watchdog.sh
run_step ./tests/validate-xr1710g-wifi-defaults.sh

# 7: configure and stamp build version (Asia/Shanghai)
run_step cp "$seed_path" .config
run_step make defconfig
build_date="$(TZ=Asia/Shanghai git show -s --format=%cd --date=format-local:%Y%m%d HEAD)"
repo_commit="$(git rev-parse --short=8 HEAD)"
build_id="${build_date}-${repo_commit}"
if (( dry_run == 1 )); then
	echo "[DRY-RUN] BUILD_DATE=$build_date BUILD_ID=$build_id REPO_COMMIT=$repo_commit VERSION_NUMBER=$build_id VERSION_CODE=$build_id bash scripts/set-build-version.sh .config"
else
	BUILD_DATE="$build_date" \
	BUILD_ID="$build_id" \
	REPO_COMMIT="$repo_commit" \
	VERSION_NUMBER="$build_id" \
	VERSION_CODE="$build_id" \
	bash scripts/set-build-version.sh .config
fi

# 8: post-config gates
run_step ./scripts/validate-config-selection.sh "$seed_path" .config
run_step bash scripts/check-distfeeds.sh
run_step bash scripts/check-gemtek-profile-isolation.sh --config .config

# 9: optional source download
if (( skip_download == 0 )); then
	if (( dry_run == 1 )); then
		echo "[DRY-RUN] make download -j$jobs BUILD_LOG=1 2>&1 | tee download.log"
	else
		make download -j"$jobs" BUILD_LOG=1 2>&1 | tee download.log
	fi
fi

# 10: fail-fast kernel prepare and Airoha macvlan offload gate
if (( dry_run == 1 )); then
	echo "[DRY-RUN] make target/linux/prepare -j$jobs BUILD_LOG=1 2>&1 | tee kernel-prepare.log"
	echo "[DRY-RUN] ./scripts/check-airoha-macvlan-offload.sh build_dir/target-aarch64_cortex-a53_musl/linux-airoha_an7581/linux-*"
else
	make target/linux/prepare -j"$jobs" BUILD_LOG=1 2>&1 | tee kernel-prepare.log
	kernel_dirs=(build_dir/target-aarch64_cortex-a53_musl/linux-airoha_an7581/linux-*)
	if [[ ${#kernel_dirs[@]} -ne 1 || ! -d "${kernel_dirs[0]}" ]]; then
		echo "Expected exactly one prepared kernel directory, found: ${kernel_dirs[*]}" >&2
		exit 1
	fi
	./scripts/check-airoha-macvlan-offload.sh "${kernel_dirs[0]}"
fi

if (( prepare_only == 1 )); then
	echo "PREPARE_AND_GATES_PASS"
	exit 0
fi

# 11: full build and artifact validation
if (( dry_run == 1 )); then
	echo "[DRY-RUN] make -j$jobs world BUILD_LOG=1 2>&1 | tee build.log"
	if (( enable_pgo == 1 )); then
		echo "[DRY-RUN] ./scripts/pgo-haproxy.sh --jobs $jobs"
	fi
	echo "[DRY-RUN] CONFIG_SEED=$seed_path ./scripts/validate-migration-firmware.sh"
	echo "[DRY-RUN] bash scripts/check-firmware-artifacts.sh --config .config --directory bin/targets/airoha/an7581"
else
	make -j"$jobs" world BUILD_LOG=1 2>&1 | tee build.log
	if (( enable_pgo == 1 )); then
		./scripts/pgo-haproxy.sh --jobs "$jobs"
	fi
	CONFIG_SEED="$seed_path" ./scripts/validate-migration-firmware.sh
	bash scripts/check-firmware-artifacts.sh --config .config --directory bin/targets/airoha/an7581
fi
