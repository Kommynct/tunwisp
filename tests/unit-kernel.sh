#!/usr/bin/env bash
set -euo pipefail
if [[ ${1:-} != isolated ]]; then
    exec unshare -Urn bash "$0" isolated
fi
ip link add lan type veth peer name peer
ip link set lan up
ip link set peer up
ip addr add 192.0.2.1/24 dev lan
ip link add vpn type dummy
ip link set vpn up
ip addr add 10.0.0.1/24 dev vpn
ip route add default dev vpn table 51872
ip rule add pref 11010 not fwmark 51872 table 51872
# Use the test runner's real level-two cgroup in the isolated network.
policy() {
    python3 - "$1" "$2" "${BASH_SOURCE[0]%/*}/../lib/unit-routes.py" <<'PY' | nft -f -
import runpy, sys, socket
from pathlib import Path
m=runpy.run_path(sys.argv[3])
group='/'.join(Path('/proc/self/cgroup').read_text().strip().split('::/')[-1].split('/')[:2])
assert len(group.split('/')) == 2
rules=m['rules']({'fake.service':dict(mode=sys.argv[1],region='test',bridges=[])},{'fake.service'},sys.argv[2],socket.if_nametoindex('vpn'),socket.if_nametoindex('lan'))
print(rules.replace('system.slice/fake.service',group))
PY
}
nft -f - <<'RULES'
table inet proof {
    counter physical {}
    counter vpn_packets {}
    chain out { type filter hook postrouting priority 0; policy accept;
        oifname "lan" ct mark 0x575653 counter name physical
        meta nfproto ipv4 oifname "vpn" counter name vpn_packets
    }
}
RULES
probe() { bash -c 'echo ok >/dev/udp/192.0.2.2/42042' 2>/dev/null || :; }
count() { nft -j list counter inet proof "$1" | jq -r '.nftables[] | .counter? // empty | .packets'; }
policy direct ''
probe
[[ $(count physical) == 1 ]]
policy vpn other
probe
[[ $(count vpn_packets) == 0 ]]
policy vpn test
probe
[[ $(count vpn_packets) == 1 ]]
ip link del vpn
probe
[[ $(count physical) == 1 ]]
nft list chain inet tunwisp_units check_units | grep -q 'packets 1 '
echo 'Cgroup traffic passed direct, mismatched region, matching tunnel and tunnel disappearance checks.'
