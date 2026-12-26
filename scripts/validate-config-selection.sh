#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
	echo "Usage: $0 <config.seed> <expanded .config>" >&2
	exit 2
fi

seed_file="$1"
expanded_config="$2"

if [[ ! -f "$seed_file" ]]; then
	echo "Seed config not found: $seed_file" >&2
	exit 2
fi

if [[ ! -f "$expanded_config" ]]; then
	echo "Expanded config not found: $expanded_config" >&2
	exit 2
fi

selected_count=0
missing_count=0
forbidden_count=0

while IFS= read -r selection; do
	((selected_count += 1))
	if ! grep -Fqx "$selection" "$expanded_config"; then
		echo "Selected config is missing: $selection" >&2
		((missing_count += 1))
	fi
done < <(
	tr -d '\r' <"$seed_file" |
		grep -E '^CONFIG_PACKAGE_.+=y$'
)

if ((selected_count == 0)); then
	echo "No enabled package selections found in seed config" >&2
	exit 2
fi

if ((missing_count > 0)); then
	echo "$missing_count selected package configs were dropped" >&2
	exit 1
fi

while IFS= read -r selection; do
	[[ -n "$selection" ]] || continue
	echo "Forbidden package config is enabled: $selection" >&2
	((forbidden_count += 1))
done < <(
	grep -E '^CONFIG_PACKAGE_luci-ssl.*=y$' "$expanded_config" || true
)

if ((forbidden_count > 0)); then
	echo "$forbidden_count forbidden package configs were enabled" >&2
	exit 1
fi

seed_opt="$(tr -d '\r' <"$seed_file" | grep -E '^CONFIG_TARGET_OPTIMIZATION=' | tail -n 1 || true)"
seed_default_opt="$(tr -d '\r' <"$seed_file" | grep -E '^CONFIG_DEFAULT_TARGET_OPTIMIZATION=' | tail -n 1 || true)"
if [[ -n "$seed_opt" ]]; then
	opt_val="${seed_opt#CONFIG_TARGET_OPTIMIZATION=}"
	default_val="${seed_default_opt#CONFIG_DEFAULT_TARGET_OPTIMIZATION=}"
	if [[ -z "$seed_default_opt" || "$opt_val" != "$default_val" ]]; then
		for req in CONFIG_DEVEL=y CONFIG_TARGET_OPTIONS=y; do
			if ! tr -d '\r' <"$seed_file" | grep -Fx "$req" >/dev/null; then
				echo "Custom CONFIG_TARGET_OPTIMIZATION requires $req in seed config" >&2
				exit 1
			fi
			if ! grep -Fqx "$req" "$expanded_config"; then
				echo "Custom CONFIG_TARGET_OPTIMIZATION requires $req in expanded config" >&2
				exit 1
			fi
		done
	fi
	if ! grep -Fqx "$seed_opt" "$expanded_config"; then
		echo "Selected optimization config is missing: $seed_opt" >&2
		exit 1
	fi
fi

if tr -d '\r' <"$seed_file" | grep -Fx '# CONFIG_USE_LTO is not set' >/dev/null; then
	if grep -Fqx 'CONFIG_USE_LTO=y' "$expanded_config"; then
		echo "Forbidden global LTO is enabled: CONFIG_USE_LTO=y" >&2
		exit 1
	fi
fi

printf 'Validated %d selected package configs\n' "$selected_count"
