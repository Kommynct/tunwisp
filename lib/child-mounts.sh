# Resolve symlinks before mounting so aliases to the same store file are covered.
mount_native_children() {
    local policy targets target shim entry store_executable directory
    local -a tool_directories=()
    local -A mounted=() protected=()
    policy=$(jq -ce --arg parent "$1" '.[$parent] // {}' "$TUNWISP_NATIVE_CHILD_POLICY") || return 1
    child_path=$(jq -r '.path // ""' <<< "$policy") || return 1
    [[ -n $child_path ]] || return 0
    targets=$(jq -c '.targets[]' <<< "$policy") || return 1
    [[ -n $targets ]] || return 0
    # Keep the privileged launcher and its namespace tools outside the overlay.
    IFS=: read -ra tool_directories <<< "${TUNWISP_CHILD_PROTECTED_PATH:-}"
    for directory in "${tool_directories[@]}"; do
        [[ -d $directory ]] || continue
        directory=$(realpath -e -- "$directory") || return 1
        protected[$directory]=1
    done
    mount --make-rprivate / || return 1
    store_executable='^/nix/store/[a-z0-9]{32}-[^/]+/bin/[^/]+$'
    while IFS= read -r entry; do
        target=$(jq -er .target <<< "$entry") && target=$(realpath -e -- "$target") || return 1
        shim=$(jq -er .shim <<< "$entry") && shim=$(realpath -e -- "$shim") || return 1
        [[ $target =~ $store_executable && $shim =~ $store_executable &&
            -f $target && -x $target && -f $shim && -x $shim &&
            ! $target -ef $shim && ! -v mounted[$target] &&
            ! -v protected[${target%/*}] ]] || return 1
        mount --bind "$shim" "$target" || return 1
        mounted[$target]=1
    done <<< "$targets"
}
