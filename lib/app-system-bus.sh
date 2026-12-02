# Preserve the desktop user's authorization context for the filtered bus peer.
set -uo pipefail
umask 077
scope=$1 setpriv=$2 proxy=$3 directory=$4
shift 4
rules=(--filter)
while [[ $1 != -- ]]; do
    rules+=("--talk=$1")
    shift
done
shift

socket=$directory/bus
child= proxy_pid=
cleanup() {
    if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    if [[ -n $proxy_pid ]]; then
        kill -TERM "$proxy_pid" 2>/dev/null || :
        wait "$proxy_pid" 2>/dev/null || :
    fi
    rm -f -- "$socket" "$directory/ready"
}
trap cleanup EXIT
trap 'exit 143' TERM HUP INT

mkfifo "$directory/ready" || exit 1
exec {ready}<>"$directory/ready" || exit 1
# Start the scoped proxy from this namespace. Give only the scope launcher
# access to the real session bus so the app still gets its filtered one.
DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus" \
    "$scope" --user --scope --quiet --collect --expand-environment=no -- \
    "$setpriv" --pdeathsig KILL -- "$proxy" "--fd=$ready" \
    unix:path=/run/dbus/system_bus_socket "$socket" "${rules[@]}" </dev/null &
proxy_pid=$!

if ! IFS= read -r -N 1 -t 3 -u "$ready" || [[ ! -S $socket ]]; then
    printf 'The filtered system D-Bus proxy did not start.\n' >&2
    exit 1
fi
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=$socket"

exec {input}<&0
(
    exec {ready}>&- {input}<&-
    exec "$@"
) <&"$input" &
child=$!
exec {input}<&-
result=0
wait "$child" || result=$?
child=
exit "$result"
