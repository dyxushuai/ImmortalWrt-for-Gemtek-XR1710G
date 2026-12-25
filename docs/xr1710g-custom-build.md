# Custom XR1710G build and upgrade gates

## Build host and source

- Canonical build host: `dev-gtr7` (`192.168.1.104`, 16 cores, shared caches `~/builds/xr1710g-dl` and `~/builds/xr1710g-ccache`).
- Base: `naoki66/ImmortalWrt-for-Gemtek-XR1710G` `master` (`de5254b81581ac9baaf3e6a8bd91d7e2ade0a211`, Linux `6.18.66`). Because upstream re-rooted `master`, new release branches start cleanly from `upstream/master` instead of rebasing legacy fork history.
- Dropbear: ported `2026.95-r2` (`CVE-2026-146431` fix) from `immortalwrt/immortalwrt` `master`, dropping obsolete `001`/`002`/`003` ECDSA patches.
- Feeds: uses upstream `feeds.conf.default` directly (public `naoki66_app` -> `https://github.com/naoki66/luci-app-airoha`). Rebased `argon` default config patch (`radius_scale`) and `ttyd` `PKG_RELEASE:=2` patch; dropped upstream-superseded `smartdns` UI patch; kept config-only `dawn` `802_11ax` patch (`dawn-2026.12.20` upstreamed 6 GHz C code).
- Config: `1710.config` keeps required household packages (`mwan3`, `luci-app-mwan3helper`, `pdnsd-alt`, `haproxy`, `ddns-go`, `ddns-scripts*`, `luci-app-airoha-*`, `dropbear`, OpenSSH client/keygen/sftp, `kmod-macvlan`, `kmod-nft-offload`, `kmod-crypto-hw-eip93`) while disabling unused `honk`, `ac-agent`, private `naoki66`, and heavy proxy/geo stacks.
- Migration packages: `scripts/import-migration-packages.sh` is idempotent when `package/openwrt-packages/` already passes validation.

## Airoha macvlan / PPE / flowtable offload

Upstream `naoki66/master` absorbed the trio replacing the legacy `9999-01` patch:

- `target/linux/airoha/patches-6.18/9999-42-net-macvlan-add-ndo-fill-forward-path.patch`
- `target/linux/airoha/patches-6.18/9999-43-net-airoha-include-upper-devices-in-fe-mac-range.patch`
- `package/network/config/firewall4/patches/002-firewall4-resolve-macvlan-to-lower-device.patch`

`scripts/check-airoha-macvlan-offload.sh` verifies all three against the prepared kernel and repo.

## Layout compatibility and build command

- `target/linux/airoha/image/an7581.mk`: `Device/gemtek_xr1710g` preserves legacy chainloader compatibility (`SUPPORTED_DEVICES := gemtek,xr1710g gemtek,xr1710g-ubi`, `DEVICE_COMPAT_VERSION := 1.0`). Do not flash `-ubi` (`2.0`) images or pass `sysupgrade -F`.
- `files/etc/uci-defaults/99-pon-link-watchdog` exits immediately on XR1710G and systems without `/usr/sbin/ponctl`.
- `target/linux/airoha/an7581/base-files/etc/uci-defaults/22_airoha-network-migrate-v4` preserves existing `wan` netdev naming.

Build in Docker via `scripts/build-xr1710g-local.sh` (automatically bind-mounts `git --git-common-dir` read-only for linked worktrees and clears host-polluted `staging_dir/host` symlinks):

```bash
./scripts/build-xr1710g-local.sh --dl-dir ~/builds/xr1710g-dl --ccache-dir ~/builds/xr1710g-ccache --prepare-only --jobs 16
./scripts/build-xr1710g-local.sh --dl-dir ~/builds/xr1710g-dl --ccache-dir ~/builds/xr1710g-ccache --skip-download --skip-feeds-update --jobs 16
```

Control-host workflow (`fetch-artifact`, `preflight`, `backup`, `stage-check`, `verify`): `dev-firebat:~/code/github.com/dyxushuai/home/docs/router-upgrade-workflow.md`.
