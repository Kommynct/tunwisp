socket_response() {
    local response wait=$1
    [[ -S $socket ]] || { diagnostic_failure socket-unavailable; return 1; }
    response=$(socat -t "$wait" -T "$((wait + 2))" - "UNIX-CONNECT:$socket") ||
        { diagnostic_failure socket-transport "$?"; return 1; }
    jq -cs 'select(length == 1) | .[0]' <<< "$response" |
        { IFS= read -r response && printf '%s\n' "$response"; } ||
        { diagnostic_failure invalid-service-response; return 1; }
}

call() {
    local response
    response=$(socket_response "${1:-115}") ||
        { printf 'The Tunwisp service did not respond. Run tunwisp logs.\n' >&2; return 1; }
    if jq -e 'objects | .error' <<< "$response" >/dev/null; then
        jq -r '.error + (if .id then " (incident " + .id + ")" else "" end)' <<< "$response" >&2
        return 1
    fi
    printf '%s\n' "$response"
}

request() {
    local wait=115
    if [[ $1 == status ]]; then wait=2; fi
    jq -nc --arg action "$1" --arg region "${2:-}" '{$action,$region}' | call "$wait"
}

read_status() {
    if [[ -S $socket && -s $view/status.json ]]; then
        printf '%s\n' "$(< "$view/status.json")"
    else
        request status
    fi
}

read_locations() {
    if [[ -S $socket && -s $view/locations.json ]]; then
        printf '%s\n' "$(< "$view/locations.json")"
    else
        request locations
    fi
}

read_logs() {
    local backend client available=true
    client=$(diagnostic_read "$diagnostic_file") || return 1
    if ! backend=$(printf '{"action":"diagnostics"}\n' | socket_response 2 2>/dev/null) ||
        ! jq -e 'type == "array"' <<< "$backend" >/dev/null; then
        backend='[]'
        available=false
    fi
    jq -nc --argjson client "$client" --argjson backend "$backend" --argjson available "$available" '
        {backendAvailable:$available,events:($backend + $client | sort_by(.time))}
    '
}

app_catalog_json() {
    desktop_catalog | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") |
        {id:.[0],mode:.[1],region:.[2],name:.[3],icon:.[4]})'
}

client_api() {
    local version=${1:-} action=${2:-} response payload error detail
    local diagnostic_action=invalid-api diagnostic_id= diagnostic_app= diagnostic_region= diagnostic_route=
    local desktop_feedback=stderr
    if [[ $version != 1 ]]; then
        printf '%s\n' '{"ok":false,"error":{"code":"unsupported-version","message":"Supported Tunwisp API version is 1.","id":null}}'
        return 2
    fi
    shift 2 || :
    case $action in
        version|status|locations|logs|app-list) ;;
        login|forget|refresh|connect|disconnect|kill-on|kill-off|kill-preview|startup-set|app-set)
            diagnostic_action=$action
            diagnostic_id=$(< /proc/sys/kernel/random/uuid)
            ;;
        *) action=invalid ;;
    esac
    case "$action:$#" in
        version:0) response=1 ;;
        status:0) response=$(read_status 2>/dev/null) ;;
        locations:0) response=$(read_locations 2>/dev/null) ;;
        logs:0) response=$(read_logs) ;;
        app-list:0) response=$(app_catalog_json) ;;
        app-set:2|app-set:3)
            if desktop_id "$1" && [[ $2 == default || $2 == vpn || $2 == direct ]] &&
                [[ ${3:-host} =~ ^[a-zA-Z0-9_-]{1,64}$ ]] &&
                [[ $2 == vpn || ${3:-host} == host ]]; then
                diagnostic_app=$1 diagnostic_route=$2 diagnostic_region=${3:-host}
                if detail=$(install_desktop "$1" "$2" "${3:-host}" 2>&1); then
                    response=$(jq -nc --arg id "$1" --arg mode "$2" --arg region "${3:-host}" '{$id,$mode,$region}')
                else
                    diagnostic_failure app-route-update "$?"
                    case "$detail" in
                        *'Close the app first, then try again.'*) error='Close the app first, then try again.' ;;
                        *) error='Could not update the app route.' ;;
                    esac
                fi
            fi
            ;;
        startup-set:1)
            case $1 in
                off|on|remember) payload=$(jq -nc --arg action "$action" --arg mode "$1" '{$action,$mode}') ;;
            esac
            ;;
        connect:1)
            if [[ $1 =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
                diagnostic_region=$1
                payload=$(jq -nc --arg action "$action" --arg region "$1" '{$action,$region}')
            fi
            ;;
        login:0)
            # The desktop prompts supply a JSON line. Keep credentials off argv.
            if IFS= read -r -n 32769 payload && (( ${#payload} <= 32768 )); then
                payload=$(jq -cse 'select(length == 1) | .[0] |
                    select((.username | type == "string") and (.password | type == "string")) |
                    {action:"login",provider:"pia",username,password}' <<< "$payload" 2>/dev/null) || payload=
            else
                payload=
            fi
            ;;
        forget:0|refresh:0|disconnect:0|kill-on:0|kill-off:0|kill-preview:0)
            payload=$(jq -nc --arg action "$action" '{$action}')
            ;;
    esac
    if [[ -n ${payload:-} ]]; then
        if response=$(jq -c --arg id "$diagnostic_id" '. + {$id}' <<< "$payload" | socket_response 115); then
            if jq -e 'objects | .error' <<< "$response" >/dev/null; then
                jq -c '{ok:false,error:{code:"service-failed",message:.error,id:(.id // null)}}' <<< "$response"
                return 1
            fi
        else
            error='The Tunwisp service did not respond.'
        fi
    fi
    if [[ -n ${response:-} ]]; then
        jq -ce '{ok:true,data:.}' <<< "$response" && return 0
        error='Tunwisp returned an invalid response.'
    fi
    case $action in
        status|locations|logs|app-list) error=${error:-"Could not read $action."} ;;
    esac
    if [[ -z ${error:-} ]]; then
        diagnostic_failure invalid-api-arguments
        error='Invalid Tunwisp API command or arguments.'
    fi
    jq -nc --arg error "$error" --arg id "$diagnostic_id" '
        {ok:false,error:{code:"client-failed",message:$error,id:(if $id == "" then null else $id end)}}'
    return 1
}

frontend_request() {
    local result code=0
    result=$(client_api 1 "$@") || code=$?
    if (( code == 0 )); then
        jq -c '.data' <<< "$result"
    else
        jq -r '.error | .message + (if .id then " (incident " + .id + ")" else "" end)' <<< "$result" >&2
        return "$code"
    fi
}

watch_status() (
    local latest previous=unset events watcher
    [[ -d $view ]] || { printf 'null\n'; return 1; }
    coproc STATUS_EVENTS { exec inotifywait -q -m -e moved_to --format '%f' "$view"; }
    watcher=$STATUS_EVENTS_PID
    exec {events}<&"${STATUS_EVENTS[0]}"
    trap 'kill "$watcher" 2>/dev/null || :' EXIT
    trap 'exit 0' HUP INT TERM
    while :; do
        latest=null
        if [[ -S $socket && -s $view/status.json ]]; then latest=$(< "$view/status.json"); fi
        if [[ $latest != "$previous" ]]; then
            printf '%s\n' "$latest" || return 1
            previous=$latest
        fi
        IFS= read -r -t 8 -u "$events" || (( $? > 128 )) || return 1
    done
)
