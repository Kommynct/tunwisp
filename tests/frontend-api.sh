#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export XDG_STATE_HOME=$scratch/client-state XDG_DATA_HOME=$scratch/data XDG_DATA_DIRS=$scratch/system
source <(sed '/^case "${1:-menu}" in/,$d' "$root/bin/walker-vpn" |
    sed "s|^root_dir=.*|root_dir=$root|")
mkdir -p "$scratch/"{run,state,view} "$XDG_DATA_DIRS/applications"
view=$scratch/view
cat > "$XDG_DATA_DIRS/applications/org.example.App.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Fixture App
Icon=fixture-icon
Exec=true
DESKTOP
app_closed() { return 0; }
app_processes() { return 0; }
refresh_desktop_launchers() { return 0; }

# Exercise the same service parser and diagnostics storage with disposable paths.
socket_response() {
    local request
    IFS= read -r request
    (
        service=$root/lib/service.sh
        source <(sed '/^case "${1:-}" in/,$d' "$service") "$root/lib" example
        run=$scratch/run state=$scratch/state view=$scratch/view
        diagnostic_file=$state/diagnostics.jsonl
        catalog_file=$state/catalog.json profile=$run/walkvpn0.conf
        guard_init() { return 0; }
        guard_armed() { return 1; }
        guard_set() { return 0; }
        pia_resolve() { printf '%s\n' 192.0.2.1; }
        nft() { cat >/dev/null; }
        setpriv() {
            # Consume the credential form without printing it. Curl emits a
            # status with --write-out even when --fail returns an error.
            cat >/dev/null
            printf '\n401'
            return 22
        }
        source <(sed -n '/^# One bounded JSON line/,$p' "$service") <<< "$request"
    )
}
lookup_id=org.example.App.desktop
client_api 1 version | jq -e '.ok and .data == 1' >/dev/null
client_api 1 status | jq -e '.ok and .data.connection == "disconnected"' >/dev/null
client_api 1 app-list | jq -e --arg id "$lookup_id" '
    .ok and (.data | any(.id == $id and .mode == "default" and .icon == "fixture-icon"))' >/dev/null

client_api 1 app-set "$lookup_id" vpn uk | jq -e '.ok' >/dev/null
client_api 1 app-list | jq -e --arg id "$lookup_id" '
    .ok and (.data | any(.id == $id and .mode == "vpn" and .region == "uk"))' >/dev/null
app_processes() { printf '12345\n'; }
if refused=$(client_api 1 app-set "$lookup_id" direct); then exit 1; fi
jq -e '.error.message == "Close the app first, then try again."' <<< "$refused" >/dev/null
app_processes() { return 0; }
client_api 1 app-set "$lookup_id" default | jq -e '.ok' >/dev/null

if refused=$(client_api 1 login <<< '{"username":"p12345678","password":"private-fixture-password"}'); then exit 1; fi
incident=$(jq -er '.error.id' <<< "$refused")
logs=$(read_logs)
jq -e --arg incident "$incident" '
    .backendAvailable and (.events | any(.id == $incident and
        .stage == "provider-login-https" and .exit_code == 22 and (.detail | contains("401")))) and
    (.events | any(.source == "client" and .stage == "app-running" and .app == "org.example.App.desktop"))
' <<< "$logs" >/dev/null
[[ $logs != *private-fixture-password* && $logs != *p12345678* ]]
[[ $(stat -c %a "$diagnostic_file") == 600 ]]

# Rotation retains recent history and limits both files.
awk 'BEGIN { for (i=0; i<3000; i++) print "{\"stage\":\"older-fixture-event\",\"detail\":\"rotation fixture\"}" }' >> "$diagnostic_file"
size=$(stat -c %s "$diagnostic_file")
diagnostic_id=fixture diagnostic_action=app-set diagnostic_failure rotation-test
[[ $(stat -c %s "$diagnostic_file.previous") == "$size" ]]
diagnostic_read "$diagnostic_file" | jq -e 'length == 100 and last.stage == "rotation-test"' >/dev/null
rg -Fq rotation-test "$diagnostic_file"
printf 'Versioned API, app routing, backend error correlation and private bounded logs passed.\n'
