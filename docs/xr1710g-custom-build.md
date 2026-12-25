# Custom XR1710G build and upgrade gates

## Source and packages

- Base: upstream tag `20261129` (`475b6b67ca1267cfeeb3ece414b2bd6d2530a1e1`, 2026-11-20).
- Feed revisions in `feeds.conf.default` are pinned to the last first-parent commit on each configured branch before `2026-11-20T16:27:59Z`. These are reproducible source selections, not a claim to reproduce the upstream binary byte for byte.
- Build `1710.config` with `tools/docker/openwrt-build/Dockerfile`. Import `mwan3helper` and `pdnsd-alt` using `scripts/import-migration-packages.sh`, run `scripts/select-feed-providers.sh` (preferring `helloworld` over `packages`), and apply `patches/feeds/` with `scripts/apply-feed-patches.sh`.
- Upstream `naoki66_app` / `luci-app-naoki66-*` symbols in upstream `1710.config` come from a private feed absent from `feeds.conf.default`; `1710.config` replaces them with the public `app_airoha` feed (`luci-app-airoha-{factory,fancontrol,npu,recovery}`, `luci-app-mesh-conf`, `luci-app-netmode`) plus the live router's migration package set.
- Keep `CONFIG_PACKAGE_kmod-crypto-hw-eip93=y` and leave `kmod-crypto-hw-airoha-eip93` unselected because `target/linux/airoha/modules.mk` declares `CONFLICTS:=kmod-crypto-hw-eip93`.
- Drop the earlier `miniupnpd` 2.3.11 feed backport: `immortalwrt/packages` merged commit `e765fb8870` upstream before the `2026-11-20` feed pin.
- Keep the custom PPE initialization (`634`, updated to use `rcu_access_pointer(eth->npu)`) and merged IPv4 macvlan offload + sparse/cross-OUI FE fallback patch (`9999-01`, merging former `9999-01` and `9999-02`). Check the fully patched kernel with `scripts/check-airoha-macvlan-offload.sh`.
- Initialize `*egress_dev = NULL` before rejecting IPv6 macvlan offload in `airoha_ppe_foe_entry_prepare`: upstream PON error handling reads that output even on failure. The macvlan checker compiles a host-side contract test from the prepared kernel and requires a host C compiler.
- Guard `files/etc/uci-defaults/99-pon-link-watchdog` so `gemtek,xr1710g` / `gemtek,xr1710g-ubi` (and systems without `/usr/sbin/ponctl`) exit immediately without writing PON cron entries into `/etc/crontabs/root`.
- Preserve the upstream OpenSSH client, keygen and SFTP subsystem packages. Dropbear remains required; the standalone OpenSSH server remains excluded.

## Layout gate

The standard `gemtek_xr1710g` profile uses the legacy chainloader layout: `bootloader`/`uenv`/`dsd` across `0`..`0x600000` (2 MiB each), chainloader at `0x600000`, UBI at `0x700000`, and reserved BMT at `0x1be00000`. Its factory volume retains the legacy calibration/MAC offsets.

Older custom firmware used the board ID `gemtek,xr1710g-ubi` for this same layout. The standard image accepts that ID only with compatibility version `1.0`; the new OpenWrt U-Boot `-ubi` profile uses version `2.0` and a different partition/factory layout. Do not select the new `-ubi` profile or use `sysupgrade -F` to bypass this distinction.

Keep the `wan` / `eth1` netdev guard in `target/linux/airoha/an7581/base-files/etc/uci-defaults/22_airoha-network-migrate-v4` for backward compatibility with historical backups.

Run `python3 tests/validate-xr1710g-layout.py`, both shell tests under `tests/`, `sh scripts/check-pon-link-watchdog.sh`, the configuration selection check, `scripts/check-distfeeds.sh`, and `scripts/check-gemtek-profile-isolation.sh` before building. After building, run `scripts/validate-migration-firmware.sh` and `scripts/check-firmware-artifacts.sh`.

For repeatable local Docker builds, run `./scripts/build-xr1710g-local.sh --prepare-only` first (runs feed sync, patch/layout checks, config gates, download, kernel prepare, and Airoha macvlan offload verification), then `./scripts/build-xr1710g-local.sh` for the full image and artifact checks. Useful flags include `--dry-run`, `--config-seed <path>`, `--skip-download`, and `--jobs <N>`.

The end-to-end household router upgrade procedure (upstream audit, preflight, verified backup, `sysupgrade -T` stage-check, authorization gate, and post-upgrade verification) lives in `~/code/github.com/dyxushuai/home/docs/router-upgrade-workflow.md` with helper CLI `~/code/github.com/dyxushuai/home/scripts/router-upgrade/xr1710g_upgrade.py`.

## Live upgrade gate

Building an image does not authorize flashing it. Before an explicitly approved on-site upgrade:

1. Recheck the live board ID, compatibility version, partition sizes, UBI volumes, and the candidate image metadata. `sysupgrade -T` must pass without `-F`.
2. Capture an external checksum-verified configuration archive (`sysupgrade -b`) and verify with `tar -tzf` that all UCI and non-UCI assets (Wi-Fi, bridge/macvlan MACs, dual PPPoE, MWAN3/helper, DHCP tags and leases, forwarding, `/etc/haproxy.cfg`, SSH keys, `/etc/crontabs/root`, `/etc/rc.local`, DDNS scripts and interface-up hooks) are present. Keep the previous working image on the recovery host.
3. Audit `/etc/sysupgrade.conf`: remove `/etc/init.d/mwan3helper` once verified identical to the firmware package's `START=18` script so stale init scripts do not shadow future package updates.
4. Prepare offline recovery and boot-time checks before flashing, because Internet access may disappear during reboot. Require explicit approval for U-Boot or partition changes separately.
5. After reboot, verify configuration restored, services running, `nft list flowtables` includes both `pppoe-wan0` and `pppoe-wan1` (plus `vth1`/`vth2`/`vth3`), PPE `BND` counters increment under traffic, `/etc/crontabs/root` has no `pon-link-watchdog` entry, and both warm and cold power cycles succeed without manual recovery.
