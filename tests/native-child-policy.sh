#!/usr/bin/env bash
set -euo pipefail
scratch=$(mktemp -d)
trap 'if [[ ${app_pid:-} ]]; then kill "$app_pid" 2>/dev/null || :; fi; rm -rf "$scratch"' EXIT
export XDG_STATE_HOME=$scratch/state XDG_DATA_HOME=$scratch/data
lib=$(cd -- "${BASH_SOURCE[0]%/*}/../lib" && pwd)
source "$lib/desktop.sh"
record=$desktop_root/fixture-player.desktop
mkdir -p "$record" "$desktop_data/applications"
printf '%s\n' native > "$record/kind"
printf '%s\n' vpn > "$record/mode"
printf '%s\n' '[Desktop Entry]' 'Name=Fixture player' 'Exec=fixture-player' > "$record/generated"
desktop_feedback=stderr
notify() { printf '%s\n' "$*" >&2; }
launch_desktop_protected() { printf '%s\0' "$@" >> "$scratch/launches"; }
required_kind=native

bash -c 'exec -a fixture-player python3 -c "import time; time.sleep(30)"' &
app_pid=$!
for ((i=0; i<50; i++)); do
    if [[ $(app_processes fixture-player.desktop native "$record/generated") == "$app_pid" ]]; then break; fi
    sleep .02
done
[[ $i -lt 50 ]]
if desktop_launch fixture-player.desktop -- worker /nix/store/test/bin/player 2>"$scratch/error"; then exit 1; fi
[[ ! -e $scratch/launches ]]
rg -q 'Quit the existing app' "$scratch/error"
kill "$app_pid"
wait "$app_pid" || :
app_pid=

printf '%s\n' flatpak > "$record/kind"
repair_flatpak_export() { :; }
if desktop_launch fixture-player.desktop -- worker 2>"$scratch/error"; then exit 1; fi
rg -q 'requires a saved native' "$scratch/error"
[[ ! -e $scratch/launches ]]
printf '%s\n' native > "$record/kind"

desktop_launch fixture-player.desktop -- worker /nix/store/test/bin/player '' 'two words'
mapfile -d '' -t delivery < "$scratch/launches"
[[ ${#delivery[@]} == 7 && ${delivery[0]} == vpn && ${delivery[1]} == native &&
   ${delivery[2]} == fixture-player && ${delivery[4]} == /nix/store/test/bin/player &&
   -z ${delivery[5]} && ${delivery[6]} == 'two words' ]]
printf 'Native child dispatch preserved the requested executable and arguments and rejected unprotected and mismatched app instances.\n'
