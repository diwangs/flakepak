# Generating and updating the lock

Run from your configuration directory. Substitute the Flakepak input URL and
the configuration attribute name.

```sh
nix run <flakepak-url>#update-flatpaks -- --nixos my-host
nix run <flakepak-url>#update-flatpaks -- --home my-profile
nix run <flakepak-url>#update-flatpaks -- --nixos my-host org.gnome.Calculator
```

The updater writes `flakepak.lock` in the current directory by default. Use
`--lock-file` for an alternate path, including an existing `flatpak.lock.json`.
Use `--flake` for a flake elsewhere or `--requests apps.json` with a JSON list
of requests. The updater can automatically select the configuration when the
flake contains exactly one NixOS or Home Manager configuration.
`--check` returns 1 if
the lock would change. Failures return 2 and preserve the existing lock.
A targeted update preserves unrelated entries. If a shared runtime needs a
different commit, update its dependent applications together. Applications are
removed from the lock on a full update after they are removed from the request
list.

## Pinning

A structured request can set `pin.version = "51.1"` or `pin.commit` to an exact
64-character OSTree checksum. When both are set, the selected commit must
report that version. Ordinary updates keep the commit chosen for a version pin.
Use `--refresh-pinned` to search again for the same version. Historical search
checks up to 30 retained parents and requires matching dependency metadata
when using the current Flathub transaction to construct the historical closure.

## Combined updates

For a combined update, run `update-locks` from your configuration directory:

```sh
nix run <flakepak-url>#update-locks -- --nixos my-host
```

It updates the flake inputs, runs `update-flatpaks` from the updated Flakepak
input (so the lock matches the Flakepak version you will build with), and
formats your configuration with `nix fmt`. Your flake must name the input
`flakepak`, or set `FLAKEPAK_INPUT` to its name. You can still expose the app
in your flake (`apps.<system> = flakepak.apps.<system>`) to run it as
`nix run .#update-locks`.

## Lifecycle

Switch or roll back using the normal NixOS or Home Manager generations. Use
`flatpak list`, `flatpak info`, and `flatpak run` in the configured scope.
Change the Nix configuration and regenerate the lock for installs, updates, and
removals. Software centers may display installed apps alongside lifecycle
actions that require a writable installation.
