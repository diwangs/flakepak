#!/usr/bin/env bash
# Usage: canonicalize SOURCE_REPO REF COMMIT OUTPUT [COLLECTION] [PARENT]
set -euo pipefail
export LC_ALL=C

source_repo=$1 ref=$2 commit=$3 output=$4 collection=${5:-} parent=${6:-}
[[ $commit =~ ^[0-9a-f]{64}$ ]]
[[ $ref =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]]
echo "Canonicalizing $ref@$commit"

repo=$output/repo
mkdir -p "$output"
options=()
if [[ -n $collection ]]; then
    binding=$(ostree --repo="$source_repo" show --print-metadata-key=ostree.collection-binding "$commit")
    if [[ $binding != "'$collection'" ]]; then
        echo "$ref@$commit: expected collection $collection, got $binding" >&2
        exit 1
    fi
    options+=(--collection-id="$collection")
fi
ostree --repo="$repo" init --mode=archive "${options[@]}"
ostree --repo="$repo" config set core.min-free-space-percent 0
if [[ -n $parent ]]; then
    ostree --repo="$repo" config set core.parent "$parent"
fi
ostree --repo="$repo" pull-local --untrusted --depth=0 "$source_repo" "$commit"
ostree --repo="$repo" refs --force --create="$ref" "$commit"
ostree --repo="$repo" fsck --verify-bindings
checksum=$(ostree --repo="$repo" show "$commit" | awk '/^ContentChecksum: / {print $2}')
[[ $checksum =~ ^[0-9a-f]{64}$ ]]
if [[ -n ${expectedContentChecksum:-} && $checksum != "$expectedContentChecksum" ]]; then
    echo "$ref@$commit: expected content checksum $expectedContentChecksum, got $checksum" >&2
    exit 1
fi
jq -nS --arg ref "$ref" --arg commit "$commit" --arg contentChecksum "$checksum" \
    '{ $ref, $commit, $contentChecksum }' > "$output/revision.json"
# Keep detached metadata under objects/, including any imported signatures.
rm -rf "$repo/tmp" "$repo/state" "$repo/.lock"
# Libostree opens tmp even when the repository is sealed by Nix.
mkdir -p "$repo/tmp" "$repo/state"
