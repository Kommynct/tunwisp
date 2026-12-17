#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
source "$root/lib/desktop.sh"
source "$root/lib/session-env.sh"
source "$root/lib/client-api.sh"
source <(sed -n '/^run_protected() {/,/^}/p' "$root/bin/walker-vpn")

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
view=$scratch/view
mkdir "$view"
printf '{"connection":"connected","kill":"on","region":"us_chicago","token":"secret-fixture-token"}\n' > "$view/status.json"
socket=$scratch/test.sock
python3 - "$socket" <<'PY'
import socket
import sys

with socket.socket(socket.AF_UNIX) as server:
    server.bind(sys.argv[1])
PY
diagnostic_file=$scratch/client.jsonl
diagnostic_source=client
app_region=fixture-region
notify() { printf '%s\n' "$1" > "$scratch/notice"; }
socat() {
    local header
    IFS= read -r header
    jq -r .job <<< "$header" > "$scratch/job"
    cat >/dev/null
    if [[ $fixture == no-ready ]]; then return 42; fi
    printf 'READY\napp stdout\n'
    if [[ $fixture == after-ready ]]; then return 42; fi
    return 0
}
call() {
    local job header
    job=$(< "$scratch/job")
    IFS= read -r header
    jq -e --arg job "$job" '.job == $job and .id == $job' <<< "$header" >/dev/null || exit 42
    if [[ $fixture == result-missing ]]; then return 1; fi
    if [[ $fixture == app-exit ]]; then printf '137\n'; return; fi
    printf '0\n'
}

fixture=no-ready
if launch_desktop_protected vpn native org.example.App program secret-argument 2>"$scratch/stderr"; then exit 1; fi
job=$(< "$scratch/job")
rg -q "Could not launch the application with its network policy.*$job" "$scratch/notice"
jq -se --arg job "$job" '
    all(.[]; .id == $job and .app == "org.example.App" and .route == "vpn" and .region == "fixture-region") and
    (map(.stage) | sort == ["launch-no-ready-frame","launch-notified-before-ready","launch-socket-transport"])
' "$diagnostic_file" >/dev/null

fixture=result-missing
if launch_desktop_protected vpn native org.example.App program secret-argument >"$scratch/out"; then exit 1; fi
job=$(< "$scratch/job")
missing_job=$job
rg -q "could not confirm how the application exited.*$job" "$scratch/notice"
[[ $(< "$scratch/out") == 'app stdout' ]]
jq -se --arg job "$job" '
    map(select(.id == $job) | .stage) == ["launch-result-unavailable","launch-notified-result-unavailable"]
' "$diagnostic_file" >/dev/null
if rg -q 'secret-argument|app stdout' "$diagnostic_file"; then exit 1; fi

fixture=success
rm "$scratch/notice"
launch_desktop_protected vpn native org.example.App program >"$scratch/out"
[[ ! -e $scratch/notice && $(< "$scratch/out") == 'app stdout' ]]

fixture=app-exit
if launch_desktop_protected vpn native org.example.App program >"$scratch/out"; then exit 1; fi
job=$(< "$scratch/job")
rg -q "application exited with status 137.*$job" "$scratch/notice"
jq -se --arg job "$job" '
    map(select(.id == $job) | .stage) == ["app-exit","launch-notified-app-exit"]
' "$diagnostic_file" >/dev/null
job=$missing_job

fixture=after-ready
if launch_desktop_protected vpn native org.example.App program >"$scratch/out"; then exit 1; fi
job=$(< "$scratch/job")
rg -q "Communication with Tunwisp ended unexpectedly.*$job" "$scratch/notice"
jq -se --arg job "$job" '
    map(select(.id == $job) | .stage) == ["launch-socket-transport","launch-notified-after-ready"]
' "$diagnostic_file" >/dev/null
job=$missing_job

source <(sed '/^case "\${1:-}" in/,$d' "$root/lib/service.sh") "$root/lib" example
run=$scratch
view=$scratch/view
diagnostic_file=$scratch/service.jsonl
diagnostic_action=app-result
request=$(jq -nc --arg job "$job" '{$job}')
if control_action app-result; then exit 1; fi
jq -e --arg job "$job" '.id == $job and .stage == "app-result-missing"' "$diagnostic_file" >/dev/null
printf '0\n' > "$run/result-$job"
[[ $(control_action app-result) == 0 && ! -e $run/result-$job ]]

diagnostic_app=org.example.App diagnostic_kind=native diagnostic_route=vpn diagnostic_region=fixture-region
diagnostic_namespace=wv0123456789 diagnostic_started=$EPOCHREALTIME diagnostic_start_system=old-system
diagnostic_id=$job diagnostic_action=app diagnostic_backend=current-backend
INVOCATION_ID=0123456789abcdef0123456789abcdef
WALKER_VPN_SUPERVISOR_DIAGNOSTICS=1
diagnostic_track_launch
SERVICE_RESULT=timeout EXIT_STATUS=KILL diagnostic_finish_launch
[[ ! -e $run/request-$INVOCATION_ID ]]
diagnostic_track_launch
diagnostic_untrack_launch
SERVICE_RESULT=exit-code EXIT_STATUS=143 diagnostic_finish_launch
jq -se --arg job "$job" '
    [ .[] | select(.stage == "supervisor-stopped") ] |
    length == 1 and (.[0] | .id == $job and .detail == "timeout/KILL" and .kind == "native" and
        .namespace == "wv0123456789" and .host == ["connected","on","us_chicago"])
' "$diagnostic_file" >/dev/null
report=$(jq -sc '{backendAvailable:true,events:.}' "$scratch/client.jsonl" "$diagnostic_file" |
    jq -c --arg filter "$job" -f "$root/lib/incident-report.jq")
jq -e --arg job "$job" --arg invocation "$INVOCATION_ID" '
    .backendAvailable and (.incidents | length == 1) and (.incidents[0] |
        .id == $job and .app == "org.example.App" and .route == "vpn" and
        .region == "fixture-region" and .host == "connected/on/us_chicago" and
        .steps == ["cli:launch-result-unavailable","cli:launch-notified-result-unavailable",
            "svc:app-result-missing","svc:supervisor-stopped"] and
        .details == "timeout/KILL" and ([.invocations] | flatten | index($invocation) != null))
' <<< "$report" >/dev/null
[[ $report != *secret-fixture-token* ]]
printf 'Compact launch diagnostics correlate transport, supervisor termination and exit reporting without recording app input or output.\n'
