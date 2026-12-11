# Checks and troubleshooting

`nix develop` provides the updater's Python environment, Flatpak tools, and
`treefmt`.

```sh
nix fmt
nix flake check 'path:.?dir=tests'
nix build 'path:.?dir=examples/basic#nixosConfigurations.example.config.system.build.flakepakInstallation'
nix build 'path:.?dir=examples/basic#homeConfigurations.example.config.flakepak.installation.package'
```

Checks and tests live in the [tests](../tests) flake, so consumers of the root
flake do not inherit test-only inputs such as Home Manager. Refer to it as
`path:.?dir=tests` rather than `./tests`: its `flakepak` input is the parent
directory, which only resolves when the whole repository is the flake source.
The checks include `shellcheck` over the standalone `.sh` build scripts (policy
in [.shellcheckrc](../.shellcheckrc)) and `lock-schema`, which validates the
example lock against both [lock-schema.json](../updater/lock-schema.json) and
the Nix lock validator. `sharing` checks which deployments a change rebuilds,
including a Nixpkgs update of Flatpak and OSTree, and `locales` checks the
deployed languages.

`nix run 'path:.?dir=tests#test-e2e-manifest'` is an opt-in end-to-end test of manifest
builds against Flathub. It locks GNU Hello from
[tests/e2e/hello](../tests/e2e/hello) with `update-flatpaks`, rebuilds the
installation from that lock in Nix, and runs the app. It needs network access
and downloads the Freedesktop runtime and SDK. Set `FLAKEPAK_E2E_KEEP=1` to
keep its working directory.

The regular checks use local fixtures, including a signed HTTP repository and
NixOS VMs for system and standalone Home Manager launches. The real lock in
[examples/basic](../examples/basic) pins GNOME Calculator from Flathub. Its pinned
revision outputs can be cached and the installation composed offline once the
inputs and build tools are available.

## Troubleshooting

If desktop exports are missing, start a new session and check the configured
installation variable and `XDG_DATA_DIRS`. Configure an XDG Desktop Portal
backend appropriate to your desktop. The updater uses the default Flatpak GL
drivers and resolves locale refs with English selected. The lock pins Locale
extensions in full, and the composer deploys the directories of
[`flakepak.languages`](installation.md#languages) from them. If an app shows
English where you expect a translation, check that its language is in that
list. Host-specific proprietary NVIDIA driver extensions require further
integration.

## Storage

For storage analysis, run `nix run .#flakepak-inspect -- --sizes STORE_PATH`.
For an installation it also reports its closure, which holds the deployments.

Each locked ref is deployed into a store path of its own (see
[Generations share deployments](installation.md#generations-share-deployments)).
A deployment holds Flatpak's checkout and the ref's commit, but no OSTree
payload objects: its build runs `ostree fsck` on them and discards them. A
NAR, and so a binary cache, therefore no longer carries each file twice, once
as a checkout and once as a payload object. Locale extensions hold only the
[selected languages](installation.md#languages). For the GNOME Calculator
example with the default English:

| Composition                          | Allocated | NAR     |
|--------------------------------------|-----------|---------|
| One output, all languages (before)   | 2.62 GB   | 6.23 GB |
| One output, English only             | 1.74 GB   | 3.78 GB |
| Installation (links, commits, exports) | 0.27 MB | 0.10 MB |
| Installation closure                 | 2.09 GB   | 2.11 GB |

Within one output, OSTree stored a file shared by two refs once. Separate
deployments store it in each: the example's two `GL.default` 26.08 refs share
about 375 MB. Set `nix.settings.auto-optimise-store = true`, or run
`nix-store --optimise` regularly with `nix.optimise.automatic = true`, to
hardlink identical files across store paths. That brings the example back to
about 1.72 GB, and also deduplicates files that different commits of a ref
have in common. A configuration with ten apps on the Freedesktop, GNOME and
KDE runtimes went from one 7.3 GiB output (19.2 GiB as a NAR) per generation to
a 1.2 MB installation whose deployments take 7.8 GiB, or 6.2 GiB after
optimisation, shared by every generation with the same locked commits and
Nixpkgs.

Rebuilding the example added these store paths:

| Change                                   | New store paths                 | NAR     |
|------------------------------------------|---------------------------------|---------|
| An override                              | installation                    | 0.10 MB |
| A GSettings default                      | installation, compiled schemas  | 0.10 MB |
| A comment in `compose-installation.sh`   | installation                    | 0.10 MB |
| Another locked commit of Calculator      | installation, its deployment    | 5.1 MB  |
| A Nixpkgs update of Flatpak              | installation, every deployment  | 2.11 GB |

Before, each of these built a new 6.23 GB output. Deployments follow your
Nixpkgs: an update that changes Flatpak, OSTree or the standard environment
deploys every ref again, as does a change to `deployment.nix` or `deploy.sh`,
or to `extra_data.py` for apps with extra data. A change to the runtime that
an app's extra data is applied in deploys that app again. Pin Nixpkgs to
choose how often that happens. Redeployed refs usually contain the same files
as before: after the Flatpak update above, every file matched the previous
deployments, so with store optimisation the new paths took almost no
additional disk space, only build time. With
[content-addressed deployments](installation.md#content-addressed-deployments-experimental),
they keep their store paths instead: the same update then added only the
0.10 MB installation.

OSTree checksums cover file modes, which Nix normalizes when it adds a path to
the store, so `ostree fsck` cannot verify payload objects there; it already
failed on the earlier single-output installations. Revisions are checked with
`ostree fsck --verify-bindings` when they are fetched, and deployments before
they enter the store. Cache the revisions and deployments for reuse across
configurations and generations.
