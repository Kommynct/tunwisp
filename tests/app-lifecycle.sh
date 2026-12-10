#!/usr/bin/env bash
set -euo pipefail
lib=$(cd -- "${BASH_SOURCE[0]%/*}/../lib" && pwd)
source "$lib/session-env.sh"
source "$lib/app-service.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
run=$scratch
account=example
app_netns_dir=$scratch/netns
mkdir "$app_netns_dir"
getent() { printf 'example:x:1000:100:Example:/home/example:/bin/sh\n'; }
acquire() { :; }
guard_init() { :; }
tunnel_is_up() { [[ -e $run/host-up ]]; }
fail() { return 1; }
start_forwarded_app() { printf '%s\n' "$mode" > "$run/forwarded"; }
start_app_tunnel() {
    printf '%s\n' "$1" > "$run/selected"
    touch "$work/partial-profile"
    [[ ! -e $run/fail-dedicated ]]
}
run_app_in_namespace() { touch "$run/launched"; }
wait_for_app_processes() { :; }
request='{"mode":"vpn","kind":"native","app_id":"org.example.Client","job":"00000000-0000-0000-0000-000000000001","argv":["example-client"]}'

touch "$run/armed"
(launch_app)
[[ $(< "$run/selected") == optimal && -e $run/launched && ! -e $run/forwarded ]]
[[ -e $run/armed && ! -e $run/host-up ]]
rm "$run/selected" "$run/launched"
touch "$run/fail-dedicated"
if (launch_app); then exit 1; fi
[[ $(< "$run/selected") == optimal && ! -e $run/launched && ! -e $run/forwarded ]]
[[ -z $(find "$run" -maxdepth 1 -name 'app.*' -print -quit) ]]
rm "$run/selected" "$run/fail-dedicated"

touch "$run/host-up"
(launch_app)
[[ $(< "$run/forwarded") == vpn && -e $run/launched && ! -e $run/selected ]]
rm "$run/forwarded" "$run/launched"
(request=$(jq -c '.region = "test-location"' <<< "$request"); launch_app)
[[ $(< "$run/selected") == test-location && -e $run/launched && ! -e $run/forwarded ]]
rm "$run/selected" "$run/launched" "$run/host-up"
(request=$(jq -c '.mode = "direct"' <<< "$request"); launch_app)
[[ $(< "$run/forwarded") == direct && -e $run/launched && ! -e $run/selected ]]
printf 'VPN-only launches use the active host tunnel or a dedicated tunnel, and failures never fall back to direct routing.\n'

# Simulate the creator starting cleanup while a second launch still holds a
# lease and then detaches. Its final namespace scan must hold an exclusive lease.
work=$run/work
mkdir "$work"
namespace=wv0123456789 app_iface=fixture mode=vpn region=host
active_record=$run/active-native-org.example.Client
printf '%s %s %s %s %s\n' "$namespace" "$app_iface" "$mode" "$work" "$region" > "$active_record"
cleanup_uid=1000
exec {active_lease}>"$work/lease"
(
    flock -s 9
    touch "$run/shared"
    while [[ ! -e $run/cleanup-started ]]; do sleep .01; done
    touch "$run/detached"
) 9<"$work/lease" &
repeat=$!
while [[ ! -e $run/shared ]]; do sleep .01; done
wait_for_app_processes() {
    [[ $1 == "$namespace" && $2 == "$cleanup_uid" && -e $run/detached ]]
    if flock -sn "$work/lease" true; then return 1; fi
    [[ -f $active_record ]]
    touch "$run/rescanned"
}
touch "$run/cleanup-started"
app_cleanup
wait "$repeat"
[[ -e $run/rescanned && ! -e $active_record && ! -e $work ]]
printf 'Cleanup rescans after the final repeat-launch lease is released.\n'
