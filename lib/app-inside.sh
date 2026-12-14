set -uo pipefail
source "${BASH_SOURCE[0]%/*}/diagnostics.sh"
uid=$1 gid=$2 user=$3 home=$4 namespace=$5 app_iface=$6 kind=$7 app_id=$8 work=$9
shift 9
forward_files=$1
env_count=$2
shift 2
session=("${@:1:env_count}")
shift "$env_count"
runtime=/run/user/$uid
bus_environment=("DBUS_SESSION_BUS_ADDRESS=unix:path=$runtime/bus")

if [[ ! /proc/self/ns/net -ef /run/netns/$namespace || /proc/self/ns/net -ef /proc/1/ns/net ||
    /proc/self/ns/mnt -ef /proc/1/ns/mnt ]]; then
    diagnostic_failure app-namespace-verification
    printf 'The app process did not enter the expected network and mount namespaces.\n' >&2
    exit 1
fi
if [[ ! -s /etc/resolv.conf ]] || ! ip link show dev "$app_iface" >/dev/null; then
    diagnostic_failure app-resolver-or-interface
    printf 'The app namespace has no resolver configuration or expected network interface.\n' >&2
    exit 1
fi

if ! nft -j list chain inet walker_app output | jq -e '
    any(.nftables[].chain?; .hook == "output" and .type == "filter" and .policy == "drop")
' >/dev/null; then
    diagnostic_failure app-default-drop-policy
    printf 'The app namespace is missing its default-drop firewall.\n' >&2
    exit 1
fi

# nss-resolve uses a host Unix socket. Hide it within this mount namespace.
if [[ -d /run/systemd/resolve ]]; then
    diagnostic_run app-hide-host-resolver mount -t tmpfs -o size=4k,mode=000 tmpfs /run/systemd/resolve || exit 1
fi

source "${BASH_SOURCE[0]%/*}/session-env.sh"
read_desktop_timezone /etc/localtime /etc/timezone
if [[ -n $desktop_tzdir ]]; then session+=("TZDIR=$desktop_tzdir"); fi
if [[ -n $desktop_tz ]]; then session+=("TZ=$desktop_tz"); fi

if [[ $kind == flatpak ]]; then
    bus_environment+=(DBUS_SYSTEM_BUS_ADDRESS=unix:path=/dev/null)
    timezone_options=(--unset-env=TZDIR)
    if [[ -n $desktop_tz ]]; then
        timezone_options+=("--env=TZ=$desktop_tz")
    elif [[ -f /etc/localtime ]]; then
        # Flatpak needs a zone name to generate /etc/localtime. For a copied
        # tzfile with no known name, share just that file through its monitor.
        (
            temporary=$(mktemp "$work/monitor/.localtime.XXXXXXXX") || exit 1
            trap 'rm -f -- "$temporary"' EXIT
            install -m444 /etc/localtime "$temporary" && mv -fT "$temporary" "$work/monitor/localtime"
        ) || { diagnostic_failure flatpak-timezone-monitor; exit 1; }
        timezone_options+=(--env=TZ=:/run/host/monitor/localtime)
    fi
    # Enter the directory first so the kernel pins the target and rejects
    # other file types. Mount only within this private mount namespace.
    (
        cd -P -- "$runtime/.flatpak-helper/monitor" || exit 1
        [[ $(stat -c %u .) == "$uid" ]] || exit 1
        LIBMOUNT_FORCE_MOUNT2=always mount --no-canonicalize --bind "$work/monitor" /proc/self/cwd
    ) || { diagnostic_failure flatpak-resolver-monitor-mount; exit 1; }
    mapfile -t dns < <(awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf)
    (("${#dns[@]}")) || { diagnostic_failure flatpak-resolver-empty; exit 1; }
    check='
        set -eu
        awk -F : -v iface="$1" '"'"'$1 ~ "^[[:space:]]*" iface "$" { found=1 } END { exit !found }'"'"' /proc/net/dev
        shift
        command=$1
        shift
        while [ "$1" != -- ]; do
            awk -v server="$1" '"'"'$1 == "nameserver" && $2 == server { found=1 } END { exit !found }'"'"' /etc/resolv.conf
            shift
        done
        shift
        exec "$command" "$@"
    '
    command=$1
    shift
    forwarded=()
    if [[ $forward_files == true ]]; then
        for argument; do
            case "$argument" in
                @@|@@u) exit 1 ;;
                file://*) forwarded+=(@@u "$argument" @@) ;;
                /*) forwarded+=(@@ "$argument" @@) ;;
                *) forwarded+=("$argument") ;;
            esac
        done
        set -- --file-forwarding --command=sh "$app_id" -c "$check" walker-vpn \
            "$app_iface" "$command" "${dns[@]}" -- "${forwarded[@]}"
    else
        set -- --command=sh "$app_id" -c "$check" walker-vpn \
            "$app_iface" "$command" "${dns[@]}" -- "$@"
    fi
    # Flatpak uses the host TZDIR to set up /etc/localtime, then the app
    # resolves named zones using the database visible inside the sandbox.
    set -- "${WALKER_VPN_FLATPAK:-flatpak}" run --share=network --nosocket=session-bus --nosocket=system-bus \
        --talk-name=org.kde.StatusNotifierWatcher --no-talk-name=org.freedesktop.Flatpak "${timezone_options[@]}" "$@"
else
    user_path=/run/current-system/sw/bin
    for setting in "${session[@]}"; do
        if [[ $setting == PATH=* ]]; then user_path=${setting#PATH=}; fi
    done
    if [[ -n $app_id && -n ${TUNWISP_NATIVE_CHILD_POLICY:-} ]]; then
        source "${BASH_SOURCE[0]%/*}/child-mounts.sh"
        child_path=
        diagnostic_run app-native-child-mounts mount_native_children "$app_id" || exit 1
        if [[ -n $child_path ]]; then
            user_path="$child_path:$user_path"
            session+=("TUNWISP_CHILD_PATH=$child_path")
        fi
    fi
    if [[ -x ${WALKER_VPN_LINK_OPENER:-} ]]; then
        # Some applications use the desktop opener's absolute path.
        # This bind is visible only in the app's private mount namespace.
        diagnostic_run app-link-opener-mount mount --bind "$WALKER_VPN_LINK_OPENER" "$WALKER_VPN_DESKTOP_OPENER" || exit 1
        user_path="${WALKER_VPN_LINK_OPENER%/*}:$user_path"
        session+=("BROWSER=$WALKER_VPN_LINK_OPENER")
    fi
    session+=("PATH=$user_path")
    if [[ -n $app_id && -n ${WALKER_VPN_NATIVE_SYSTEM_BUS_POLICY:-} ]]; then
        system_services=$(jq -r --arg app "$app_id" '.[$app][]?' "$WALKER_VPN_NATIVE_SYSTEM_BUS_POLICY") ||
            { diagnostic_failure app-system-bus-policy; exit 1; }
        if [[ -n $system_services ]]; then
            # The proxy socket only exists in this launch's private mount namespace.
            dbus_proxy=$(command -v xdg-dbus-proxy) || { diagnostic_failure app-system-bus-proxy; exit 1; }
            system_bus_dir=/run/walker-vpn-view/system-bus
            diagnostic_run app-system-bus-mount mount -t tmpfs \
                -o "size=16k,mode=0700,uid=$uid,gid=$gid,nosuid,nodev,noexec" \
                tmpfs "$system_bus_dir" || exit 1
            mapfile -t system_names <<< "$system_services"
            set -- /run/current-system/sw/bin/bash "${BASH_SOURCE[0]%/*}/app-system-bus.sh" \
                "$(command -v systemd-run)" "$(command -v setpriv)" "$dbus_proxy" "$system_bus_dir" \
                "${system_names[@]}" -- "$@"
        fi
    fi
fi

diagnostic_run app-home-directory cd "$home" || exit 1
printf 'READY\n'
exec setpriv --reuid="$uid" --regid="$gid" --init-groups --no-new-privs -- \
    env -i HOME="$home" USER="$user" LOGNAME="$user" XDG_RUNTIME_DIR="$runtime" \
    "${bus_environment[@]}" \
    PATH=/run/current-system/sw/bin "${session[@]}" "$@"
