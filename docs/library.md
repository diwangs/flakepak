# Using the library

The modules are built on a package scope of `callPackage`-style builders. Get
it for a package set with `flakepak.lib.mkLib pkgs`, or apply
`flakepak.overlays.default` and use `pkgs.flakepak`. The modules use
`pkgs.flakepak` when the overlay is applied, so `overrideScope` changes reach
them too. `flakepak.lib` also has the pure functions, such as
`readFlatpakLock` and `normalizePackageRequests`, which need no package set.

```nix
let
  flakepak = inputs.flakepak.lib.mkLib pkgs;
in
flakepak.mkLockedInstallation {
  lock = flakepak.readFlatpakLock ./flakepak.lock;
  requests = flakepak.normalizePackageRequests [ "org.gnome.Calculator" ];
}
```

Builders take only their own arguments; dependencies come from the scope and
can be replaced with `.override`, for example
`flakepak.mkFlatpakInstallation.override { fetchurl = myFetchurl; }`.
`mkFlatpakInstallation` takes `unmaintainedExtensions.<appId>.<extensionId>`,
a directory, as described in
[Unmaintained extensions](extensions.md#unmaintained-extensions).
`mkFirefoxSystemConfig { addons; }` builds such a directory for a
Firefox-based app, as shown in [Firefox add-ons](extensions.md#firefox-add-ons).
`mkFlatpakInstallation` also takes `gsettings.<appId>.<schemaId>.<key>`, as
described in [GSettings defaults](extensions.md#set-gsettings-defaults);
`mkGSettingsSchemas` builds the compiled schemas for one application.
`mkFlatpakInstallation` and `mkLockedInstallation` take `languages`, the
[languages](installation.md#languages) to deploy from Locale extensions. It
defaults to `[ "*" ]`, every language; the modules derive it from the system
or user locale. `languagesFromLocales` maps locales to languages as Flatpak
does.

`mkFlatpakInstallation` deploys each ref with `mkFlatpakDeployment` and
exposes the results as `passthru.deployments.<ref>`; see
[Generations share deployments](installation.md#generations-share-deployments).
Like the other builders, it takes Flatpak and OSTree from the scope's package
set. `contentAddressed = true` on either installation builder makes the
deployments [content-addressed](installation.md#content-addressed-deployments-experimental).
Both installation builders still accept `stripPayloadObjects` but ignore it,
with a warning.

For the standalone OSTree layer, `importOstreeRevision` from `mkLib` accepts an
experimental `parent` revision. The child references that parent store path
and can reuse its objects. Ordinary installation locks continue to use
self-contained revision outputs.
