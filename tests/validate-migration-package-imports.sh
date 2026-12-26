#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
validator="$repo_root/scripts/validate-migration-package-imports.sh"
test_root="$(mktemp -d)"

cleanup() {
	rm -rf -- "$test_root"
}
trap cleanup EXIT

create_fixture() {
	local name="$1"
	local release="$2"
	local start="$3"
	local pdnsd_mode="${4:-valid}"
	local package_root="$test_root/$name"

	mkdir -p "$package_root/luci-app-mwan3helper/root/etc/init.d"
	# shellcheck disable=SC2016
	printf '%s\n' \
		"PKG_RELEASE:=$release" \
		'include $(TOPDIR)/feeds/luci/luci.mk' \
		> "$package_root/luci-app-mwan3helper/Makefile"
	printf 'START=%s\n' "$start" \
		> "$package_root/luci-app-mwan3helper/root/etc/init.d/mwan3helper"

	case "$pdnsd_mode" in
		valid)
			mkdir -p "$package_root/pdnsd-alt"
			# shellcheck disable=SC2016
			printf '%s\n' \
				'PKG_NAME:=pdnsd' \
				'PKG_RELEASE:=4' \
				'include $(INCLUDE_DIR)/package.mk' \
				'define Package/pdnsd-alt' \
				> "$package_root/pdnsd-alt/Makefile"
			;;
		missing)
			;;
		missing_define)
			mkdir -p "$package_root/pdnsd-alt"
			# shellcheck disable=SC2016
			printf '%s\n' \
				'PKG_NAME:=pdnsd' \
				'PKG_RELEASE:=4' \
				'include $(INCLUDE_DIR)/package.mk' \
				> "$package_root/pdnsd-alt/Makefile"
			;;
		*)
			echo "Unknown pdnsd fixture mode: $pdnsd_mode" >&2
			exit 2
			;;
	esac
}

create_fixture valid 4 18
create_fixture old_release 3 18
create_fixture late_start 4 60
create_fixture missing_pdnsd 4 18 missing
create_fixture pdnsd_no_define 4 18 missing_define

"$validator" "$test_root/valid"

if "$validator" "$test_root/old_release" \
	>"$test_root/old_release.stdout" 2>"$test_root/old_release.stderr"; then
	echo "Validator accepted luci-app-mwan3helper release 3" >&2
	exit 1
fi
grep -Fqx \
	"Imported package file is missing 'PKG_RELEASE:=4': $test_root/old_release/luci-app-mwan3helper/Makefile" \
	"$test_root/old_release.stderr"

if "$validator" "$test_root/late_start" \
	>"$test_root/late_start.stdout" 2>"$test_root/late_start.stderr"; then
	echo "Validator accepted mwan3helper START=60" >&2
	exit 1
fi
grep -Fqx \
	"Imported package file is missing 'START=18': $test_root/late_start/luci-app-mwan3helper/root/etc/init.d/mwan3helper" \
	"$test_root/late_start.stderr"

if "$validator" "$test_root/missing_pdnsd" \
	>"$test_root/missing_pdnsd.stdout" 2>"$test_root/missing_pdnsd.stderr"; then
	echo "Validator accepted missing pdnsd-alt/Makefile" >&2
	exit 1
fi
grep -Fqx \
	"Missing imported package file: $test_root/missing_pdnsd/pdnsd-alt/Makefile" \
	"$test_root/missing_pdnsd.stderr"

if "$validator" "$test_root/pdnsd_no_define" \
	>"$test_root/pdnsd_no_define.stdout" 2>"$test_root/pdnsd_no_define.stderr"; then
	echo "Validator accepted pdnsd-alt/Makefile without define Package/pdnsd-alt" >&2
	exit 1
fi
grep -Fqx \
	"Imported package file is missing 'define Package/pdnsd-alt': $test_root/pdnsd_no_define/pdnsd-alt/Makefile" \
	"$test_root/pdnsd_no_define.stderr"
