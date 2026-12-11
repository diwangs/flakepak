#!/usr/bin/env bash
set -euo pipefail
action=$1
target=$2
path=$3

if [[ -L $path ]]; then
    current=$(readlink "$path")
    case "$current" in
        "$target") exit 0 ;;
        /nix/store/*-flakepak-installation) ;;
        *)
            echo "Flakepak: move the existing symlink at $path before enabling the canonical link." >&2
            exit 1
            ;;
    esac
elif [[ -e $path ]]; then
    echo "Flakepak: move the existing installation at $path before enabling the canonical link." >&2
    exit 1
fi
[[ $action == check ]] && exit 0
mkdir -p "$(dirname "$path")"
if [[ -L $path ]]; then
    ln -sfnT "$target" "$path"
else
    ln -sT "$target" "$path"
fi
