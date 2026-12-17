# Called from transport-kernel.sh inside its disposable network.
(
    account=fixture
    service_bridges() { echo guestbr; }
    ip link add guestbr type bridge
    ip link set guestbr up
    ip address add 10.44.0.1/24 dev guestbr
    ip -6 address add fd12:3456::1/64 dev guestbr nodad
    ip netns add guest
    ip link add guestport type veth peer name eth0 netns guest
    ip link set guestport master guestbr up
    ip -n guest link set eth0 up
    ip -n guest address add 10.44.0.2/24 dev eth0
    ip -n guest route add default via 10.44.0.1
    sysctl -qw net.ipv4.conf.guestbr.forwarding=1
    nft 'add table ip guestnat'
    nft 'add chain ip guestnat post { type nat hook postrouting priority srcnat; policy accept; }'
    nft 'add rule ip guestnat post ip saddr 10.44.0.0/24 oifname "uplink" masquerade'
    ip -n guest -6 addr add fd12:3456::2/64 dev eth0 nodad
    ip -n guest -6 route add default via fd12:3456::1
    sysctl -qw net.ipv6.conf.all.forwarding=1
    nft 'add table ip6 guestnat'
    nft 'add chain ip6 guestnat post { type nat hook postrouting priority srcnat; policy accept; }'
    nft 'add rule ip6 guestnat post ip6 saddr fd12:3456::/64 oifname "uplink" masquerade'
    mkdir -p /etc/netns/guest
    echo 'nameserver 10.44.0.1' > /etc/netns/guest/resolv.conf
    guard_set on
    guard_check on
    sysctl -qw net.ipv4.conf.guestbr.rp_filter=2
    reachable guest 192.0.2.2
    [[ $(resolve guest) == 203.0.113.41 ]]
    reachable guest 2001:db8::2
    service_bridges() { :; }
    sync_service_bridges
    unreachable guest 192.0.2.2
    unreachable guest 2001:db8::2
    service_bridges() { echo guestbr; }
    sync_service_bridges
    reachable guest 192.0.2.2
    [[ $(resolve guest) == 203.0.113.41 ]]
    reachable guest 2001:db8::2
    echo 'Service bridge follows exclusion, revocation and re-exclusion.'
    service_bridges() { :; }
    sync_service_bridges
    ip netns del guest
    ip link del guestbr
    nft delete table ip guestnat
    nft delete table ip6 guestnat
)
