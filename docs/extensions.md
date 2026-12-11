# Nix files and extensions

## Use Nix package files in Flatpak

`flakepak.filesystemOverrides.<appId>.files` exposes individual Nix-built files
to a selected app. The files are copied into a directory that the app can read
through a Flatpak filesystem override, and the app receives the directory in
`FLAKEPAK_NIX_FILES`. The `filesDirectory` option also provides the path at
evaluation time for apps that accept a specific environment variable or
configuration setting. Use it when the app can be told where to look; when the
app declares an extension point for the content, prefer
[`unmaintainedExtensions`](#unmaintained-extensions), which mounts it at a fixed
path inside the app without widening the sandbox.

For example, Zen's Flatpak reads its Hunspell dictionaries from `DICPATH`.
This module uses the English dictionary files from nixpkgs:

```nix
{ config, pkgs, ... }:
let
  id = "app.zen_browser.zen";
  dictionaries = "${pkgs.hunspellDicts.en_US}/share/hunspell";
in
{
  flakepak = {
    packages = [ id ];
    filesystemOverrides.${id}.files = {
      "en_US.aff" = "${dictionaries}/en_US.aff";
      "en_US.dic" = "${dictionaries}/en_US.dic";
    };
    overrides.${id}.Environment.DICPATH =
      toString config.flakepak.filesystemOverrides.${id}.filesDirectory;
  };
}
```

Enable Flakepak, configure `lockFile`, and run `update-flatpaks` when adding Zen
to the app list. Changes to the files take effect after a NixOS or Home Manager
switch. Those inputs are pinned by the consumer flake.

## Set GSettings defaults

Many GNOME apps keep their preferences in GSettings. Inside the sandbox they
are stored in `~/.var/app/<appId>/config/glib-2.0/settings/keyfile`, out of
reach of the host's dconf. `gsettings` on a package request changes their
defaults instead:

```nix
flakepak.packages = [
  {
    appId = "io.github.celluloid_player.Celluloid";
    gsettings."io.github.celluloid-player.Celluloid".mpv-options = "--hwdec=auto";
  }
];
```

Flakepak compiles the app's own schemas from its locked revision with these
defaults and points the app at them with `GSETTINGS_SCHEMA_DIR`, through a
read-only filesystem override. GLib searches that directory before `/app`.
Values are converted like dconf settings in NixOS: strings, booleans,
integers (`int32`), floats (`double`) and lists, with the `lib.gvariant`
constructors, such as `lib.gvariant.mkUint32 3`, for other types. Unknown
schemas or keys and values of the wrong type fail the build.

These are defaults, so they show up in the app's preferences and the app can
still change them. A value the user already set in the app keeps precedence;
reset it with `flatpak run --command=gsettings <appId> reset <schema> <key>`
to fall back to the managed default. Only schemas the app itself ships are
covered, not those of its runtime.

## Fill app extension points

Apps and runtimes declare extension points for optional content such as
plugins, codecs or site-wide configuration. Run
`flatpak remote-info --show-metadata flathub <app-id>` to see an app's
`[Extension …]` points; its runtime declares more. A point declared with
`subdirectories=true` takes any number of extensions named `<point>.<name>`,
each mounted at `<directory>/<name>`, such as OBS's
`com.obsproject.Studio.Plugin` or the Freedesktop runtime's
`org.freedesktop.Platform.GStreamer`.

### Extensions published on Flathub

Flatpak installs some extensions automatically, and Flakepak locks those with
the app. Opt-in ones, marked `no-autodownload`, are requested per package:

```nix
flakepak.packages = [
  {
    appId = "com.obsproject.Studio";
    extensions = [ "com.obsproject.Studio.Plugin.Gstreamer" ];
  }
];
```

`update-flatpaks` finds the point the extension fills in the app's or its
runtime's metadata, preferring an exact point over a `subdirectories` prefix.
It tries the point's listed branches in order, then locks the first published
one with the app. Changing the list makes the lock stale until you rerun
`update-flatpaks`.

### Unmaintained extensions

Flatpak calls extensions that no remote manages "unmaintained": a directory in
the installation's `extension/` folder, mounted like any other extension.
`unmaintainedExtensions` deploys directories of your own this way, next to the
app they extend. For example, Firefox declares
`org.mozilla.firefox.systemconfig`, mounted at `/app/etc/firefox`:

```nix
flakepak.packages = [
  {
    appId = "org.mozilla.firefox";
    unmaintainedExtensions."org.mozilla.firefox.systemconfig" = ./firefox-systemconfig;
  }
];
```

The build checks that the app or its runtime declares a matching point: either
the exact ID as a `no-autodownload` point, or a `subdirectories` point whose ID
is a prefix. It takes the branch from the declaration (the first one listed),
and refuses to shadow a managed Flatpak runtime of the same ID. Points with an
`enable-if` condition are not supported. Unmaintained extensions are not part
of the lock; changing them takes effect after a switch.

Flakepak copies each directory into a store path of its own, replacing links
with the files they point to, because links into the Nix store would dangle
inside the sandbox. The installation links that copy into `extension/`, so
generations share it until its content changes.

## Firefox add-ons

`mkFirefoxSystemConfig` builds a systemconfig extension that manages Firefox
add-ons in every profile of a Firefox-based Flatpak, such as Zen. Get it from
the overlay (`pkgs.flakepak`) or from `flakepak.lib.mkLib pkgs`. This example
installs uBlock Origin from a NUR overlay configured in the consumer's
nixpkgs:

```nix
{ pkgs, ... }:
{
  nixpkgs.overlays = [ inputs.flakepak.overlays.default ];
  flakepak.packages = [
    {
      appId = "app.zen_browser.zen";
      unmaintainedExtensions."app.zen_browser.zen.systemconfig" =
        pkgs.flakepak.mkFirefoxSystemConfig {
          addons = [ pkgs.nur.repos.rycee.firefox-addons.ublock-origin ];
        };
    }
  ];
}
```

Its AutoConfig script finds the extension through Gecko's system config
directory, `/app/etc/<app name>`, which is where Firefox-based Flatpaks mount
their systemconfig extension. It has only been tested with Zen.

The browser reconciles the add-ons in each profile when that profile next
starts. Close all its windows and relaunch after switching. An empty
`addons = [ ]` removes the managed copies as profiles reopen. Keep that setting
through the cleanup if you intend to remove the extension.

To manage whether an add-on runs in private windows, give it as
`{ package; privateBrowsing; }` instead of a bare package:

```nix
addons = [
  {
    package = pkgs.nur.repos.rycee.firefox-addons.ublock-origin;
    privateBrowsing = true;
  }
];
```

`true` allows it in private windows and `false` disallows it, applied each
time a profile starts, as with the add-ons themselves. Leaving it out keeps
whatever was chosen in `about:addons`. Add-ons that declare themselves not
allowed in private windows stay disallowed.

If a profile already has a manual copy of a declared add-on, Flakepak saves its
XPI under `flakepak/addon-backups/<add-on-id>/` inside that profile before
replacing it. `about:profiles` shows the profile directory. To restore the
backup, remove the add-on from the declaration, switch and restart the browser,
then use **Install Add-on From File** in `about:addons`. If it reports a
takeover error, check its browser console for messages prefixed with
`Flakepak add-ons`.
