#!/usr/bin/env bash
# Compose an installation from per-ref deployments. Each ref directory holds
#   .deployment -> /nix/store/...-<id>-<branch>.deployment
#   active      -> .deployment/<commit>[-<subpaths>]
# Flatpak requires the ref and deployment directories to be real directories,
# so the store link sits between them. The repo keeps only commits and refs.
set -euo pipefail

export HOME="$TMPDIR/home"
export XDG_DATA_HOME="$HOME/data"
export XDG_CONFIG_HOME="$HOME/config"
export XDG_CACHE_HOME="$HOME/cache"
export XDG_RUNTIME_DIR="$HOME/runtime"
export FLATPAK_USER_DIR="$out"
export FLATPAK_SYSTEM_DIR="$TMPDIR/system"
mkdir -p "$HOME" "$out" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

repo="$out/repo"
ostree --repo="$repo" init --mode=bare-user-only
ostree --repo="$repo" config set core.min-free-space-size 500MB
ostree --repo="$repo" config set core.min-free-space-percent 0
# Keep an origin for info and exports, with no source behind it.
ostree --repo="$repo" remote add --no-gpg-verify flakepak file:///run/flakepak/immutable
ostree --repo="$repo" config set 'remote "flakepak".gpg-verify-summary' false
ostree --repo="$repo" config set 'remote "flakepak".xa.noenumerate' true
ostree --repo="$repo" config set 'remote "flakepak".xa.disable' true

jq -r 'to_entries[] | [.key, .value] | @tsv' "$deploymentsPath" > "$TMPDIR/deployments"
while IFS=$'\t' read -r ref deployment; do
    jq -e --arg ref "$ref" '.ref == $ref' "$deployment/deployment.json" >/dev/null
    commit=$(jq -er .commit "$deployment/deployment.json")
    mkdir -p "$out/$ref"
    ln -s "$deployment" "$out/$ref/.deployment"
    ln -s ".deployment/$(readlink "$deployment/active")" "$out/$ref/active"
    cp -r --no-preserve=mode "$deployment/repo/." "$repo/"
    ostree --repo="$repo" refs --create="flakepak:$ref" "$commit"
    ostree --repo="$repo" refs --create="deploy/$ref" "$commit"
    [[ $(flatpak info --user --show-commit "$ref") == "$commit" ]]
done < "$TMPDIR/deployments"

jq -cr '.[] | [.primary, .runtime] | @tsv' "$applicationsPath" > "$TMPDIR/apps"
while IFS=$'\t' read -r app runtime; do
    [[ $(flatpak info --user --show-runtime "$app") == "${runtime#runtime/}" ]]
    flatpak info --user "$runtime" >/dev/null
done < "$TMPDIR/apps"

# Export each app as its install would, then update the shared caches.
while IFS=$'\t' read -r ref _; do
    IFS=/ read -r kind id arch branch <<< "$ref"
    if [[ $kind == app ]]; then
        flatpak make-current --user --arch="$arch" "$id" "$branch"
    fi
done < "$TMPDIR/deployments"
python3 -c '
import sys, gi
gi.require_version("Flatpak", "1.0")
from gi.repository import Flatpak, Gio
Flatpak.Installation.new_for_path(Gio.File.new_for_path(sys.argv[1]), True, None).run_triggers(None)
' "$out"

python3 "$stageExtensionsTool" "$out" "$extensionsPath"

mkdir -p "$out/overrides" "$out/exports/bin" "$out/exports/share"
jq -r 'keys[]' "$overridesPath" > "$TMPDIR/overrides"
while IFS= read -r name; do
    jq -r --arg name "$name" '.[$name]' "$overridesPath" > "$out/overrides/$name"
    if [[ $name == global ]]; then
        flatpak override --user --show >/dev/null
    else
        flatpak override --user --show "$name" >/dev/null
    fi
done < "$TMPDIR/overrides"

icons="$out/exports/share/icons/hicolor"
if [[ -d $icons && ! -e $icons/index.theme ]]; then
    install -m644 "$hicolorTheme" "$icons/index.theme"
fi

rm -rf "$out/.changed" "$out/.removed" "$out/.lock" "$repo/tmp" "$repo/.lock"
mkdir -p "$repo/tmp" "$repo/state"
flatpak list --user --columns=ref
while IFS=$'\t' read -r app runtime; do
    flatpak info --user "$app" >/dev/null
    flatpak info --user "$runtime" >/dev/null
done < "$TMPDIR/apps"
find "$out/exports" -type l -print0 | while IFS= read -r -d '' link; do
    [[ -e $link ]] || { echo "Broken export: $link" >&2; exit 1; }
done
