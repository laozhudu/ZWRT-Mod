#!/usr/bin/env bash
# NNP test images for the Mod board recipes. No migration or generic image.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
src=$1
selection=${2-all}
[[ -f $src/package/kernel/nnp/Makefile && -f $src/package/firmware/zte/LICENSE.nnp-firmware ]]
grep -qx 'config ZWRT_MOD_G100P_NNP_TEST' "$src/target/linux/zte/image/Config.in"
grep -qx 'config ZTE_F7005MV3_LITE' "$src/target/linux/zte/image/Config.in"
declare -A hits=()
read -ra words <<<"$(tr ',\n' '  ' <<<"$selection")"
[[ ${#words[@]} -gt 0 ]] || exit 2
while read -r id profile repo script build collect; do
    [[ -n $id && $id != \#* ]] || continue
    [[ $id =~ ^(g7615av5|g100p|f7005mv3)-(full|lite)$ && -n $repo && -n $script && -n $build && -n $collect ]]
    show=0
    for word in "${words[@]}"; do
        [[ $word =~ ^[a-z0-9_-]+$ ]] || exit 2
        case "$word" in
            all|own|"$id"|"$profile"|"${id%-*}") hits[$word]=1; show=1 ;;
        esac
    done
    if ((show)); then
        printf '%s\town\t%s\t%s\tflash\n' "$id" "$profile" "$repo"
    fi
done <"$here/packages.tsv"
for word in "${words[@]}"; do
    if [[ ! ${hits[$word]:-} ]]; then
        echo "Unknown NNP test package: $word" >&2
        exit 2
    fi
done
