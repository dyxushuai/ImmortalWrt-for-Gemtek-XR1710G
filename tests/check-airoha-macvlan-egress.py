#!/usr/bin/env python3
"""Exercise the prepared PPE rejection path without programming hardware."""

import re
import subprocess
import sys
import tempfile
from pathlib import Path

ppe = Path(sys.argv[1]).read_text()
header = Path(sys.argv[2]).read_text()
start = ppe.index("static int airoha_ppe_foe_entry_prepare(")
stop = ppe.index("\n\tval = FIELD_PREP(AIROHA_FOE_IB1_BIND_STATE,", start)
# Keep the actual entry/error path; stop before unrelated hardware encoding.
prepare = ppe[start:stop] + "\n\t(void)dsa_port;\n\treturn 0;\n}\n"
packet_types = re.search(r"enum\s*\{[^}]*PPE_PKT_TYPE_IPV4_HNAPT[^}]*\};", header)
if not packet_types:
    sys.exit("PPE packet type definitions not found")

source = r'''
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint32_t u32;
typedef uint8_t u8;
#define FIELD_PREP(mask, value) (value)
struct airoha_eth { int unused; };
struct airoha_foe_entry { int unused; };
struct airoha_flow_data { int unused; };
struct airoha_foe_mac_info_common { int unused; };
struct airoha_gdm_dev { int unused; };
struct net_device { bool macvlan; struct net_device *lower; };
static struct net_device *resolved_dev;
static unsigned int resolver_calls;
static bool netif_is_macvlan(struct net_device *dev) { return dev->macvlan; }
static struct net_device *macvlan_dev_real_dev(struct net_device *dev)
{
    return dev->lower;
}
static int airoha_get_dsa_port(struct net_device **dev)
{
    resolved_dev = *dev;
    resolver_calls++;
    return -1;
}
''' + packet_types[0] + "\n" + prepare + r'''
int main(void)
{
    struct net_device physical = {0}, upper = {true, &physical};
    struct net_device stacked = {true, &upper};
    struct net_device *devices[] = {&physical, &upper, &stacked};
    const int types[] = {PPE_PKT_TYPE_IPV4_HNAPT, PPE_PKT_TYPE_IPV4_ROUTE,
                        PPE_PKT_TYPE_BRIDGE, PPE_PKT_TYPE_IPV6_ROUTE_3T,
                        PPE_PKT_TYPE_IPV6_ROUTE_5T, PPE_PKT_TYPE_IPV6_6RD};
    struct airoha_gdm_dev sentinel = {0};
    struct airoha_foe_entry entry;

    for (unsigned int d = 0; d < sizeof(devices) / sizeof(devices[0]); d++) {
        for (unsigned int t = 0; t < sizeof(types) / sizeof(types[0]); t++) {
            struct airoha_gdm_dev *egress = &sentinel;
            bool rejected = d != 0 && t >= 3;
            int err;

            resolved_dev = NULL;
            resolver_calls = 0;
            err = airoha_ppe_foe_entry_prepare(NULL, &entry, devices[d],
                    types[t], NULL, 0, 0, &egress);
            if (err != (rejected ? -EOPNOTSUPP : 0) || egress != NULL) {
                fprintf(stderr, "PPE egress contract failed: device=%u type=%d "
                        "err=%d output_cleared=%d\n", d, types[t], err,
                        egress == NULL);
                return 1;
            }
            if (rejected ? resolver_calls != 0 :
                resolver_calls != 1 || resolved_dev != &physical) {
                fputs("PPE macvlan resolution contract failed\n", stderr);
                return 1;
            }
        }
    }
    puts("PPE egress contract passed: 18 physical/macvlan/stacked cases");
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix="airoha-egress-") as directory:
    test_file = Path(directory) / "egress.c"
    binary = Path(directory) / "egress"
    test_file.write_text(source)
    subprocess.run([
        "cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
        "-Wno-unused-variable", "-Wno-unused-parameter",
        str(test_file), "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
