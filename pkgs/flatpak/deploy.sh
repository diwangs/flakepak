#!/usr/bin/env bash
# Deploy one locked ref with Flatpak into $out:
#   $out/<deployment>/      Flatpak's checkout: deploy, metadata, files, export
#   $out/active             -> <deployment>
#   $out/deployment.json    the ref, commit and subpaths
#   $out/repo/              the commit, its detached metadata and partial marker
set -euo pipefail

export HOME="$TMPDIR/home"
export XDG_DATA_HOME="$HOME/data"
export XDG_CONFIG_HOME="$HOME/config"
export XDG_CACHE_HOME="$HOME/cache"
export XDG_RUNTIME_DIR="$HOME/runtime"
installation=$TMPDIR/installation
export FLATPAK_USER_DIR="$installation"
export FLATPAK_SYSTEM_DIR="$TMPDIR/system"
mkdir -p "$HOME" "$installation" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
read -r -a selected <<< "$subpaths"

commit=$(jq -er --arg ref "$ref" 'select(.ref == $ref) | .commit' "$revision/revision.json")
if [[ -n $expectedCommit && $commit != "$expectedCommit" ]]; then
    echo "$ref: expected commit $expectedCommit, got $commit" >&2
    exit 1
fi
if [[ -n $expectedContentChecksum ]]; then
    jq -e --arg checksum "$expectedContentChecksum" '.contentChecksum == $checksum' "$revision/revision.json" >/dev/null
fi
[[ $(ostree --repo="$revision/repo" rev-parse "$ref") == "$commit" ]]

repo="$TMPDIR/source"
ostree --repo="$repo" init --mode=archive
ostree --repo="$repo" config set core.min-free-space-percent 0
ostree --repo="$repo" pull-local --untrusted --depth=0 "$revision/repo" "$commit"
ostree --repo="$repo" refs --create="$ref" "$commit"
ostree --repo="$repo" summary -u
flatpak remote-add --user --no-gpg-verify --no-enumerate flakepak "file://$repo"
ostree --repo="$installation/repo" config set core.min-free-space-size 500MB
ostree --repo="$installation/repo" config set core.min-free-space-percent 0

# Link the deployments that apply_extra may run in, as an installation does.
link() {
    local base=$1 deployment=$2
    mkdir -p "$base"
    ln -s "$deployment" "$base/.deployment"
    ln -s ".deployment/$(readlink "$deployment/active")" "$base/active"
}
while IFS=$'\t' read -r runtime deployment; do
    link "$installation/$runtime" "$deployment"
done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' "$runtimesPath")

# Stage the verified extra data in Flatpak's local cache. A commit that
# declares extra data needs its locked sources.
if [[ -n ${extraDataTool:-} ]]; then
    python3 "$extraDataTool" stage "$revisionsPath" "$repo" "$installation" >/dev/null
elif ostree --repo="$repo" show --print-metadata-key=xa.extra-data-sources "$commit" >/dev/null 2>&1; then
    echo "$ref@$commit: extra data disagrees with the commit. Run update-flatpaks" >&2
    exit 1
fi

# An explicit install deploys every subpath unless it names some.
flatpak install --user --noninteractive --assumeyes --no-deps \
    --no-related --no-auto-pin --no-static-deltas \
    "${selected[@]/#/--subpath=}" flakepak "$ref"
[[ $(flatpak info --user --show-commit "$ref") == "$commit" ]]
deployed=$(flatpak info --user "$ref" | sed -n 's/^ *Subdirectories: //p')
[[ $deployed == "$(IFS=,; echo "${selected[*]}")" ]]
# Fsck skips the content of a commit pulled with only some subpaths; the
# revision was verified in full, and the pull checked every object it copied.
ostree --repo="$installation/repo" fsck
if [[ -n ${extraDataTool:-} ]]; then
    python3 "$extraDataTool" clean "$revisionsPath" "$repo" "$installation"
fi

base="$installation/$ref"
name=$(readlink "$base/active")
mkdir -p "$out/repo/objects/${commit:0:2}" "$out/repo/state"
mv "$base/$name" "$out/$name"
ln -s "$name" "$out/active"
# Flatpak reads the commit for info; the detached metadata keeps signatures.
for kind in commit commitmeta; do
    object="objects/${commit:0:2}/${commit:2}.$kind"
    if [[ -s $installation/repo/$object ]]; then
        cp "$installation/repo/$object" "$out/repo/$object"
    fi
done
if [[ -e $installation/repo/state/$commit.commitpartial ]]; then
    touch "$out/repo/state/$commit.commitpartial"
fi
jq -n --arg ref "$ref" --arg commit "$commit" \
    '{ $ref, $commit, subpaths: $ARGS.positional }' --args "${selected[@]}" > "$out/deployment.json"
