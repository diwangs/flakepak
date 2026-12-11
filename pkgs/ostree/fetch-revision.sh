#!/usr/bin/env bash
set -euo pipefail

echo "Fetching $remoteName $ref@$commit from $url"
repo=$(mktemp -d)
trap 'rm -rf "$repo"' EXIT
ostree --repo="$repo" init --mode=archive
ostree --repo="$repo" config set core.min-free-space-percent 0
ostree --repo="$repo" remote add --gpg-import="$gpgKey" \
    --set=gpg-verify=true --set=gpg-verify-summary=true \
    --set=tls-ca-path="$caBundle" "$remoteName" "$url"
ostree --repo="$repo" pull --depth=0 --disable-static-deltas --http-header=User-Agent=flakepak/0.1 "$remoteName" "$ref@$commit"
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
