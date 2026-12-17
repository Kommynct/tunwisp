#!/usr/bin/env bash
set -euo pipefail
lib=$(cd -- "${BASH_SOURCE[0]%/*}/../lib" && pwd)
source <(sed '/^case "${1:-}" in/,$d' "$lib/service.sh") "$lib" example
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
run=$scratch/run state=$scratch/state view=$scratch/view
mkdir "$run" "$state" "$view"
profile=$run/walkvpn0.conf
diagnostic_file=$scratch/log
touch "$state/pia-login.cred"
echo on > "$state/startup-mode"
echo uk > "$state/startup-region"
guard_init() { :; }
guard_armed() { [[ -e $run/armed ]]; }
guard_set() { [[ $1 == on ]] || exit 1; touch "$run/armed"; }
publish_status() { :; }
ip() { echo "$routes"; }
connect_host() {
    echo "$1 ${2:-}" >> "$scratch/requests"
    [[ ${fail_renew:-no} == no ]] || return 1
    echo "$1" > "$run/region"
    rm -f "$run/retrying"
}
for routes in '[]' '[{"dev":"eth0","flags":["linkdown"]}]'; do
    startup_connect
    [[ -f $run/armed && ! -e $run/startup-attempt && ! -e $scratch/requests ]]
done
routes='[{"dev":"eth0","flags":[]}]'
startup_connect
[[ -f $run/startup-done && $(<"$run/region") == uk ]]
tunnel_is_up() { return 0; }
latest_handshake() { echo "$stamp"; }
tunnel_down() { echo down >> "$scratch/actions"; }
tunnel_up() { echo up >> "$scratch/actions"; }
echo 'Endpoint = 192.0.2.1:123' > "$profile"
touch -d '5 minutes ago' "$profile"
stamp=0
recover
recover
[[ $(wc -l <"$scratch/actions") == 2 && ! -e $run/rekey-attempt ]]
touch -d '1 minute ago' "$run/retrying"
recover
[[ $(tail -1 "$scratch/requests") == 'uk 192.0.2.1' && -e $run/rekey-attempt ]]
stamp=$EPOCHSECONDS
recover
[[ ! -e $run/rekey-attempt ]]
stamp=0
fail_renew=yes
touch -d '1 minute ago' "$run/retrying"
recover
touch -d '1 minute ago' "$run/retrying"
recover
[[ $(wc -l <"$scratch/requests") == 3 && $(wc -l <"$scratch/actions") == 6 && -e $run/armed ]]
echo 'Boot guard, uplink deferral, same-region renewal, fallback and cooldown passed.'
# Exercise the actual PIA server selection without making provider requests.
wg() { printf '%s\n' dummy; }
api_request() {
    cat >/dev/null
    echo "$2" >> "$scratch/peers"
    jq -nc --arg ip "$2" --arg key "$(printf 'A%.0s' {1..43})=" \
        '{status:"OK",peer_pubkey:"dummy",peer_ip:"10.1.1.2",server_ip:$ip,
          server_port:51820,server_key:$key,dns_servers:["10.1.1.1"]}'
}
catalog='[{"id":"uk","servers":{"wg":[{"cn":"a.invalid","ip":"192.0.2.1"},{"cn":"b.invalid","ip":"192.0.2.2"}]}}]'
pia_profile "$catalog" uk dummy "$scratch/new" 192.0.2.1 >/dev/null
[[ $(< "$scratch/peers") == 192.0.2.2 ]]
echo 'Renewal prefers another peer in the selected region.'
