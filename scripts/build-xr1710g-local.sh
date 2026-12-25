#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
image_tag="xr1710g-openwrt-builder:ubuntu-24.04"
config_seed="1710.config"
prepare_only=0
skip_download=0
rebuild_image=0
in_container=0
dry_run=0
jobs=""

usage() {
	cat <<'EOF'
Usage: scripts/build-xr1710g-local.sh [options]

Options:
  --config-seed <path>  Config seed relative to repo root or absolute (default: 1710.config)
  --prepare-only        Stop after kernel prepare and Airoha macvlan offload checks
  --skip-download       Skip `make download` (reuse populated dl/)
  --jobs <N>            Parallel make jobs (default: nproc)
  --docker              Run inside Docker builder image (default on host)
  --in-container        Run build steps directly in current environment
  --rebuild-image       Force rebuilding the Docker builder image
  --dry-run             Print ordered pipeline commands without executing them
  -h, --help            Show this help message
EOF
}

while (( $# > 0 )); do
	case "$1" in
		--config-seed)
			(( $# >= 2 )) || { echo "missing value for --config-seed" >&2; exit 2; }
			config_seed="$2"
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

if [[ ! "$jobs" =~ ^[1-9][0-9]*$ ]]; then
	echo "invalid --jobs value: $jobs" >&2
	exit 2
fi

if [[ "$config_seed" = /* ]]; then
	seed_path="$config_seed"
else
	seed_path="$repo_root/$config_seed"
fi

if [[ ! -f "$seed_path" ]]; then
	echo "config seed not found: $seed_path" >&2
	exit 1
fi

run_step() {
	if (( dry_run == 1 )); then
		printf '[DRY-RUN]'
		printf ' %q' "$@"
		printf '\n'
	else
		"$@"
	fi
}

if (( in_container == 0 && dry_run == 0 )); then
	if (( rebuild_image == 1 )) || ! docker image inspect "$image_tag" >/dev/null 2>&1; then
		docker build --tag "$image_tag" "$repo_root/tools/docker/openwrt-build"
	fi
	forward_args=(
		--in-container
		--config-seed "$config_seed"
		--jobs "$jobs"
	)
	if (( prepare_only == 1 )); then
		forward_args+=(--prepare-only)
	fi
	if (( skip_download == 1 )); then
		forward_args+=(--skip-download)
	fi
	exec docker run --rm \
		--user "$(id -u):$(id -g)" \
		--env HOME=/tmp \
		--volume "$repo_root:/workspace" \
		--workdir /workspace \
		"$image_tag" \
		bash ./scripts/build-xr1710g-local.sh "${forward_args[@]}"
fi

cd "$repo_root"

# 1-5: import migration packages, update/install feeds, select providers, apply patches
run_step ./scripts/import-migration-packages.sh
run_step ./scripts/feeds update -a
run_step ./scripts/feeds install -a
run_step bash scripts/fix-stale-golang-host.sh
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
run_step python3 tests/validate-xr1710g-layout.py
run_step sh scripts/check-pon-link-watchdog.sh

# 7: configure and stamp build version (Asia/Shanghai)
run_step cp "$seed_path" .config
run_step make defconfig
build_date="$(TZ=Asia/Shanghai date +'%Y%m%d')"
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
	echo "[DRY-RUN] CONFIG_SEED=$seed_path ./scripts/validate-migration-firmware.sh"
	echo "[DRY-RUN] bash scripts/check-firmware-artifacts.sh --config .config --directory bin/targets/airoha/an7581"
else
	make -j"$jobs" world BUILD_LOG=1 2>&1 | tee build.log
	CONFIG_SEED="$seed_path" ./scripts/validate-migration-firmware.sh
	bash scripts/check-firmware-artifacts.sh --config .config --directory bin/targets/airoha/an7581
fi
