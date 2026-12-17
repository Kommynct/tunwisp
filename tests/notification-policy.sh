#!/usr/bin/env bash
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/../lib/desktop.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
diagnostic_file=$scratch/log
systemctl() { echo "$phase"; return 1; }
notify() { echo "$*" > "$scratch/notice"; }
run_protected() { echo "$frame" > "$launch_error_file"; return "$result"; }
check_exit() {
    local status=0
    rm -f "$scratch/notice"
    launch_desktop_protected direct native "$1" program || status=$?
    [[ $status == "$2" ]]
    if [[ $3 == quiet ]]; then [[ ! -e $scratch/notice ]]; else [[ -s $scratch/notice ]]; fi
}
phase=running frame=APP-EXIT result=2
check_exit walker-vpn-command.fixture 2 quiet
check_exit example 2 notice
result=139
check_exit walker-vpn-command.fixture 139 notice
frame=RESULT-UNAVAILABLE result=1
check_exit example 1 notice
phase=stopping
check_exit example 1 quiet
frame=READY
check_exit example 1 quiet
phase=running frame='ERROR policy rejected'
check_exit walker-vpn-command.fixture 1 notice
echo 'Command status, crash, rejection and shutdown notification tests passed.'
