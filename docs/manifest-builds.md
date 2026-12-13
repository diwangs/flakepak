# Manifest builds

A custom manifest request specifies its whole source root and the manifest
path within it.

```nix
{
  appId = "org.example.App";
  source = {
    provider = "manifest";
    src = ./flatpak/org.example.App;
    manifest = "org.example.App.yml";
  };
}
```

For a remote source, use a non-Flake input with `flake = false` and pass its
`outPath` as `src`. `flake.lock` pins that source. The Flatpak lock records the
source tree hash, source-cache hash, exact build dependencies, output refs,
and output hashes. Paths in a JSON request file are relative to that file.

To use a custom fallback, set `source.provider = "flathub"` and put `src` and
`manifest` under `source.fallback`. Flakepak can also record a historical GitHub
recipe candidate from the signed commit subject and validate the matching app
manifest, including pinned recipe-tree submodules. For Flathub revisions that
declare install-time extra data, the updater skips automatic fallback discovery.
Use `--provider manifest APP_ID` to request a transition for an app
with a previous Flathub lock. The updater retries unverified recipe discovery
using the signed metadata of the locked commit. Enable
`flakepak.allowManifestFallback` to consume the
transitioned lock. `--provider flathub APP_ID` requests a transition back.

The Flathub provider verifies repository signatures and exact signed ref
bindings using the pinned Flathub key. Revisions are fetched as loose objects;
if the remote lacks one, the fetch retries with Flathub's static deltas and
recomputes every object checksum. Manifest builds use pinned source and
build inputs and record local build provenance. A rebuilt commit may match the
original commit or content checksum, or may be a replacement with different
content. Manifest builds currently accept HTTPS archives and files with SHA-256
or SHA-512, HTTPS Git sources pinned to full commits, and supported local source
types.
Git submodules are fetched recursively over HTTPS at the commits recorded in
their parent trees. Flakepak hashes a cache of the pinned Git objects and
uses it to build offline. Regenerate prototype manifest locks created with
the previous Git cache format. SDK extensions that a recipe lists in
`sdk-extensions` are pinned as build dependencies, at the first branch that the
SDK's extension point lists and Flathub publishes. They are needed only to build
the app, so they are not part of its installed closure. `add-build-extensions`
and extra data in manifest builds or their build dependencies are outside the
supported build path.


## Fallback hash mismatch

In fallback mode, Flakepak lock only locks future rebuild against the hashes
initially recorded by Flakepak itself. Notably, it may produce different
binaries and NAR hashes from Flathub, even at the same application version and
Git commit. This is a fundamental limitation of Flatpak build recipe, which
doesn't contain enough build metadata for a fully reproducible build *a la* Nix.
When a Flatpak recipe specifies SDK and runtime branches, Flakepak pins the
revisions available when it creates the fallback lock. Export settings can also
differ. It is best considered as a best-effort approach (hence the name
"fallback").
