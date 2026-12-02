#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
source "$root/lib/client-api.sh"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
view=$scratch
socket=$scratch/walker-vpn.sock
diagnostic_file=$scratch/diagnostics.jsonl
diagnostic_failure() { :; }
diagnostic_read() { printf '[{"id":"local","time":2}]\n'; }

socket_response() {
    local payload action
    IFS= read -r payload
    action=$(jq -r .action <<< "$payload")
    case $action in
        status) printf '{"connection":"connected","kill":"on","region":"fixture"}\n' ;;
        diagnostics) printf '[{"id":"service","time":1}]\n' ;;
        login)
            jq -e '.username == "fixture" and .password == "fixture-password" and
                .provider == "pia" and (.id | length == 36)' <<< "$payload" >/dev/null || return 1
            printf '{"error":"PIA login failed.","id":"fixture-incident"}\n'
            ;;
        *) return 1 ;;
    esac
}

client_api 1 version | jq -e '.ok and .data == 1' >/dev/null
frontend_request status | jq -e '.connection == "connected" and .kill == "on"' >/dev/null
client_api 1 logs | jq -e '.ok and .data.backendAvailable and
    (.data.events | map(.id)) == ["service","local"]' >/dev/null
if result=$(client_api 1 login <<< '{"username":"fixture","password":"fixture-password"}'); then exit 1; fi
jq -e '.error == {"code":"service-failed","message":"PIA login failed.","id":"fixture-incident"}' <<< "$result" >/dev/null
[[ $result != *fixture-password* ]]
printf 'Version, status, merged logs and login error handling passed.\n'
