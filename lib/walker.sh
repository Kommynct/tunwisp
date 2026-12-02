choose() {
    local prompt=$1
    shift
    printf '%s\n' "$@" | walker --dmenu --index --placeholder "$prompt"
}

perform() {
    local message
    if ! message=$(frontend_request "$@" 2>&1); then notify "$message"; return 1; fi
}

first_setup() {
    local provider username password error
    provider=$(choose 'VPN provider' 'Private Internet Access (PIA)') || return 1
    [[ $provider == 0 ]] || return 1
    username=$(walker --dmenu --inputonly --placeholder 'PIA VPN username (p…) ' </dev/null) || return 1
    [[ $username =~ ^p[0-9]{1,20}$ ]] || { notify 'Enter the PIA VPN username beginning with p.'; return 1; }
    password=$(walker --password --inputonly --placeholder 'PIA VPN password' </dev/null) || return 1
    [[ -n $password ]] || return 1
    if ! error=$(
        printf '%s\n%s\n' "$username" "$password" |
            jq -ncR 'input as $username | input as $password |
                {$username,$password}' |
            frontend_request login 2>&1
    ); then
        notify "$error"
        return 1
    fi
    notify 'PIA login verified and saved.'
}

format_waybar() {
    local status=$1
    if [[ -z $status || $status == null ]]; then
        jq -nc '{text:"󰖂",tooltip:"VPN setup unavailable",class:"unavailable"}'
        return
    fi
    jq -c '
        ({connected:"Connected", connecting:"Connecting", reconnecting:"Reconnecting"}[.connection]
            // "Disconnected") as $label |
        {text:"󰖂",
         tooltip: ("VPN · " + $label +
             (if .kill == "degraded" then " · Kill switch needs attention" else "" end) +
             (if .region == "" then "" else " · " + .region end) + "\nKill switch: " + .kill),
         class: [.connection, ("kill-" + .kill)]}
    ' <<< "$status"
}

waybar() {
    local status
    status=$(read_status 2>/dev/null) || status=
    format_waybar "$status"
}

watch_waybar() {
    watch_status | while IFS= read -r status; do
        format_waybar "$status" || return 1
    done
}

choose_vpn_region() {
    local prompt=$1 current=${2:-} catalog pick id id_name i
    local -a labels=('Optimal · fastest reachable location') ids=(optimal)
    if [[ -n $current ]]; then
        labels=('Follow the system VPN location' "${labels[@]}")
        ids=(host "${ids[@]}")
    fi
    if ! catalog=$(frontend_request locations 2>&1); then
        notify "$catalog"
        return 1
    fi
    while IFS=$'\t' read -r id id_name; do
        ids+=("$id")
        labels+=("$id_name")
    done < <(jq -r '.[] | [.id, (.name + " · " + .country)] | @tsv' <<< "$catalog")
    for i in "${!ids[@]}"; do
        if [[ ${ids[i]} == "$current" ]]; then labels[i]+=' · Current'; fi
    done
    pick=$(choose "$prompt" "${labels[@]}") || return 1
    [[ $pick =~ ^(0|[1-9][0-9]{0,4})$ ]] && (( pick < ${#ids[@]} )) || return 1
    printf '%s\n' "${ids[pick]}"
}

select_region() {
    local region
    region=$(choose_vpn_region 'Connect to PIA') || return 1
    perform connect "$region"
}

menu() {
    local status pick last login kill region
    local -a labels commands
    if ! status=$(frontend_request status 2>&1); then notify "$status"; return 1; fi
    IFS=$'\t' read -r last login kill region < <(
        jq -r '[.connection,.login,.kill,.region] | @tsv' <<< "$status"
    )
    if [[ $last != disconnected ]]; then
        labels+=('Disconnect and restore regular internet' 'Change VPN location…')
        commands+=(disconnect connect)
    elif [[ $login == true ]]; then
        labels+=('Connect to VPN…')
        commands+=(connect)
    else
        labels+=('Set up VPN…')
        commands+=(setup)
    fi
    if [[ $last == disconnected && $kill != off ]]; then
        labels+=('Disconnect and restore regular internet')
        commands+=(disconnect)
    fi
    labels+=('App routing…')
    commands+=(apps)
    if [[ $kill == off ]]; then
        labels+=('Turn on kill switch')
        commands+=(kill-on)
    else
        labels+=('Turn off kill switch')
        commands+=(kill-off)
    fi
    labels+=('VPN settings…')
    commands+=(settings)
    pick=$(choose "${last^}${region:+ · $region} · Kill switch $kill" "${labels[@]}") || return 0
    [[ $pick =~ ^[0-9]{1,2}$ ]] && (( 10#$pick < ${#commands[@]} )) || return 1
    local action=${commands[10#$pick]}
    if [[ $action == settings ]]; then
        labels=('Refresh locations')
        commands=(refresh)
        if [[ $login == true ]]; then
            labels+=('Change VPN login…' 'Forget VPN login…')
            commands+=(login forget)
        fi
        pick=$(choose 'VPN settings' "${labels[@]}") || return 0
        [[ $pick =~ ^[0-2]$ && -n ${commands[pick]:-} ]] || return 1
        action=${commands[pick]}
    fi
    case "$action" in
        setup) first_setup && select_region ;;
        login) first_setup ;;
        connect) select_region ;;
        apps) app_menu ;;
        kill-on)
            local confirm
            confirm=$(choose 'The kill switch can pause internet access' 'Cancel' 'Enable') || return 0
            [[ $confirm == 1 ]] && perform "$action"
            ;;
        forget)
            local confirm
            confirm=$(choose 'Remove the saved VPN login?' 'Cancel' 'Forget login') || return 0
            [[ $confirm == 1 ]] && perform forget
            ;;
        *) perform "$action" ;;
    esac
}

choose_app_route() {
    local id=$1 name=$2 current=default pick i
    local -a modes=(default vpn direct)
    local -a labels=('Follow system VPN' 'VPN only' 'Exclude from VPN · use regular internet')
    if [[ -f $desktop_root/$id/mode ]]; then current=$(< "$desktop_root/$id/mode"); fi
    for i in "${!modes[@]}"; do
        if [[ ${modes[i]} == "$current" ]]; then labels[i]+=' · Current'; fi
    done
    pick=$(choose "$name · Network route" "${labels[@]}") || return 2
    [[ $pick =~ ^[012]$ ]] || return 2
    printf '%s\n' "${modes[pick]}"
}

configure_app_route() {
    local selected=$1 owner=$2 name=$3 command_only=${4:-false} mode region=host
    mode=$(choose_app_route "$owner" "$name") || return 2
    if [[ $mode == vpn ]]; then
        if [[ -f $desktop_root/$owner/region ]]; then region=$(< "$desktop_root/$owner/region"); fi
        region=$(choose_vpn_region "$name · VPN location" "${region:-host}") || return 2
    fi
    if [[ $command_only == true && $mode != default ]]; then
        local file=$desktop_root/commands/$selected
        mkdir -p "$desktop_root/commands" || return 1
        if [[ ! -e $file ]]; then
            printf '[Desktop Entry]\nName=%s\nType=Application\nExec=%s\n' "$name" "$name" > "$file" || return 1
        fi
    fi
    local diagnostic_action=app-set diagnostic_app=$selected diagnostic_route=$mode diagnostic_region=$region
    local diagnostic_id
    diagnostic_id=$(< /proc/sys/kernel/random/uuid)
    local result=0
    install_desktop "$selected" "$mode" "$region" || result=$?
    if (( result != 0 && result != 2 )); then diagnostic_failure app-route-update "$result"; fi
    return "$result"
}

command_menu() {
    local path command id picked
    local -a commands=()
    for path in /run/current-system/sw/bin/*; do
        command=${path##*/}
        [[ -f $path && -x $path ]] && can_route_command "$command" || continue
        commands+=("$command")
    done
    (("${#commands[@]}")) || return 2
    picked=$(choose 'Installed system commands' "${commands[@]}") || return 2
    [[ $picked =~ ^(0|[1-9][0-9]{0,5})$ ]] && (( picked < ${#commands[@]} )) || return 2
    command=${commands[picked]}
    id=walker-vpn-command.$command.desktop
    configure_app_route "$id" "$id" "$command" true
}

app_menu() {
    local id name pick owner mode label
    local -a ids=() names=() managed_ids=() managed_names=()
    while IFS=$'\t' read -r id mode _ name _; do
        case $mode in
            vpn) label=' · VPN-only' ;;
            direct) label=' · Excluded' ;;
            *) label= ;;
        esac
        if [[ -n $label ]]; then
            managed_ids+=("$id")
            managed_names+=("$name$label")
        else
            ids+=("$id")
            names+=("$name")
        fi
    done < <(desktop_catalog)
    ids=("${managed_ids[@]}" "${ids[@]}")
    names=("${managed_names[@]}" "${names[@]}")
    pick=$(choose 'Choose an app to route' "${names[@]}" 'Installed system commands…') || return 0
    [[ $pick =~ ^(0|[1-9][0-9]{0,4})$ ]] && (( pick <= ${#ids[@]} )) || return 1
    local result=0
    if (( pick == ${#ids[@]} )); then
        command_menu || result=$?
    else
        local source
        source=$(desktop_file "${ids[pick]}") || return 1
        owner=$(shortcut_owner "${ids[pick]}" "$source") || return 1
        configure_app_route "${ids[pick]}" "$owner" "${names[pick]%% · *}" || result=$?
    fi
    case $result in
        0|2) return 0 ;;
        *) notify 'Could not update app routing. Run walker-vpn logs.'; return 1 ;;
    esac
}
