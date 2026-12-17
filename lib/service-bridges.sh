# Read only the routing user's own command records, without root privileges.
direct_commands() {
    local home
    home=$(getent passwd "$account" | cut -d: -f6) || return 1
    [[ $home == /* ]] || return 1
    timeout 2 setpriv --reuid="$account" --regid="$(id -g "$account")" --clear-groups --no-new-privs \
        bash --noprofile --norc -c '
        for entry in "$1"/walker-vpn-command.*.desktop; do
            [[ -f $entry/mode && -f $entry/command-shim ]] || continue
            name=${entry##*/walker-vpn-command.}
            name=${name%.desktop}
            [[ $name =~ ^[a-zA-Z0-9_-]{1,64}$ ]] || continue
            [[ $(head -c 65 "$entry/command-shim") == "$name" && $(head -c 8 "$entry/mode") == direct ]] &&
                printf "%s\n" "$name"
        done
        exit 0' bash "$home/.local/state/walker-vpn/apps"
}

unit_routes() {
    python3 -I "${BASH_SOURCE[0]%/*}/unit-routes.py" "$1" "${2:-}"
}

service_bridges() {
    unit_routes sync "$1"
}

bridge_rules() {
    local dev=$1 link=$2 dns=$3 b u family prefix gateway
    b=$(< "/sys/class/net/$dev/ifindex") || return 1
    u=$(< "/sys/class/net/$link/ifindex") || return 1
    [[ $b =~ ^[1-9][0-9]*$ && $u =~ ^[1-9][0-9]*$ ]] || return 1
    # Expire permissions if the policy reader or maintenance timer stops.
    echo "add element inet walkervpn service_links { $b . $u }"
    echo "add element inet walkervpn service_bridges { $b }"
    echo "add rule inet walkervpn service_output meta oif $u ip6 hoplimit 255 icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-solicit } counter accept"
    echo "add rule inet walkervpn service_output meta oif $b meta oif @service_bridges udp sport 67 udp dport 68 counter accept"
    echo "add rule inet walkervpn service_output meta oif $b meta oif @service_bridges udp sport 547 udp dport 546 counter accept"
    echo "add rule inet walkervpn service_output meta oif $b meta oif @service_bridges ct state established,related counter accept"
    echo "add rule inet walkervpn service_output meta oif $b meta oif @service_bridges ip6 hoplimit 255 icmpv6 type { nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } counter accept"
    while read -r family prefix gateway; do
        [[ $family == ip || $family == ip6 ]] || continue
        [[ $prefix =~ ^[0-9a-f.:]+/[0-9]+$ && $gateway =~ ^[0-9a-f.:]+$ ]] || continue
        # Route after reverse NAT, before the FIB lookup. The existing tunnel
        # rule skips wgmark for both families. No global route is installed.
        echo "add rule inet walkervpn service_route meta iif $b meta iif @service_bridges $family saddr $prefix counter meta mark set $wgmark"
        echo "add rule inet walkervpn service_route meta iif $u $family daddr $prefix ct state established,related counter meta mark set $wgmark"
        echo "add rule inet walkervpn service_local $family daddr $prefix ct state established,related counter meta mark set $wgmark"
        echo "add rule inet walkervpn service_forward meta iif $b meta oif $u meta iif . meta oif @service_links $family saddr $prefix counter accept"
        echo "add rule inet walkervpn service_forward meta iif $u meta oif $b meta oif . meta iif @service_links $family daddr $prefix ct state established,related counter accept"
        if [[ $family == ip ]] && ipv4 "$dns"; then
            echo "add rule inet walkervpn service_dns meta iif $b meta iif @service_bridges ip saddr $prefix ip daddr $gateway meta l4proto { tcp, udp } th dport 53 dnat ip to $dns"
        fi
    done < <(ip -j address show dev "$dev" | jq -r '.[].addr_info[] | select(.scope=="global") | [if .family=="inet" then "ip" else "ip6" end, (.local+"/"+(.prefixlen|tostring)), .local] | @tsv')
}

sync_service_bridges() {
    local link= dev dns= chain discovered= protect=false
    [[ -n ${account:-} ]] || return 0
    local -a bridges=()
    link=$(physical_link) || link=
    discovered=$(service_bridges "$link") || return 1
    if [[ -f $run/region || ${1:-} == on || ( -e $run/armed && ${1:-} != off ) ]]; then
        protect=true
        if [[ -n $discovered ]]; then mapfile -t bridges <<< "$discovered"; fi
    fi
    {
        for chain in service_route service_local service_output service_forward service_dns; do
            echo "flush chain inet walkervpn $chain"
        done
        echo "flush set inet walkervpn service_links"
        echo "flush set inet walkervpn service_bridges"
        if [[ $protect == true && -n $link ]]; then
            echo "add rule inet walkervpn service_output meta mark $wgmark ct mark 0x575653 oifname \"$link\" counter accept"
        fi
        if (( ${#bridges[@]} )) && [[ -n $link ]]; then
            dns=$(link_dns "$link" | head -n1)
            for dev in "${bridges[@]}"; do
                bridge_rules "$dev" "$link" "$dns" || continue
            done
        fi
    } | nft -f -
}
