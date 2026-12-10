#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
source "$root/lib/desktop.sh"
notify() { printf '%s\n' "$1" >> "$scratch/notice"; }
sleep() { :; }
run_protected() {
    printf '%s\n' "$launch_job" >> "$scratch/jobs"
    printf '%s\n' "$*" >> "$scratch/attempts"
    if [[ $(wc -l < "$scratch/attempts") == 1 ]]; then
        printf 'RETRY\n' > "$launch_error_file"
        return 1
    fi
}
launch_desktop_protected vpn native org.example.Client client 'two words'
[[ $(wc -l < "$scratch/attempts") == 2 && ! -e $scratch/notice ]]
[[ $(sort -u "$scratch/attempts" | wc -l) == 1 ]]
[[ $(sort -u "$scratch/jobs" | wc -l) == 1 ]]
run_protected() { printf 'ERROR Connect the host VPN first.\n' > "$launch_error_file"; return 1; }
if launch_desktop_protected vpn native org.example.Client client; then exit 1; fi
rg -q '^Connect the host VPN first\. \(incident [a-f0-9-]{36}\)$' "$scratch/notice"
printf 'Launch retries only a pre-start shutdown conflict.\n'

flatpak() {
    local attempts=0
    if [[ -f $scratch/flatpak-attempts ]]; then attempts=$(< "$scratch/flatpak-attempts"); fi
    (( ++attempts ))
    printf '%s\n' "$attempts" > "$scratch/flatpak-attempts"
    if [[ ${flatpak_teardown:-} == lasting || $attempts -lt 4 ]]; then
        printf 'org.example.Client\t54123\n'
    fi
}
ps() {
    if [[ ${flatpak_teardown:-} == live ]]; then printf '54123 1 S\n'; fi
}
app_closed org.example.Client.desktop flatpak "$scratch/placeholder"
[[ $(< "$scratch/flatpak-attempts") == 4 ]]
rm "$scratch/flatpak-attempts"
if flatpak_teardown=live app_closed org.example.Client.desktop flatpak "$scratch/placeholder"; then exit 1; fi
[[ $(< "$scratch/flatpak-attempts") == 1 ]]
rm "$scratch/flatpak-attempts"
if flatpak_teardown=lasting app_closed org.example.Client.desktop flatpak "$scratch/placeholder"; then exit 1; fi
[[ $(< "$scratch/flatpak-attempts") == 51 ]]
printf 'Flatpak launch waits for a stale teardown entry and still refuses a live app.\n'
