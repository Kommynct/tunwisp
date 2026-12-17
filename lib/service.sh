set -uo pipefail
umask 077
export LC_ALL=C
lib=$1
account=$2
shift 2
source "$lib/guard.sh"
source "$lib/pia.sh"
source "$lib/app-service.sh"
source "$lib/session-env.sh"

diagnostic_file=$state/diagnostics.jsonl
diagnostic_source=service
diagnostic_id=$(< /proc/sys/kernel/random/uuid)
diagnostic_action=${1:-request}
diagnostic_backend=
if [[ $lib =~ ^/nix/store/([a-z0-9]{12})[a-z0-9]{20}-walker-vpn-backend$ ]]; then
    diagnostic_backend=${BASH_REMATCH[1]}
fi

fail() {
    diagnostic_failure rejected 1 "$1"
    printf '%s\n' "$1" >&2
    return 1
}

view=/run/walker-vpn-view
catalog_file=$state/catalog.json

startup_mode() {
    local mode=off
    if [[ -f $state/startup-mode ]]; then mode=$(< "$state/startup-mode"); fi
    case $mode in
        remember|on) printf '%s\n' "$mode" ;;
        *) printf 'off\n' ;;
    esac
}

save_startup_state() {
    local name=$1 value=$2 temp
    temp=$(mktemp "$state/.startup.XXXXXXXX") || return 1
    if printf '%s\n' "$value" > "$temp" && mv -fT -- "$temp" "$state/$name"; then
        return 0
    fi
    rm -f -- "$temp"
    return 1
}

# Provider traffic uses the main table, even while the host uses WireGuard.
uplink_ready() {
    ip -j -4 route show table main default |
        jq -e 'any(.[]; .dev != null and ((.flags // []) | index("linkdown") == null))' >/dev/null
}

arm_host_guard() {
    if [[ ! -e $run/preference-off ]] && ! guard_armed; then
        diagnostic_run host-arm-kill-switch guard_set on || return 1
    fi
}

startup_connect() {
    local mode region=off code=0
    [[ ! -e $run/startup-done ]] || return 0
    if [[ -f $run/region || ! -f $state/pia-login.cred ]]; then
        touch "$run/startup-done"
        return
    fi
    mode=$(startup_mode)
    if [[ -f $state/startup-region ]]; then region=$(< "$state/startup-region"); fi
    if [[ $region == off || $region == '' ]] || ! valid_region "$region"; then
        region=optimal
        if [[ $mode == remember ]]; then mode=off; fi
    fi
    if [[ $mode == off ]]; then
        touch "$run/startup-done"
        return
    fi
    if [[ -f $run/startup-attempt ]]; then
        (( EPOCHSECONDS - $(stat -c %Y "$run/startup-attempt") >= 30 )) || return 0
    fi
    diagnostic_run firewall-initialize guard_init || return 1
    arm_host_guard || return 1
    # A boot without carrier is not a failed login. Retry on the next tick.
    uplink_ready || return 0
    touch "$run/startup-attempt" || return 1
    printf '%s\n' "$region" > "$run/pending-region" || return 1
    publish_status || :
    diagnostic_run startup-connect connect_host "$region" || code=$?
    rm -f "$run/pending-region"
    if (( code == 0 )); then
        touch "$run/startup-done" &&
            save_startup_state startup-region "$(< "$run/region")"
    else
        return "$code"
    fi
}

status() {
    local connection=disconnected kill region= last now has_login=false
    [[ -f $state/pia-login.cred ]] && has_login=true
    kill=$(guard_status)
    if [[ -f $run/pending-region ]]; then
        region=$(< "$run/pending-region")
        connection=connecting
    elif [[ -f $run/region ]]; then
        region=$(< "$run/region")
        connection=reconnecting
        if tunnel_is_up; then
            last=$(latest_handshake) || last=
            now=$EPOCHSECONDS
            if [[ $last =~ ^[1-9][0-9]*$ ]] && (( now - last < 180 )); then
                connection=connected
            elif [[ -z $last || $last == 0 ]] && [[ ! -e $run/retrying ]]; then
                connection=connecting
            fi
        fi
    fi
    jq -nc --arg connection "$connection" --arg kill "$kill" --arg region "$region" \
        --argjson login "$has_login" --arg startup "$(startup_mode)" '{$connection,$kill,$region,$login,$startup}'
}

publish_view() {
    local name=$1 value=$2 temp
    [[ ! -f $view/$name || $(< "$view/$name") != "$value" ]] || return 0
    temp=$(mktemp "$view/.update.XXXXXXXX") || return 1
    if printf '%s\n' "$value" > "$temp" && chmod 644 "$temp" && mv -f "$temp" "$view/$name"; then
        return 0
    fi
    rm -f "$temp"
    return 1
}

publish_status() {
    local value
    value=$(status) && publish_view status.json "$value"
}

acquire() {
    exec {lock}>"$run/manager.lock"
    flock -w 65 "$lock"
}

release() {
    exec {lock}>&-
    unset lock
}

refresh_catalog() {
    local locations
    if ! diagnostic_run provider-catalog pia_catalog > "$state/catalog.tmp" ||
        ! locations=$(jq -ec '[.[] | {id,name,country}]' "$state/catalog.tmp") ||
        ! mv -f "$state/catalog.tmp" "$catalog_file"; then
        rm -f "$state/catalog.tmp"
        return 1
    fi
    rm -f "$run/region-ranking"
    publish_view locations.json "$locations"
}

get_catalog() {
    if [[ ! -s $catalog_file ]] || [[ -n $(find "$catalog_file" -mmin +60 -print) ]]; then
        refresh_catalog || [[ -s $catalog_file ]] || return 1
    fi
    cat "$catalog_file"
}

save_login() (
    local username password token temporary
    local filter='strings | select(index("\u0000") == null and index("\n") == null and index("\r") == null)'
    username=$(diagnostic_run credential-format jq -er ".username | $filter" <<< "$request") || return 1
    password=$(diagnostic_run credential-format jq -er ".password | $filter" <<< "$request") || return 1
    token=$(diagnostic_run provider-token pia_token "$username" "$password") || return 1
    temporary=$(mktemp -d "$state/login.XXXXXXXX") || return 1
    trap 'rm -rf -- "$temporary"' EXIT
    printf '%s\n%s\n' "$username" "$password" |
        diagnostic_run credential-encrypt systemd-creds encrypt --with-key=host --name=pia-login - "$temporary/credential" >&2 ||
        return 1
    diagnostic_run credential-install mv -fT -- "$temporary/credential" "$state/pia-login.cred" || return 1
    rm -f "$run/pia-token"
    printf '%s\n' "$token" > "$run/pia-token" || rm -f "$run/pia-token"
)

saved_token() {
    local login username password token
    if [[ -s $run/pia-token && -z $(find "$run/pia-token" -mmin +10 -print) ]]; then
        cat "$run/pia-token"
        return
    fi
    login=$(diagnostic_run credential-decrypt systemd-creds decrypt --name=pia-login "$state/pia-login.cred" -) || return 1
    [[ $login == *$'\n'* ]] || { diagnostic_failure saved-credential-format; return 1; }
    username=${login%%$'\n'*}
    password=${login#*$'\n'}
    token=$(diagnostic_run provider-token pia_token "$username" "$password") || return 1
    printf '%s\n' "$token" > "$run/pia-token" || rm -f "$run/pia-token"
    printf '%s\n' "$token"
}

build_profile() {
    local region=$1 output=$2 catalog token
    [[ -f $state/pia-login.cred ]] || { diagnostic_failure credential-missing; return 1; }
    catalog=$(get_catalog) && token=$(saved_token) || return 1
    if ! diagnostic_run provider-wireguard-profile pia_profile "$catalog" "$region" "$token" "$output" "${3:-}"; then
        rm -f "$run/pia-token"
        return 1
    fi
}

connect_host() {
    local wanted=$1 temp selected saved=0 diagnostic_region=$1
    temp=$(diagnostic_run host-connect-workdir mktemp -d "$run/connect.XXXXXXXX") || return 1
    # Arm before provider requests and remain fail-closed on failure.
    arm_host_guard || { rm -rf -- "$temp"; return 1; }
    if ! selected=$(build_profile "$wanted" "$temp/provider.conf" "${2:-}") ||
        ! diagnostic_run host-profile-prepare make_host_profile "$temp/provider.conf" "$temp/host.conf"; then
        rm -rf -- "$temp"
        return 1
    fi
    if [[ -e $profile ]]; then
        diagnostic_run host-profile-backup cp -f "$profile" "$temp/previous.conf" || { rm -rf -- "$temp"; return 1; }
        saved=1
    fi
    if ! diagnostic_run host-tunnel-down tunnel_down; then
        rm -rf -- "$temp"
        return 1
    fi
    if diagnostic_run host-profile-install mv -f "$temp/host.conf" "$profile" &&
        diagnostic_run host-tunnel-up tunnel_up; then
        printf '%s\n' "$selected" > "$run/region"
        if [[ -f $state/service-routes.json ]]; then sync_service_bridges || return 1; fi
        touch "$profile"
        if [[ ! -e $run/preference-off ]]; then rm -f "$run/preview"; fi
        rm -f -- "$run/retrying"
        rm -rf -- "$temp"
        return 0
    fi
    # The previous selected region stays desired even if rollback needs retries.
    if (( saved )); then
        if diagnostic_run host-rollback-down tunnel_down &&
            diagnostic_run host-profile-restore mv -f "$temp/previous.conf" "$profile"; then
            diagnostic_run host-rollback-up tunnel_up || :
        fi
    elif diagnostic_run host-cleanup-down tunnel_down; then
        rm -f "$profile" "$run/region"
        guard_peer '' || :
    fi
    rm -rf -- "$temp"
    return 1
}

disconnect_host() {
    local code=0
    # Prevent automatic recovery before attempting to remove the tunnel.
    rm -f "$run/region" "$run/retrying" || return 1
    if diagnostic_run host-tunnel-down tunnel_down; then
        rm -f "$profile" && guard_peer '' || code=1
    else
        code=1
    fi
    diagnostic_run kill-switch-off guard_set off || return 1
    return "$code"
}

recover() {
    [[ -f $run/region && -f $profile ]] || return 0
    local now last reason=tunnel-down diagnostic_region
    diagnostic_region=$(< "$run/region")
    valid_region "$diagnostic_region" || diagnostic_region=
    now=$EPOCHSECONDS
    if tunnel_is_up; then
        last=$(latest_handshake) || last=
        if [[ $last =~ ^[1-9][0-9]*$ ]] && (( now - last < 180 )); then
            rm -f "$run/retrying" "$run/rekey-attempt"
            return 0
        fi
        (( now - $(stat -c %Y "$profile") >= 35 )) || return 0
        reason=handshake-missing-or-stale
    fi
    if [[ -f $run/retrying ]]; then
        (( now - $(stat -c %Y "$run/retrying") >= 30 )) || return 0
    fi
    uplink_ready || return 0
    # Restart once locally. If that fails, renew the peer in the same region.
    # Keep the old profile until the replacement has been provisioned.
    if [[ -f $run/retrying && -n $diagnostic_region && $diagnostic_region != optimal &&
          -f $state/pia-login.cred ]] &&
        { [[ ! -e $run/rekey-attempt ]] || (( now - $(stat -c %Y "$run/rekey-attempt") >= 300 )); }; then
        local previous
        previous=$(awk '$1 == "Endpoint" {split($3,a,":"); print a[1]; exit}' "$profile")
        touch "$run/rekey-attempt" "$run/retrying" || return 1
        if diagnostic_run recovery-renew-profile connect_host "$diagnostic_region" "$previous"; then
            return 0
        fi
    fi
    touch "$run/retrying" || return 1
    diagnostic_failure "$reason" 1 "Attempting tunnel recovery."
    diagnostic_run recovery-tunnel-down tunnel_down && diagnostic_run recovery-tunnel-up tunnel_up
}

maintain() {
    local app_peers=false
    find "$run" -maxdepth 1 -type f -name 'result-*' -mmin +5 -delete || :
    exec {lock}>"$run/manager.lock"
    flock -n "$lock" || return 0
    rm -f "$run/pending-region"
    if compgen -G "$run/app-peer-wv*" >/dev/null; then app_peers=true; fi
    if [[ -e $run/armed || -f $run/region || $app_peers == true || -f $state/service-routes.json ]]; then
        if ! diagnostic_run firewall-initialize guard_init ||
            { [[ $app_peers == true ]] && ! diagnostic_run firewall-restore-app-peers guard_app_peers; }; then
            publish_status || :
            return 1
        fi
    fi
    if [[ -f $run/preview ]] && (( EPOCHSECONDS >= $(< "$run/preview") )); then
        diagnostic_run kill-switch-off guard_set off || return 1
    fi
    if ! startup_connect || ! recover; then
        publish_status || :
        return 1
    fi
    if [[ ! -s $view/locations.json && -s $catalog_file ]]; then
        local locations
        locations=$(jq -ec '[.[] | {id,name,country}]' "$catalog_file") &&
            publish_view locations.json "$locations"
    fi
    publish_status
}

control_action() {
    local command=$1 selection provider diagnostic_region=
    case "$command" in
        service-list) unit_routes list; return ;;
        service-set)
            acquire || return 1
            guard_init || return 1
            unit_routes set "$(physical_link || :)" <<< "$request" >/dev/null || return 1
            sync_service_bridges || return 1
            jq -c '{unit,mode,region}' <<< "$request"
            return ;;
        status) status; return ;;
        diagnostics) diagnostic_read "$diagnostic_file"; return ;;
        locations)
            if [[ -s $catalog_file ]]; then
                jq -ec '[.[] | {id,name,country}]' "$catalog_file"
                return
            fi
            ;;
        app-result)
            selection=$(jq -er '.job | strings' <<< "$request") &&
                [[ $selection =~ ^[a-f0-9-]{36}$ ]] || return 1
            local diagnostic_id=$selection
            if [[ ! -f $run/result-$selection ]]; then
                diagnostic_failure app-result-missing
                return 1
            fi
            diagnostic_run app-result-read cat "$run/result-$selection" &&
                diagnostic_run app-result-remove rm -f "$run/result-$selection"
            return
            ;;
        app) launch_app; return ;;
        login|forget|refresh|connect|disconnect|kill-on|kill-off|kill-preview|startup-set) ;;
        *) fail 'Unknown VPN action.'; return ;;
    esac
    diagnostic_run manager-lock acquire || { fail 'The VPN service is busy.'; return; }
    if [[ $command != forget && $command != kill-off && $command != startup-set ]] && ! diagnostic_run firewall-initialize guard_init; then
        fail 'The VPN firewall could not be initialized.'
        return
    fi
    case "$command" in
        login)
            provider=$(jq -er '.provider | strings' <<< "$request") &&
                [[ $provider == pia ]] && save_login ||
                { fail 'PIA login failed. Check the VPN username and password and try again.'; return; }
            ;;
        forget) rm -f "$state/pia-login.cred" "$run/pia-token" || return 1 ;;
        locations|refresh)
            if [[ $command == refresh || ! -s $view/locations.json ]]; then
                refresh_catalog || { fail 'Could not refresh PIA locations.'; return; }
            fi
            cat "$view/locations.json"
            return
            ;;
        startup-set)
            selection=$(jq -er '.mode | strings' <<< "$request") || return 1
            case $selection in off|on|remember) ;; *) return 1 ;; esac
            # Record the current session when adopting the feature on an already running host.
            if [[ ! -e $state/startup-region && -f $run/region ]]; then
                save_startup_state startup-region "$(< "$run/region")" || return 1
            fi
            save_startup_state startup-mode "$selection" || return 1
            touch "$run/startup-done" || return 1
            ;;
        connect)
            selection=$(jq -er '.region | strings' <<< "$request") && valid_region "$selection" ||
                { fail 'The location ID is invalid.'; return; }
            touch "$run/startup-done" || return 1
            diagnostic_region=$selection
            diagnostic_run pending-region-write tee "$run/pending-region" <<< "$selection" >/dev/null || return 1
            publish_status || :
            local connected=0
            connect_host "$selection" || connected=$?
            rm -f "$run/pending-region"
            if (( connected != 0 )); then
                publish_status || :
                fail 'Could not connect to the requested PIA location.'
                return
            fi
            save_startup_state startup-region "$(< "$run/region")" || return 1
            ;;
        disconnect)
            touch "$run/startup-done" && save_startup_state startup-region off || return 1
            disconnect_host || { fail 'Could not disconnect. Use Turn off kill switch to restore access.'; return; }
            ;;
        kill-on)
            diagnostic_run kill-switch-on guard_set on || return 1
            rm -f "$run/preview" "$run/preference-off" || return 1
            ;;
        kill-preview)
            if [[ ! -e $run/preview ]] && { [[ -e $run/armed ]] || guard_armed; }; then
                fail 'The kill switch is already armed.'
                return
            fi
            printf '%s\n' "$(( EPOCHSECONDS + 90 ))" > "$run/preview" || return 1
            diagnostic_run kill-switch-preview guard_set on || { rm -f "$run/preview"; return 1; }
            ;;
        kill-off) emergency_open || return 1 ;;
    esac
    local snapshot
    snapshot=$(status) || return 1
    publish_view status.json "$snapshot" || :
    printf '%s\n' "$snapshot"
}

emergency_open() {
    touch "$run/startup-done" || return 1
    if nft list table inet walkervpn >/dev/null 2>&1; then
        diagnostic_run kill-switch-off guard_set off || return 1
    else
        rm -f "$run/armed" "$run/preview" || return 1
    fi
    diagnostic_run kill-switch-preference touch "$run/preference-off"
}

case "${1:-}" in
    routes-boot)
        acquire || exit 1
        if [[ ! -e $state/service-routes.json ]]; then
            direct_commands | unit_routes migrate || exit 1
        fi
        unit_routes boot "$(physical_link || :)" >/dev/null || exit 1
        exit 0 ;;
    app-stop) diagnostic_finish_launch || :; exit 0 ;;
    maintain) diagnostic_run maintenance maintain; exit $? ;;
    emergency-open)
        diagnostic_run manager-lock acquire && diagnostic_run emergency-open emergency_open &&
            diagnostic_run status-publish publish_status
        exit $?
        ;;
    '') ;;
    *) exit 2 ;;
esac

# One bounded JSON line. Stderr goes to the journal. Application stdout is
# framed separately and begins only after the root-free launch environment exists.
IFS= read -r -n 32769 -t 7 request || exit 1
if (( ${#request} > 32768 )); then exit 1; fi
action=$(jq -er '.action | strings' <<< "$request" 2>/dev/null) || exit 1
case $action in
    service-list|service-set|status|locations|diagnostics|app|app-result|login|forget|refresh|connect|disconnect|kill-on|kill-off|kill-preview|startup-set)
        diagnostic_action=$action ;;
    *) action=unknown; diagnostic_action=unknown ;;
esac
if [[ $action == app ]]; then
    launch_app
else
    supplied_id=$(jq -r '.id | strings | select(test("^[a-f0-9-]{36}$"))' <<< "$request" 2>/dev/null)
    if [[ $supplied_id =~ ^[a-f0-9-]{36}$ ]]; then diagnostic_id=$supplied_id; fi
    result=$(control_action "$action")
    code=$?
    if (( code == 0 )); then
        printf '%s\n' "$result"
    else
        diagnostic_failure action-failed "$code"
        case $action in
            login) message='PIA login failed.' ;;
            connect) message='Could not connect to the requested PIA location.' ;;
            disconnect) message='Could not disconnect. Use Turn off kill switch to restore access.' ;;
            refresh|locations) message='Could not load PIA locations.' ;;
            *) message='Tunwisp action failed.' ;;
        esac
        jq -nc --arg error "$message" --arg id "$diagnostic_id" '{$error,$id}'
    fi
fi
