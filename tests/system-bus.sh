#!/usr/bin/env bash
set -euo pipefail
lib=$(cd -- "${BASH_SOURCE[0]%/*}/../lib" && pwd)
export real_proxy=${WALKER_VPN_TEST_PROXY:-$(command -v xdg-dbus-proxy || :)}
if [[ ! -x $real_proxy ]]; then
    echo 'Set WALKER_VPN_TEST_PROXY or add xdg-dbus-proxy to PATH.'
    exit 1
fi

scratch=$(mktemp -d)
children=()
cleanup() {
    if (( ${#children[@]} )); then kill "${children[@]}" 2>/dev/null || :; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
export XDG_RUNTIME_DIR=$scratch
export test_upstream="unix:path=$scratch/upstream"
children+=("$(dbus-daemon --session --address="$test_upstream" --fork --print-pid)")
for name in org.example.Allowed org.example.Denied; do
    DBUS_SESSION_BUS_ADDRESS=$test_upstream dbus-test-tool echo --session --name="$name" &
    children+=("$!")
    owner=
    for (( attempt=0; attempt<30; attempt++ )); do
        if owner=$(busctl --address="$test_upstream" call org.freedesktop.DBus \
            /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner s "$name" 2>/dev/null); then break; fi
        sleep .1
    done
    [[ $owner == s\ * ]]
done

cat > "$scratch/scope" <<'SCRIPT'
#!/usr/bin/env bash
set -eu
[[ $DBUS_SESSION_BUS_ADDRESS == "unix:path=$XDG_RUNTIME_DIR/bus" ]]
[[ $1 == --user && $2 == --scope && $3 == --quiet && $4 == --collect && $5 == --expand-environment=no && $6 == -- ]]
shift 6
exec "$@"
SCRIPT
cat > "$scratch/proxy" <<'SCRIPT'
#!/usr/bin/env bash
set -eu
[[ $2 == unix:path=/run/dbus/system_bus_socket ]]
exec "$real_proxy" "$1" "$test_upstream" "${@:3}"
SCRIPT
chmod +x "$scratch/scope" "$scratch/proxy"
mkdir "$scratch/private"
export DBUS_SESSION_BUS_ADDRESS=unix:path=/existing/filtered/session-bus
status=0
bash "$lib/app-system-bus.sh" "$scratch/scope" "$(command -v setpriv)" "$scratch/proxy" "$scratch/private" \
    org.example.Allowed -- bash -ec '
        [[ $DBUS_SESSION_BUS_ADDRESS == unix:path=/existing/filtered/session-bus ]]
        [[ $DBUS_SYSTEM_BUS_ADDRESS == "unix:path=$XDG_RUNTIME_DIR/private/bus" ]]
        read -r input
        [[ $input == "app input" ]]
        busctl --system call org.example.Allowed / org.example.Test Echo
        if denied=$(busctl --system call org.example.Denied / org.example.Test Echo 2>&1); then exit 1; fi
        [[ $denied == *org.freedesktop.DBus.Error.ServiceUnknown* ]]
        exit 4
    ' <<< 'app input' || status=$?
[[ $status == 4 && ! -e $scratch/private/bus && ! -e $scratch/private/ready ]]
echo 'The system bus proxy allowed the configured service, denied another, and cleaned up after the app exited.'

status=0
bash "$lib/app-system-bus.sh" "$scratch/scope" "$(command -v setpriv)" "$(command -v false)" "$scratch/private" \
    org.example.Allowed -- touch "$scratch/unfiltered-launch" || status=$?
[[ $status == 1 && ! -e $scratch/unfiltered-launch && ! -e $scratch/private/ready ]]
echo 'A proxy startup failure prevented an unfiltered app launch.'
