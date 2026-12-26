#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
validator="$repo_root/scripts/validate-config-selection.sh"
work_dir="$(mktemp -d)"

cleanup() {
	rm -rf -- "$work_dir"
}
trap cleanup EXIT

cat >"$work_dir/config.seed" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_PACKAGE_beta=y
# CONFIG_PACKAGE_gamma is not set
EOF

cat >"$work_dir/config.missing" <<'EOF'
CONFIG_PACKAGE_alpha=y
# CONFIG_PACKAGE_beta is not set
# CONFIG_PACKAGE_gamma is not set
EOF

if "$validator" "$work_dir/config.seed" "$work_dir/config.missing" \
	>"$work_dir/missing.stdout" 2>"$work_dir/missing.stderr"; then
	echo "Expected missing package selection to fail validation" >&2
	exit 1
fi

grep -Fqx \
	"Selected config is missing: CONFIG_PACKAGE_beta=y" \
	"$work_dir/missing.stderr"

cat >"$work_dir/config.complete" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_PACKAGE_beta=y
# CONFIG_PACKAGE_gamma is not set
EOF

"$validator" "$work_dir/config.seed" "$work_dir/config.complete"

cat >"$work_dir/config.forbidden" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_PACKAGE_beta=y
CONFIG_PACKAGE_luci-ssl=y
# CONFIG_PACKAGE_gamma is not set
EOF

if "$validator" "$work_dir/config.seed" "$work_dir/config.forbidden" \
	>"$work_dir/forbidden.stdout" 2>"$work_dir/forbidden.stderr"; then
	echo "Expected forbidden package selection to fail validation" >&2
	exit 1
fi

grep -Fqx \
	"Forbidden package config is enabled: CONFIG_PACKAGE_luci-ssl=y" \
	"$work_dir/forbidden.stderr"

cat >"$work_dir/config.opt.seed" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_DEVEL=y
CONFIG_TARGET_OPTIONS=y
CONFIG_TARGET_OPTIMIZATION="-O2 -pipe -mcpu=cortex-a53+crc"
# CONFIG_USE_LTO is not set
EOF

cat >"$work_dir/config.opt.missing_target_opts" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_DEVEL=y
# CONFIG_TARGET_OPTIONS is not set
CONFIG_TARGET_OPTIMIZATION="-O2 -pipe -mcpu=cortex-a53+crc"
# CONFIG_USE_LTO is not set
EOF

if "$validator" "$work_dir/config.opt.missing_target_opts" "$work_dir/config.opt.missing_target_opts" >"$work_dir/opt_req.stdout" 2>"$work_dir/opt_req.stderr"; then
	echo "Expected missing CONFIG_TARGET_OPTIONS=y to fail validation" >&2
	exit 1
fi
grep -Fqx 'Custom CONFIG_TARGET_OPTIMIZATION requires CONFIG_TARGET_OPTIONS=y in seed config' "$work_dir/opt_req.stderr"

cat >"$work_dir/config.opt.bad" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_DEVEL=y
CONFIG_TARGET_OPTIONS=y
CONFIG_TARGET_OPTIMIZATION="-Os -pipe -mcpu=cortex-a53"
# CONFIG_USE_LTO is not set
EOF

if "$validator" "$work_dir/config.opt.seed" "$work_dir/config.opt.bad" >"$work_dir/opt.stdout" 2>"$work_dir/opt.stderr"; then
	echo "Expected drifted CONFIG_TARGET_OPTIMIZATION to fail validation" >&2
	exit 1
fi
grep -Fqx 'Selected optimization config is missing: CONFIG_TARGET_OPTIMIZATION="-O2 -pipe -mcpu=cortex-a53+crc"' "$work_dir/opt.stderr"

cat >"$work_dir/config.lto.bad" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_DEVEL=y
CONFIG_TARGET_OPTIONS=y
CONFIG_TARGET_OPTIMIZATION="-O2 -pipe -mcpu=cortex-a53+crc"
CONFIG_USE_LTO=y
EOF

if "$validator" "$work_dir/config.opt.seed" "$work_dir/config.lto.bad" >"$work_dir/lto.stdout" 2>"$work_dir/lto.stderr"; then
	echo "Expected forbidden CONFIG_USE_LTO=y to fail validation" >&2
	exit 1
fi
grep -Fqx 'Forbidden global LTO is enabled: CONFIG_USE_LTO=y' "$work_dir/lto.stderr"

cat >"$work_dir/config.opt.ok" <<'EOF'
CONFIG_PACKAGE_alpha=y
CONFIG_DEVEL=y
CONFIG_TARGET_OPTIONS=y
CONFIG_TARGET_OPTIMIZATION="-O2 -pipe -mcpu=cortex-a53+crc"
# CONFIG_USE_LTO is not set
EOF
"$validator" "$work_dir/config.opt.seed" "$work_dir/config.opt.ok"
