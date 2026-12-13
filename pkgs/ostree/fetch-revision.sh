#!/usr/bin/env bash
set -euo pipefail

echo "Fetching $remoteName $ref@$commit from $url"
repo=$(mktemp -d)
deltas=$(mktemp -d)
trap 'rm -rf "$repo" "$deltas"' EXIT
init() {
    ostree --repo="$1" init --mode="$2"
    ostree --repo="$1" config set core.min-free-space-percent 0
    ostree --repo="$1" remote add --gpg-import="$gpgKey" \
        --set=gpg-verify=true --set=gpg-verify-summary=true \
        --set=tls-ca-path="$caBundle" "$remoteName" "$url"
}
pull=(pull --depth=0 --http-header=User-Agent=flakepak/0.1)
init "$repo" archive
if ! ostree --repo="$repo" "${pull[@]}" --disable-static-deltas "$remoteName" "$ref@$commit"; then
    # A remote can lack loose objects that its static deltas still carry, and
    # Flatpak clients, which prefer deltas, never notice. Libostree applies
    # deltas only to bare repositories: pull the signed commit into one, then
    # copy it here, recomputing every object checksum.
    echo "Retrying $ref@$commit with static deltas" >&2
    init "$deltas" bare-user-only
    ostree --repo="$deltas" "${pull[@]}" --require-static-deltas "$remoteName" "$ref@$commit"
    [[ $(ostree --repo="$deltas" rev-parse "$remoteName:$ref") == "$commit" ]]
    ostree --repo="$repo" pull-local --untrusted --depth=0 "$deltas" "$commit"
    ostree --repo="$repo" refs --create="$remoteName:$ref" "$commit"
    rm -rf "$deltas"
fi
[[ $(ostree --repo="$repo" rev-parse "$remoteName:$ref") == "$commit" ]]
ostree --repo="$repo" show --gpg-verify-remote="$remoteName" "$commit"

# Older commits can lack a collection binding. Verify one whenever present.
collection=
if ostree --repo="$repo" show --print-metadata-key=ostree.collection-binding "$commit" >/dev/null 2>&1; then
    collection=$collectionId
fi
# An exact checksum must still be signed for the requested ref.
ostree --repo="$repo" show --print-metadata-key=ostree.ref-binding "$commit" >/dev/null
bash "$canonicalize" "$repo" "$ref" "$commit" "$out" "$collection"
