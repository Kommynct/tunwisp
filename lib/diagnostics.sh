# Callers supply stage names and fixed details, never command output or inputs.
diagnostic_system() {
    local target
    target=$(readlink /run/current-system 2>/dev/null) || return 0
    if [[ $target =~ ^/nix/store/([a-z0-9]{12})[a-z0-9]{20}-nixos-system- ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    fi
}

diagnostic_failure() (
    local stage=$1 code=${2:-1} detail=${3:-} file=${diagnostic_file:-} size lock host=null system
    [[ -n $file && -n ${diagnostic_id:-} ]] || return 0
    system=$(diagnostic_system)
    if [[ -n ${view:-} && -s $view/status.json ]]; then host=$(< "$view/status.json"); fi
    umask 077
    mkdir -p -- "${file%/*}" || return 0
    exec {lock}>"$file.lock" || return 0
    flock -w 2 "$lock" || return 0
    size=$(stat -c %s -- "$file" 2>/dev/null) || size=0
    if (( size >= 131072 )); then mv -fT -- "$file" "$file.previous" || return 0; fi
    jq -nc --argjson time "$EPOCHREALTIME" --arg id "$diagnostic_id" \
        --arg source "$diagnostic_source" --arg action "$diagnostic_action" --arg stage "$stage" \
        --argjson exit_code "$code" --arg detail "$detail" --arg region "${diagnostic_region:-}" \
        --arg app "${diagnostic_app:-}" --arg route "${diagnostic_route:-}" \
        --arg kind "${diagnostic_kind:-}" --arg unit "${INVOCATION_ID:-}" --arg host "$host" \
        --arg system "$system" --arg start_system "${diagnostic_start_system:-}" \
        --arg started "${diagnostic_started:-}" --arg backend "${diagnostic_backend:-}" \
        --arg namespace "${diagnostic_namespace:-}" --arg origin "${diagnostic_origin:-}" '
        {$time,$id,$source,$action,$stage,$exit_code} +
        ({region:($region | select(test("^[A-Za-z0-9_-]{1,64}$")) // ""),
          app:($app | select(test("^[A-Za-z0-9_.-]{1,208}$")) // ""),
          route:($route | select(. == "vpn" or . == "direct" or . == "default") // ""),
          kind:($kind | select(. == "native" or . == "flatpak") // ""),
          $detail,invocation:$unit,$system,$backend,$origin,
          namespace:($namespace | select(test("^wv[a-f0-9]{10}$")) // ""),
          start_system:($start_system | select(. != $system) // "")} | with_entries(select(.value != ""))) +
        (if $started == "" then {} else {started:($started | tonumber)} end) +
        (try ($host | fromjson | objects |
          select((.connection | IN("connected","disconnected","connecting","reconnecting")) and
                 (.kill | IN("on","off","degraded"))) |
          {host:([.connection,.kill,(.region | strings | select(test("^[A-Za-z0-9_-]{1,64}$")))])})
         catch {} // {})
    ' >> "$file"
    return 0
) 2>/dev/null

diagnostic_track_launch() {
    [[ ${WALKER_VPN_SUPERVISOR_DIAGNOSTICS:-} == 1 && ${INVOCATION_ID:-} =~ ^[a-f0-9]{32}$ ]] || return 0
    local record=$run/request-$INVOCATION_ID
    printf '%s\n' "$diagnostic_id" "$diagnostic_app" "$diagnostic_kind" "$diagnostic_route" \
        "$diagnostic_region" "$diagnostic_started" "$diagnostic_start_system" "$diagnostic_namespace" \
        > "$record.next" && mv -fT -- "$record.next" "$record"
}

diagnostic_untrack_launch() {
    [[ ${WALKER_VPN_SUPERVISOR_DIAGNOSTICS:-} == 1 && ${INVOCATION_ID:-} =~ ^[a-f0-9]{32}$ ]] || return 0
    rm -f -- "$run/request-$INVOCATION_ID"
}

diagnostic_finish_launch() {
    [[ ${INVOCATION_ID:-} =~ ^[a-f0-9]{32}$ ]] || return 0
    rm -f -- "$run/request-$INVOCATION_ID.next" || return 1
    [[ -f $run/request-$INVOCATION_ID ]] || return 0
    local -a fields
    mapfile -t fields < "$run/request-$INVOCATION_ID" || return 1
    rm -f -- "$run/request-$INVOCATION_ID" || return 1
    (( ${#fields[@]} == 8 )) || return 0
    local diagnostic_id=${fields[0]} diagnostic_app=${fields[1]} diagnostic_kind=${fields[2]}
    local diagnostic_route=${fields[3]} diagnostic_region=${fields[4]} diagnostic_started=${fields[5]}
    local diagnostic_start_system=${fields[6]} diagnostic_action=app result=${SERVICE_RESULT:-}
    local diagnostic_namespace=${fields[7]}
    local exit_status=${EXIT_STATUS:-}
    case $result in
        signal|timeout|watchdog|oom-kill|core-dump|resources|protocol) ;;
        exit-code) [[ $exit_status == 129 || $exit_status == 130 || $exit_status == 143 ]] || return 0 ;;
        *) return 0 ;;
    esac
    [[ $exit_status =~ ^([0-9]{1,3}|[A-Z0-9]{1,12})$ ]] || exit_status=unknown
    diagnostic_failure supervisor-stopped 1 "$result/$exit_status"
}

diagnostic_run() {
    local stage=$1 code
    shift
    "$@" && return 0
    code=$?
    diagnostic_failure "$stage" "$code"
    return "$code"
}

diagnostic_read() (
    local file=$1 lock log
    [[ -f $file || -f $file.previous ]] || { printf '[]\n'; return; }
    exec {lock}<"$file.lock" && flock -s -w 2 "$lock" || return 1
    for log in "$file.previous" "$file"; do
        if [[ -f $log ]]; then tail -n 100 -- "$log"; fi
    done | tail -n 100 | jq -Rsc 'split("\n") | map(fromjson? | objects)'
)
