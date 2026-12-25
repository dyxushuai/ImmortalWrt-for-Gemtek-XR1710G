#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
	echo "Usage: $0 <prepared-linux-dir>" >&2
	exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
linux_dir="$1"
macvlan_c="$linux_dir/drivers/net/macvlan.c"
airoha_eth_c="$linux_dir/drivers/net/ethernet/airoha/airoha_eth.c"
fw4_patch="$repo_root/package/network/config/firewall4/patches/002-firewall4-resolve-macvlan-to-lower-device.patch"

[[ -f "$macvlan_c" ]] || { echo "missing $macvlan_c" >&2; exit 1; }
[[ -f "$airoha_eth_c" ]] || { echo "missing $airoha_eth_c" >&2; exit 1; }
[[ -f "$fw4_patch" ]] || { echo "missing $fw4_patch" >&2; exit 1; }

grep -q 'macvlan_fill_forward_path' "$macvlan_c" || {
	echo "macvlan_fill_forward_path missing in $macvlan_c" >&2
	exit 1
}
grep -q '\.ndo_fill_forward_path' "$macvlan_c" || {
	echo ".ndo_fill_forward_path hook missing in $macvlan_c" >&2
	exit 1
}
grep -q 'airoha_fe_mac_range_add_upper' "$airoha_eth_c" || {
	echo "airoha_fe_mac_range_add_upper missing in $airoha_eth_c" >&2
	exit 1
}
grep -q 'netdev_walk_all_upper_dev_rcu' "$airoha_eth_c" || {
	echo "netdev_walk_all_upper_dev_rcu missing in $airoha_eth_c" >&2
	exit 1
}
grep -q 'resolve_lower_devices' "$fw4_patch" || {
	echo "resolve_lower_devices missing in $fw4_patch" >&2
	exit 1
}

echo "Verified upstream macvlan/PPE/fw4 offload trio in $linux_dir"
