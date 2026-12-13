#!/usr/bin/env bash
set -euo pipefail

export GNUPGHOME="$TMPDIR/gpg" HOME="$TMPDIR/home"
mkdir -m 700 "$GNUPGHOME" "$HOME"
gpg --batch --passphrase '' --quick-generate-key 'Flakepak fixture <fixture@example.org>' ed25519 sign 0
gpg --batch --export fixture@example.org > "$TMPDIR/key"

repo="$TMPDIR/server/repo"
tree="$TMPDIR/tree"
mkdir -p "$tree" "$TMPDIR/server"
echo 'signed fixture' > "$tree/file"
ref=test/example/x86_64/stable
collectionId=org.example.Test
ostree --repo="$repo" init --mode=archive --collection-id="$collectionId"
ostree --repo="$repo" config set core.min-free-space-percent 0
commit=$(ostree --repo="$repo" commit --branch="$ref" --tree="dir=$tree" --owner-uid=0 --owner-gid=0 --no-xattrs --gpg-sign=fixture@example.org --subject=Fixture)
echo 'second revision' > "$tree/file"
ostree --repo="$repo" commit --branch="$ref" --tree="dir=$tree" --owner-uid=0 --owner-gid=0 --no-xattrs --gpg-sign=fixture@example.org --subject=Second
ostree --repo="$repo" summary --update --gpg-sign=fixture@example.org

python -u - "$TMPDIR/server" > "$TMPDIR/server.log" 2>&1 <<'PY' &
import http.server
import os
import sys

os.chdir(sys.argv[1])
with http.server.ThreadingHTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler) as server:
    print(server.server_port)
    server.serve_forever()
PY
server=$!
trap 'kill "$server" || true' EXIT
for _ in {1..100}; do
    [[ -s $TMPDIR/server.log ]] && break
    kill -0 "$server"
    sleep 0.05
done
port=$(head -n1 "$TMPDIR/server.log")
export url="http://127.0.0.1:$port/repo" gpgKey="$TMPDIR/key"
export remoteName=fixture ref commit collectionId caBundle="$TMPDIR/unused"
summary_repo="$TMPDIR/summary-client"
ostree --repo="$summary_repo" init --mode=archive
ostree --repo="$summary_repo" remote add --gpg-import="$gpgKey" \
    --set=gpg-verify-summary=true fixture "$url"
ostree --repo="$summary_repo" remote summary --list-metadata-keys fixture
final=$out
export out="$TMPDIR/exact"
bash "$fetchRevision"
test "$(ostree --repo="$out/repo" rev-parse "$ref")" = "$commit"
test "$(ostree --repo="$out/repo" refs)" = "$ref"
ostree --repo="$out/repo" show --list-detached-metadata-keys "$commit" | grep -Fx ostree.gpgsigs

# A remote missing a loose object that a from-scratch static delta carries.
ostree --repo="$repo" static-delta generate --empty --to="$commit"
ostree --repo="$repo" summary --update --gpg-sign=fixture@example.org
missing=$(ostree --repo="$repo" ls -C "$commit" /file | awk '{print $5}')
mv "$repo/objects/${missing:0:2}/${missing:2}.filez" "$TMPDIR/missing.filez"
export out="$TMPDIR/delta"
bash "$fetchRevision"
# Earlier checks on exact opened its repository, which created tmp/cache.
diff -r --exclude=tmp "$TMPDIR/exact" "$out"

export collectionId=org.example.Other
export out="$TMPDIR/wrong-collection"
if bash "$fetchRevision"; then
    echo 'Incorrect collection accepted' >&2
    exit 1
fi
export collectionId=org.example.Test
export ref=test/example/x86_64/missing
if bash "$fetchRevision"; then
    echo 'Incorrect ref accepted' >&2
    exit 1
fi
export ref=test/example/x86_64/stable
gpg --batch --passphrase '' --quick-generate-key 'Other fixture <other@example.org>' ed25519 sign 0
gpg --batch --export other@example.org > "$gpgKey"
if bash "$fetchRevision"; then
    echo 'Incorrect signing key accepted' >&2
    exit 1
fi
ostree --repo="$summary_repo" remote add --gpg-import="$gpgKey" \
    --set=gpg-verify-summary=true other "$url"
if ostree --repo="$summary_repo" remote summary --list-metadata-keys other; then
    echo 'Summary accepted under the wrong key' >&2
    exit 1
fi
touch "$final"
