#!/usr/bin/env python3
"""Protect the legacy chainloader profile from the new OpenWrt U-Boot layout."""

import argparse
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument(
    "--config-seed",
    default="1710.config",
    help="Config seed path relative to repo root, or absolute (default: 1710.config)",
)
args = parser.parse_args()
seed_path = Path(args.config_seed)
if not seed_path.is_absolute():
    seed_path = root / seed_path

image = (root / "target/linux/airoha/image/an7581.mk").read_text()
seed = seed_path.read_text()
dts = (root / "target/linux/airoha/dts/an7581-xr1710g.dts").read_text()

legacy = re.search(r"^define Device/gemtek_xr1710g\n(.*?)^endef$", image, re.M | re.S)
native = re.search(r"^define Device/gemtek_xr1710g-ubi\n(.*?)^endef$", image, re.M | re.S)
assert legacy and native, "Both upstream profiles must remain defined"
assert "DEVICE_DTS := an7581-xr1710g\n" in legacy[1]
assert "SUPPORTED_DEVICES := gemtek,xr1710g gemtek,xr1710g-ubi\n" in legacy[1]
assert "DEVICE_COMPAT_VERSION := 1.0\n" in legacy[1]
assert "DEVICE_COMPAT_VERSION := 2.0\n" in native[1]
assert "CONFIG_TARGET_airoha_an7581_DEVICE_gemtek_xr1710g=y\n" in seed
assert not re.search(r"^CONFIG_.*DEVICE_gemtek_xr1710g-ubi=y$", seed, re.M)

for label, offset, size in (
    ("bootloader", 0, 0x200000),
    ("uenv", 0x200000, 0x200000),
    ("dsd", 0x400000, 0x200000),
    ("chainloader", 0x600000, 0x100000),
    ("ubi", 0x700000, 0x1B700000),
    ("reserved_bmt", 0x1BE00000, 0x4200000),
):
    match = re.search(
        rf'label = "{label}";\s*reg = <(0x[0-9a-f]+) (0x[0-9a-f]+)>;', dts
    )
    assert match and tuple(int(v, 16) for v in match.groups()) == (offset, size), label

for cell, offset, size in (
    ("eeprom@0", 0, 0x1E00),
    ("macaddr@5000", 0x5000, 6),
    ("macaddr@6000", 0x6000, 6),
):
    match = re.search(rf"{cell}\s*\{{[^}}]*reg = <(0x[0-9a-f]+) (0x[0-9a-f]+)>;", dts)
    assert match and tuple(int(v, 16) for v in match.groups()) == (offset, size), cell

print("XR1710G chainloader partitions, calibration offsets and profile isolation verified")
