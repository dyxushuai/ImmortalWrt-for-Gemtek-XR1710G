#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target_dir="$repo_root/bin/targets/airoha/an7581"
package_dir="$repo_root/bin/packages/aarch64_cortex-a53/base"

"$repo_root/scripts/validate-migration-package-imports.sh"

config_seed="${CONFIG_SEED:-$repo_root/1710.config}"
"$repo_root/scripts/validate-config-selection.sh" \
	"$config_seed" \
	"$repo_root/.config"

python3 "$repo_root/tests/validate-xr1710g-layout.py" --config-seed "$config_seed"
"$repo_root/tests/validate-xr1710g-wifi-defaults.sh"

firmware=("$target_dir"/*-gemtek_xr1710g-squashfs-sysupgrade.itb)
manifests=("$target_dir"/*-gemtek_xr1710g.manifest)

if [[ ${#firmware[@]} -ne 1 || ! -f "${firmware[0]}" ]]; then
	echo "Expected exactly one XR1710G sysupgrade image" >&2
	exit 1
fi

if [[ ${#manifests[@]} -ne 1 || ! -f "${manifests[0]}" ]]; then
	echo "Expected exactly one XR1710G package manifest" >&2
	exit 1
fi

kernel_configs=("$repo_root"/build_dir/target-aarch64_cortex-a53_musl/linux-airoha_an7581/linux-*/.config)
if [[ ${#kernel_configs[@]} -ne 1 || ! -f "${kernel_configs[0]}" ]]; then
	echo "Expected exactly one prepared XR1710G kernel config" >&2
	exit 1
fi
"$repo_root/scripts/check-airoha-macvlan-offload.sh" "${kernel_configs[0]%/.config}"
bash "$repo_root/scripts/check-gemtek-profile-isolation.sh" \
	--config "$repo_root/.config" --kernel-config "${kernel_configs[0]}" \
	--manifest "${manifests[0]}"

required_packages=(
	ddns-go
	ddns-scripts
	ddns-scripts-aliyun
	ddns-scripts-cloudflare
	ddns-scripts-dnspod
	ddns-scripts-services
	dropbear
	fit-check-sign
	flock
	haproxy
	htop
	kmod-macvlan
	kmod-nft-offload
	luci-app-airoha-fancontrol
	luci-app-airoha-npu
	luci-app-ddns
	luci-app-ddns-go
	luci-app-mwan3
	luci-app-mwan3helper
	luci-i18n-airoha-fancontrol-zh-cn
	luci-i18n-airoha-npu-zh-cn
	luci-i18n-ddns-go-zh-cn
	luci-i18n-ddns-zh-cn
	luci-i18n-mwan3-zh-cn
	luci-i18n-mwan3helper-zh-cn
	mwan3
	pdnsd-alt
	ppp-mod-pppoe
	uhttpd
)

for package in "${required_packages[@]}"; do
	if ! awk -v pkg="$package" '$1 == pkg && $2 == "-" { found = 1; exit } END { exit !found }' "${manifests[0]}"; then
		echo "Required package is missing from the firmware: $package" >&2
		exit 1
	fi
done

for package in \
	openssh-client-utils \
	openssh-moduli \
	openssh-server \
	openssh-server-pam \
	openssh-sftp-avahi-service \
	openssh-sftp-client \
	openssh-sk-helper \
	luci-ssl \
	luci-ssl-openssl; do
	if awk -v pkg="$package" '$1 == pkg && $2 == "-" { found = 1; exit } END { exit !found }' "${manifests[0]}"; then
		echo "Excluded package is present in the firmware: $package" >&2
		exit 1
	fi
done

for pattern in \
	'luci-app-mwan3helper-*.apk' \
	'luci-i18n-mwan3helper-zh-cn-*.apk' \
	'pdnsd-alt-*.apk'; do
	mapfile -t matches < <(
		find "$package_dir" -maxdepth 1 -type f -name "$pattern" -print
	)
	if [[ ${#matches[@]} -ne 1 || ! -f "${matches[0]}" ]]; then
		echo "Expected exactly one package matching $pattern" >&2
		exit 1
	fi
done

haproxy_bin="$repo_root/build_dir/target-aarch64_cortex-a53_musl/root-airoha/usr/sbin/haproxy"
if [[ ! -f "$haproxy_bin" ]]; then
	echo "Packaged HAProxy binary not found: $haproxy_bin" >&2
	exit 1
fi
haproxy_file="$(file -b "$haproxy_bin")"
if [[ "$haproxy_file" != *"ARM aarch64"* ]]; then
	echo "Unexpected HAProxy binary architecture ($haproxy_file)" >&2
	exit 1
fi
if grep -aFq '__gcov_init' "$haproxy_bin"; then
	echo "Packaged HAProxy binary contains __gcov_init instrumentation!" >&2
	exit 1
fi

test -f "$target_dir/sha256sums"
(
	cd "$target_dir"
	sha256sum --check sha256sums
)

printf 'Validated firmware: %s\n' "${firmware[0]}"
printf 'Validated manifest: %s\n' "${manifests[0]}"
