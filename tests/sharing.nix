# Installations share each ref's deployment unless that ref, its subpaths or
# the tools that deploy it change. Configuration changes only rebuild the
# small installation that links the deployments.
{
  pkgs,
  api,
  mkLib,
  fixture,
}:
let
  inherit (pkgs) lib;
  lock = api.readFlatpakLock ./fixtures/flatpak.lock.json;
  # Fixed-output revisions, as from a lock: their paths ignore the toolchain.
  revisions = lib.mapAttrs fixture.importLocked lock.revisions;
  applications = lib.mapAttrs (_: app: {
    inherit (app) primary runtime related;
  }) lock.applications;
  compose =
    scope: args:
    scope.mkFlatpakInstallation (
      {
        inherit applications revisions;
        languages = [ "de" ];
      }
      // args
    );
  base = compose api { };
  # A Nixpkgs update with other Flatpak and OSTree builds deploys every ref
  # again: deployments follow the consumer's Nixpkgs.
  bumped = compose (mkLib (
    pkgs.extend (
      _: prev: {
        flatpak = prev.flatpak.overrideAttrs { FLAKEPAK_TEST_BUMP = "1"; };
        ostree = prev.ostree.overrideAttrs { FLAKEPAK_TEST_BUMP = "1"; };
      }
    )
  )) { };
  overridden = compose api { overrides.${fixture.translatedId}.Context.sockets = [ "x11" ]; };
  withFiles = compose api {
    filesystemOverrides.${fixture.translatedId}.files."note.txt" = pkgs.writeText "note" "note\n";
  };
  french = compose api { languages = [ "fr" ]; };
  # A new commit of one app, with the same content.
  updatedRepo =
    pkgs.runCommand "flakepak-sharing-updated-repo"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.ostree
        ];
      }
      ''
        ostree --repo="$out" init --mode=archive
        ostree --repo="$out" config set core.min-free-space-percent 0
        flatpak build-commit-from --src-repo=${fixture.repo} --timestamp=2025-01-01T00:00:00Z \
          "$out" ${fixture.app}
      '';
  updated = compose api {
    revisions = revisions // {
      ${fixture.app} = api.importOstreeRevision {
        ref = fixture.app;
        sourceRepo = updatedRepo;
      };
    };
  };
  paths = installation: lib.mapAttrs (_: deployment: deployment.outPath) installation.deployments;
  changed =
    installation:
    lib.attrNames (lib.filterAttrs (ref: path: path != (paths base).${ref}) (paths installation));
in
assert changed overridden == [ ];
assert changed withFiles == [ ];
assert changed bumped == lib.attrNames revisions;
assert changed updated == [ fixture.app ];
assert changed french == [ fixture.locale ];
assert lib.all (installation: installation.drvPath != base.drvPath) [
  overridden
  withFiles
  updated
];
pkgs.runCommand "flakepak-test-sharing" { } ''
  for installation in ${base} ${overridden} ${updated}; do
    # Links, commits, refs and exports only.
    test "$(du -s --apparent-size -B1 "$installation" | cut -f1)" -lt 262144
    test "$(readlink -f "$installation/${fixture.runtime}/.deployment")" = ${
      base.deployments.${fixture.runtime}
    }
  done
  test "$(readlink -f ${overridden}/${fixture.app}/.deployment)" = ${base.deployments.${fixture.app}}
  test "$(readlink -f ${updated}/${fixture.app}/.deployment)" != ${base.deployments.${fixture.app}}
  grep -Fx 'sockets=x11;' ${overridden}/overrides/${fixture.translatedId}
  touch "$out"
''
