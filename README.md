# Flakepak

Declarative, reproducible Flatpaks for NixOS and Home Manager. 

Flakepak pins every app, runtime, and extension to an exact OSTree commit and builds them into a read-only installation you can switch to and roll back like any other Nix generation, while your app data stays safe in `~/.var/app`.

## Features
- 📜 **Declarative** - Manage with similar lifecycle to NixOS through OSTree-in-Nix approach
- 🧩 **Integrated** - Add `nixpkgs` files to Flatpak app via extension point (e.g., browser, IDE plugins)
- 🌱 **Gradual** - Install app side-by-side with your existing Flatpak management system (e.g., imperatively, or via other module) through named installation (NixOS module only).
- ⚡ **Fast** - Re-uses existing Flathub cache

## Quick-start

Add this flake as an input (with `inputs.flakepak.inputs.nixpkgs.follows = "nixpkgs"`)
and import `inputs.flakepak.nixosModules.default` or
`inputs.flakepak.homeModules.default`:

```nix
flakepak = {
  enable = true;
  lockFile = ./flakepak.lock;
  packages = [
    "org.gnome.Calculator"
    {
      appId = "org.gnome.Characters";
      branch = "stable";
    }
  ];
  overrides.global.Context.sockets = [ "wayland" "!x11" "!fallback-x11" ];
};
```

Generate the lock from your configuration directory, then switch and start a
fresh login session:

```sh
nix run <flakepak-url>#update-flatpaks -- --nixos my-host   # or --home my-profile
```

Rerun `update-flatpaks` whenever you add, remove, or update apps. Roll back with
the normal NixOS or Home Manager generations.

## Why Flakepak?

Modules like [nix-flatpak](https://github.com/gmodena/nix-flatpak) and
[declarative-flatpak](https://github.com/in-a-dil-emma/declarative-flatpak)
run `flatpak` on your machine when you switch, installing apps from remotes
into a regular installation. Flakepak builds the installation itself in Nix:

|                                | Flakepak                       | nix-flatpak                  | declarative-flatpak              |
|--------------------------------|--------------------------------|------------------------------|----------------------------------|
| When apps are fetched          | Build time, as Nix derivations | Activation, systemd service  | Setup script on switch           |
| Version locking                | Lock file for apps, runtimes, and extensions | Per-app commit pins | Per-app commit pins          |
| Rollback restores app versions | Yes, with the generation       | No, "not generational"       | Not documented                   |
| Disk use                       | Nix store; generations share each unchanged app and runtime | Regular installation | Regular installation |
| Offline rebuilds / binary caches | Yes                          | No, fetches from remotes     | No, for remote refs              |
| Nix files inside the sandbox   | Filesystem overrides and extension points | Filesystem overrides | Filesystem overrides       |

**Additional Points:**
- On NixOS, you can mix both: Flakepak's [named installation](docs/installation.md#named-installation-nixos) leaves the default installation to another tool.
- Use Flakepak if you want Flatpaks to be as reproducible and rollback-able as the rest of your system.
- Use `nix-flatpak` or `declarative-flatpak` if you prefer a regular installation (`nix-flatpak` leaves apps installed through the CLI or a software center alone by default), Flatpak data outside the Nix store (Flakepak keeps every app and runtime version a generation uses until it is garbage collected), no lock file to maintain, or are not on `x86_64-linux`.


## Documentation

- [Installation scopes](docs/installation.md) — NixOS vs. Home Manager, canonical link, named installation, unfree apps, extra data
- [Nix files and extensions](docs/extensions.md) — exposing Nix files, GSettings defaults, Flathub and unmaintained extensions, Firefox add-ons
- [Lock file](docs/lock.md) — updater options, pinning, combined updates
- [Manifest builds](docs/manifest-builds.md) — building from Flatpak manifests and the Flathub fallback
- [Library](docs/library.md) — using the builders directly
- [Development](docs/development.md) — checks, troubleshooting, storage

## Known Limitations
- Fallback hash mismatch - manifest fallback builds are best-effort and may not match Flathub binaries; see [Manifest builds](docs/manifest-builds.md#fallback-hash-mismatch).
- Gradual HM Module - Named installation is not supported in user profile. The HM module is only intended for exclusive Flatpak management by Flakepak.
- aarch64 - I don't have an ARM machine :(
