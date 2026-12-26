#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script_03="$repo_root/package/network/config/airoha-an7581-mt7996-board/files/etc/uci-defaults/03_wireless"
script_17="$repo_root/target/linux/airoha/an7581/base-files/etc/uci-defaults/17-xr1710g-wifi-defaults"
hotplug_20="$repo_root/target/linux/airoha/an7581/base-files/etc/hotplug.d/ieee80211/20-xr1710g-wifi-defaults"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

mkdir -p "$tmpdir/lib/functions" "$tmpdir/bin"

cat <<'STUB' > "$tmpdir/lib/functions.sh"
board_name() {
	echo "gemtek,xr1710g"
}

config_load() {
	return 0
}

config_get() {
	local var="$1"
	local section="$2"
	local option="$3"
	local val=""

	case "${section}.${option}" in
		radio0.band) val="2g" ;;
		radio1.band) val="5g" ;;
		radio2.band) val="6g" ;;
		*) val="" ;;
	esac
	eval "$var=\$val"
}

config_foreach() {
	local cb="$1"
	local type="$2"
	if [ "$type" = "wifi-device" ] && [ "${FAKE_HAS_RADIO0:-0}" = "1" ]; then
		"$cb" radio0
		"$cb" radio1
		"$cb" radio2
	fi
}
STUB

cat <<'STUB' > "$tmpdir/lib/functions/system.sh"
# Stubbed system helpers for isolated uci-defaults tests.
STUB

cat <<'STUB' > "$tmpdir/bin/uci"
#!/bin/sh
quiet=0
if [ "${1:-}" = "-q" ]; then
	quiet=1
	shift
fi

cmd="${1:-}"
shift || true

case "$cmd" in
	get)
		key="${1:-}"
		if [ "$key" = "wireless.radio0" ]; then
			[ "${FAKE_HAS_RADIO0:-0}" = "1" ] && { echo "wifi-device"; exit 0; }
			exit 1
		fi
		if [ "$key" = "system.@imm_init[0].lang" ]; then
			[ -n "${FAKE_IMM_INIT_LANG:-}" ] && { echo "$FAKE_IMM_INIT_LANG"; exit 0; }
			exit 1
		fi
		if [ "$key" = "wireless.default_radio0.ssid" ]; then
			[ -n "${FAKE_DEFAULT_SSID:-}" ] && { echo "$FAKE_DEFAULT_SSID"; exit 0; }
			exit 1
		fi
		exit 1
		;;
	set|commit)
		printf '%s %s\n' "$cmd" "$*" >> "$UCI_LOG"
		exit 0
		;;
	*)
		printf 'unexpected uci command: %s %s\n' "$cmd" "$*" >&2
		exit 2
		;;
esac
STUB
chmod +x "$tmpdir/bin/uci"

cat <<'STUB' > "$tmpdir/bin/sleep"
#!/bin/sh
exit 0
STUB
chmod +x "$tmpdir/bin/sleep"

# Copy scripts into temp dir and redirect /lib/functions*.sh to stubs.
sed -e "s|\\. /lib/functions\\.sh|. \"$tmpdir/lib/functions.sh\"|g" \
    -e "s|\\. /lib/functions/system\\.sh|. \"$tmpdir/lib/functions/system.sh\"|g" \
    "$script_03" > "$tmpdir/03_wireless"
sed -e "s|\\. /lib/functions\\.sh|. \"$tmpdir/lib/functions.sh\"|g" \
    -e "s|\\. /lib/functions/system\\.sh|. \"$tmpdir/lib/functions/system.sh\"|g" \
    "$script_17" > "$tmpdir/17-xr1710g-wifi-defaults"

run_case() {
	local case_name="$1"
	local expect_mode="$2"
	local has_radio0="$3"
	local default_ssid="$4"
	local imm_lang="$5"
	local script_path="$6"
	local label="$7"
	local expected_rc="${8:-0}"
	local log_file="$tmpdir/${case_name}_${label}.log"

	: > "$log_file"
	local rc=0
	PATH="$tmpdir/bin:$PATH" \
	UCI_LOG="$log_file" \
	FAKE_HAS_RADIO0="$has_radio0" \
	FAKE_DEFAULT_SSID="$default_ssid" \
	FAKE_IMM_INIT_LANG="$imm_lang" \
	sh "$script_path" || rc=$?

	if [ "$rc" -ne "$expected_rc" ]; then
		echo "FAIL [$case_name/$label]: expected exit $expected_rc, got $rc" >&2
		cat "$log_file" >&2
		exit 1
	fi

	local set_count
	set_count="$(grep -c '^set ' "$log_file" || true)"

	if [ "$expect_mode" = "preserve" ]; then
		if [ "$set_count" -ne 0 ]; then
			echo "FAIL [$case_name/$label]: expected 0 uci set calls, got $set_count" >&2
			cat "$log_file" >&2
			exit 1
		fi
		echo "PASS [$case_name/$label]: exit $rc, 0 uci set calls"
	else
		if [ "$set_count" -eq 0 ]; then
			echo "FAIL [$case_name/$label]: expected uci set calls on fresh boot, got 0" >&2
			exit 1
		fi
		echo "PASS [$case_name/$label]: exit $rc, $set_count uci set calls"
	fi
}

assert_log_contains() {
	local log_file="$1"
	local needle="$2"
	if ! grep -Fq "$needle" "$log_file"; then
		echo "FAIL [$log_file]: missing expected line: $needle" >&2
		cat "$log_file" >&2
		exit 1
	fi
}

# Case 1: preserved router config (custom SSID + system.@imm_init[0].lang=1)
run_case "case1_custom_ssid" preserve 1 "saisai" "1" "$tmpdir/03_wireless" "03_wireless"
run_case "case1_custom_ssid" preserve 1 "saisai" "1" "$tmpdir/17-xr1710g-wifi-defaults" "17-xr1710g-wifi-defaults"

# Case 2: preserved router config (default SSID + system.@imm_init[0].lang=1)
run_case "case2_default_ssid_initialized" preserve 1 "ImmortalWrt-2G" "1" "$tmpdir/03_wireless" "03_wireless"
run_case "case2_default_ssid_initialized" preserve 1 "ImmortalWrt-2G" "1" "$tmpdir/17-xr1710g-wifi-defaults" "17-xr1710g-wifi-defaults"

# Case 3: fresh factory boot (default SSID, NO system.@imm_init[0].lang)
run_case "case3_fresh_boot" apply 1 "ImmortalWrt-2G" "" "$tmpdir/03_wireless" "03_wireless"
run_case "case3_fresh_boot" apply 1 "ImmortalWrt-2G" "" "$tmpdir/17-xr1710g-wifi-defaults" "17-xr1710g-wifi-defaults"

log03="$tmpdir/case3_fresh_boot_03_wireless.log"
log17="$tmpdir/case3_fresh_boot_17-xr1710g-wifi-defaults.log"

assert_log_contains "$log03" "set wireless.radio1.channel=36"
assert_log_contains "$log03" "set wireless.radio1.htmode=EHT160"
assert_log_contains "$log03" "set wireless.radio2.tx_queue_data2_burst=6.0"
assert_log_contains "$log03" "commit wireless"

assert_log_contains "$log17" "set wireless.radio0.country=US"
assert_log_contains "$log17" "set wireless.radio1.country=US"
assert_log_contains "$log17" "set wireless.radio1.channel=36"
assert_log_contains "$log17" "set wireless.radio1.htmode=EHT160"
assert_log_contains "$log17" "set wireless.radio2.country=US"
assert_log_contains "$log17" "set wireless.radio2.tx_queue_data2_burst=6.0"
assert_log_contains "$log17" "commit wireless"

# Case 4: preserved router config (custom SSID, empty system.@imm_init[0].lang)
run_case "case4_custom_ssid_no_imm_lang" preserve 1 "saisai" "" "$tmpdir/03_wireless" "03_wireless"
run_case "case4_custom_ssid_no_imm_lang" preserve 1 "saisai" "" "$tmpdir/17-xr1710g-wifi-defaults" "17-xr1710g-wifi-defaults"

# Case 5: no radio0 / no wireless config yet
# 03_wireless exits 0 without touching UCI; 17-xr1710g-wifi-defaults exits 1 (found_6g=0) so hotplug retries it.
run_case "case5_no_radio0" preserve 0 "" "" "$tmpdir/03_wireless" "03_wireless" 0
run_case "case5_no_radio0" preserve 0 "" "" "$tmpdir/17-xr1710g-wifi-defaults" "17-xr1710g-wifi-defaults" 1

# Case 6: hotplug 20-xr1710g-wifi-defaults executing real rewritten 17-xr1710g-wifi-defaults
cat <<'STUB' > "$tmpdir/bin/ubus"
#!/bin/sh
printf '%s\n' "$*" >> "$UBUS_LOG"
exit "${FAKE_UBUS_RC:-0}"
STUB
chmod +x "$tmpdir/bin/ubus"

sed -e "s|/etc/uci-defaults/17-xr1710g-wifi-defaults|$tmpdir/17-xr1710g-wifi-defaults|g" \
    "$hotplug_20" > "$tmpdir/20-xr1710g-wifi-defaults"

cp "$tmpdir/17-xr1710g-wifi-defaults" "$tmpdir/17-xr1710g-wifi-defaults.real"
chmod +x "$tmpdir/17-xr1710g-wifi-defaults.real"

run_hotplug_case() {
	local subcase="$1"
	local action="$2"
	local has_radio0="$3"
	local default_ssid="$4"
	local imm_lang="$5"
	local ubus_rc="$6"
	local expect_mode="$7"
	local expect_ubus_called="$8"
	local expect_kept="$9"
	local uci_log="$tmpdir/case6_${subcase}_uci.log"
	local ubus_log="$tmpdir/case6_${subcase}_ubus.log"

	cp -p "$tmpdir/17-xr1710g-wifi-defaults.real" "$tmpdir/17-xr1710g-wifi-defaults"
	: > "$uci_log"
	: > "$ubus_log"

	PATH="$tmpdir/bin:$PATH" \
	ACTION="$action" \
	UCI_LOG="$uci_log" \
	UBUS_LOG="$ubus_log" \
	FAKE_HAS_RADIO0="$has_radio0" \
	FAKE_DEFAULT_SSID="$default_ssid" \
	FAKE_IMM_INIT_LANG="$imm_lang" \
	FAKE_UBUS_RC="$ubus_rc" \
	sh "$tmpdir/20-xr1710g-wifi-defaults"

	local set_count
	set_count="$(grep -c '^set ' "$uci_log" || true)"
	if [ "$expect_mode" = "preserve" ]; then
		if [ "$set_count" -ne 0 ]; then
			echo "FAIL [case6_hotplug_20_wifi_defaults/$subcase]: expected 0 uci set calls, got $set_count" >&2
			cat "$uci_log" >&2
			exit 1
		fi
	else
		if [ "$set_count" -eq 0 ]; then
			echo "FAIL [case6_hotplug_20_wifi_defaults/$subcase]: expected >0 uci set calls, got 0" >&2
			cat "$uci_log" >&2
			exit 1
		fi
	fi

	local ubus_called=0
	[ -s "$ubus_log" ] && ubus_called=1
	if [ "$ubus_called" -ne "$expect_ubus_called" ]; then
		echo "FAIL [case6_hotplug_20_wifi_defaults/$subcase]: expected ubus_called=$expect_ubus_called, got $ubus_called" >&2
		cat "$ubus_log" >&2
		exit 1
	fi

	local kept=0
	[ -e "$tmpdir/17-xr1710g-wifi-defaults" ] && kept=1
	if [ "$kept" -ne "$expect_kept" ]; then
		echo "FAIL [case6_hotplug_20_wifi_defaults/$subcase]: expected kept=$expect_kept, got $kept" >&2
		exit 1
	fi

	echo "PASS [case6_hotplug_20_wifi_defaults/$subcase]: exit 0, uci_set=$set_count, ubus_called=$ubus_called, kept=$kept"
}

run_hotplug_case "remove" remove 1 "ImmortalWrt-2G" "" 0 preserve 0 1
run_hotplug_case "add_no_radio0" add 0 "" "" 0 preserve 0 1
run_hotplug_case "add_defaults_ubus_fail" add 1 "ImmortalWrt-2G" "" 1 apply 1 1
run_hotplug_case "add_preserve_ubus_ok" add 1 "saisai" "" 0 preserve 1 0

echo "PASS: all XR1710G wifi defaults assertions succeeded"
