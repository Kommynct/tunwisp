# Shared desktop client setup. Interactive frontends can supply choose().
tunwisp_lib=${BASH_SOURCE[0]%/*}
socket=/run/walker-vpn.sock
view=/run/walker-vpn-view
source "$tunwisp_lib/desktop.sh"
source "$tunwisp_lib/session-env.sh"
source "$tunwisp_lib/client-api.sh"

diagnostic_file=${XDG_STATE_HOME:-$HOME/.local/state}/walker-vpn/diagnostics.jsonl
diagnostic_source=client
diagnostic_action=
diagnostic_id=

notify() {
    if [[ ${desktop_feedback:-} != stderr ]] && notify-send -a Tunwisp Tunwisp "$*"; then return 0; fi
    printf '%s\n' "$*" >&2
}
