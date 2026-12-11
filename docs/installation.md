# Installation scopes

NixOS redirects the system installation with `FLATPAK_SYSTEM_DIR` and adds the
export profile to the system environment. Home Manager sets
`FLATPAK_USER_DIR` and adds the exports to the user's data and executable search
paths. The same lock works in either scope. An embedded Home Manager installation
and the NixOS installation are mutually exclusive. After switching, start a
fresh login session to pick up the new environment. Home Manager installs
`pkgs.flatpak` for the `flatpak` command; set
`flakepak.flatpakPackage` to use another build. NixOS uses
`services.flatpak.package`.

## Canonical link

The default configuration leaves the canonical path alone. To opt into a link,
set `flakepak.installation.canonicalLink.enable = true`. Move any
existing installation at `/var/lib/flatpak` or `$XDG_DATA_HOME/flatpak` first.
The activation check refuses an existing directory, mount, or unrelated
symlink. If you disable the link option later, remove the previous link
explicitly after confirming its target. Leave `~/.var/app` in place.

## Named installation (NixOS)

To keep the default system installation available for Flatpak or nix-flatpak,
set `flakepak.installation.named.enable = true` on NixOS. This
registers a separate installation named `flakepak`, which you can use with
`flatpak list --installation=flakepak` and
`flatpak run --installation=flakepak APP_ID`. The module publishes app
launchers and icons in the system profile and routes the launchers to the named
installation. Use the canonical link option only with the default installation.

## Languages

Apps and runtimes ship their translations in Locale extensions, such as
`org.gnome.Platform.Locale`, with one directory per language. Like Flatpak
itself, Flakepak deploys only the directories of the selected languages, and
`flatpak info` lists them under `Subdirectories`. The lock still pins each
Locale extension in full, so changing the languages does not require running
`update-flatpaks`.

`flakepak.languages` takes the values of Flatpak's `languages` setting:
language codes, which are locales without territory, codeset or modifier (`de`
covers `de_DE.UTF-8` and `de_AT@euro`), or `[ "*" ]` for every language. The
default follows Flatpak's own detection:

- On NixOS, the languages of `i18n.defaultLocale` and of the `LC_*` entries in
  `i18n.extraLocaleSettings`, which Flatpak reads from systemd-localed, and of
  `i18n.extraLocales`, the other locales users can switch to. With
  `i18n.extraLocales = "all"`, every language.
- With Home Manager, the languages of `home.language`, plus `en` when
  `home.language.base` is unset, because `LANG` then comes from outside Home
  Manager.

When these name no language, for example with only the `C` locale, Flatpak
and Flakepak deploy every language. Flatpak also adds the languages of the
system's AccountsService users, which a build cannot see, so list those
explicitly:

```nix
flakepak.languages = [ "de" "en" "fr" ];
```

An app started in a language that is not deployed shows its untranslated text,
usually English. Flakepak selects languages for every `.Locale` extension, as
Flatpak does for related refs.

## Generations share deployments

Flakepak deploys each locked app, runtime and extension into a store path of
its own, verified against the lock. Like the revision it comes from, it is
named after the locked version: `org.gnome.Calculator-51.1.deployment` for an
app, and the branch for a runtime, such as `org.gnome.Platform-51.deployment`.
The
installation itself is a small directory that links those deployments and
holds their commits, exports, overrides and links to unmaintained extensions.
A rebuild therefore deploys only refs whose locked commit or
[languages](#languages) changed. Changes to overrides, GSettings, Nix files or
unmaintained extensions only build a new installation of a few hundred
kilobytes. Rolling back uses the older generation's deployments, which stay in
the store as long as that generation does.

Deployments are built with Flatpak and OSTree from your Nixpkgs. A Nixpkgs
update that changes them or anything they are built with, such as the
standard environment, deploys every ref again; on a fast-moving channel like
`nixos-unstable`, most updates do. To choose how often that happens, pin
Nixpkgs, for example to a release branch, and update it when you want to. A
Flakepak update that changes how refs are deployed also deploys every ref
once. Apps with extra data, such as Spotify, apply it inside their runtime, so
they are deployed again when that runtime's locked commit changes.

Flatpak sees an ordinary read-only installation: in
`app/<id>/<arch>/<branch>`, `active` points to `.deployment/<commit>`, and
`.deployment` links to the store. `flatpak info --show-location` prints that
path.

### Content-addressed deployments (experimental)

A Nixpkgs update that redeploys every ref usually produces the same files
again, but under new store paths. With Nix's experimental `ca-derivations`
feature, set `flakepak.installation.contentAddressed = true` and Nix stores
each deployment by its content instead: identical deployments keep their
store paths, so an update costs build time but no copies. Enable it in two
switches, because the Nix that builds a configuration must already have the
feature:

```nix
# First switch:
nix.settings.experimental-features = [ "nix-command" "flakes" "ca-derivations" ];
# Then, in a second switch:
flakepak.installation.contentAddressed = true;
```

On NixOS, evaluation fails if the option is on but `nix.settings` (or
`nix.extraOptions`) does not enable the feature, and warns while the feature is
on but the option is unset; set it to `false` to silence that. With
`nix.enable = false`, or with Home Manager, Flakepak cannot see how Nix is
configured, so make sure the daemon has the feature. Remote builders need it
too. Everything that depends on the installation, including the system
itself, then only gets its store path once the deployments are built, so tools
that read that path before building, such as `nix eval` on the system's
`outPath`, see a placeholder.

Code that turns such a path into a string at evaluation time can break. For
example, NixOS virtual machines (`nixos-rebuild build-vm` and NixOS tests that
mount the host store) compute their store registration path with `baseNameOf`
and look for it under `/nix/.ro-store/nix/store/` instead of `/nix/.ro-store/`.
The guest then has an empty store database, so `nix-env` and Home Manager
activation fail there. Real systems are not affected.

### Migrating from stripPayloadObjects

`flakepak.installation.stripPayloadObjects` no longer has an effect and only
causes a warning, so remove it. Installations never contain OSTree payload
objects now, only the commits that `flatpak info` reads. Each deployment build
checks the payload with `ostree fsck` before discarding it. As before, Flatpak
cannot repair or update the installation in place.

## Allow unfree Flatpaks

Flakepak records the project license from each app's locked AppStream metadata
and exposes recognized licenses as the app derivation's `meta.license`.
Nixpkgs blocks known unfree apps unless your Nixpkgs configuration allows them.
Use the full Flatpak application ID in `allowUnfreePackages`:

```nix
{
  nixpkgs.config.allowUnfreePackages = [ "com.spotify.Client" ];
  flakepak.packages = [ "com.spotify.Client" ];
}
```

The standard `allowUnfree` and `allowUnfreePredicate` settings also apply.
A predicate using `lib.getName pkg` receives the Flatpak app ID. Home Manager
uses the Nixpkgs configuration of its package set.

Missing and unrecognized licenses produce warnings during a rebuild. Run
`update-flatpaks` to backfill older entries, including selected pinned apps.
You can inspect each app derivation under
`flakepak.installation.package.passthru.applications.<appId>`.
Its `passthru.projectLicense` contains the original expression from the lock
when the revision has been inspected.

## Flatpak extra data

Signed Flathub revisions can declare extra data downloaded from a vendor,
such as the Spotify Snap used by `com.spotify.Client`. Add the app to
`flakepak.packages` and run `update-flatpaks`. The updater records
each payload's filename, HTTPS URL, SHA-256, and sizes alongside the exact
revision.

Nix fetches each payload as a fixed-output input. The ref's deployment checks
the lock against the commit metadata and stages the verified files in
Flatpak's local extra-data cache. Flatpak applies them in its normal install
sandbox, inside the deployment of the runtime the app names. The deployment
keeps the applied files and the original detached metadata, including
signatures, without the staging cache or the duplicate copy of the payload in
OSTree's detached metadata.

With the payloads and signed OSTree revisions already in the Nix store, the
generation can be built offline. Rebuilding an older generation whose
deployments were garbage collected still needs its exact vendor payloads.
Deployments of these apps contain proprietary vendor binaries, which matters
when publishing them to shared binary caches.
