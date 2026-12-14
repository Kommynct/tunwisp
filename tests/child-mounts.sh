#!/usr/bin/env bash
set -euo pipefail
if [[ ${1:-} != --isolated ]]; then
    target=$(realpath -e "$(type -P rg)")
    shim=$(realpath -e "$(type -P bash)")
    unshare -Ur -m bash "$0" --isolated "$target" "$shim"
    if "$target" -c "exit 0" /dev/null; then exit 1; fi
    echo 'Only the private mount namespace sees the configured executable shim.'
    exit
fi

source "${BASH_SOURCE[0]%/*}/../lib/child-mounts.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export TUNWISP_NATIVE_CHILD_POLICY=$scratch/policy
target=$2 shim=$3
ln -s "$target" "$scratch/absolute"
jq -nc --arg target "$target" --arg shim "$shim" --arg path "$scratch" \
    '{parent:{$path,targets:[{$target,$shim}]}}' > "$TUNWISP_NATIVE_CHILD_POLICY"

mount_native_children unrelated
[[ -z $child_path ]]
if "$scratch/absolute" -c "exit 0" /dev/null; then exit 1; fi

if TUNWISP_CHILD_PROTECTED_PATH=${target%/*} mount_native_children parent; then exit 1; fi
mount_native_children parent
[[ $child_path == "$scratch" ]]
"$target" -c "exit 0" /dev/null
"$scratch/absolute" -c "exit 0" /dev/null
umount "$target"

# A malformed mapping cannot fall through to execution.
jq -nc --arg target "$target" --arg path "$scratch" \
    '{parent:{$path,targets:[{$target,shim:"/does/not/exist"}]}}' > "$TUNWISP_NATIVE_CHILD_POLICY"
if mount_native_children parent; then exit 1; fi
if "$scratch/absolute" -c "exit 0" /dev/null; then exit 1; fi
