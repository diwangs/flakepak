{
  pkgs,
  api,
  mkLib,
  nixpkgs,
  home-manager,
}:
let
  id = "org.example.TestApp";
  unknownId = "org.example.OtherApp";
  lockFile = ./fixtures/flatpak.lock.json;
  lock = api.readFlatpakLock lockFile;
  fixture = import ./fixtures { inherit pkgs api; };
  primary = lock.applications.${id}.primary;
  remote = api.flathubRemote.metadata;
  proprietary = "LicenseRef-proprietary=https://example.org/license";
  inherit (pkgs.stdenv.hostPlatform) system;
  packageSet = config: import nixpkgs { inherit system config; };
  revision = expression: lock.revisions.${primary} // { metadata.projectLicense = expression; };
  app =
    appPkgs: expression:
    (mkLib appPkgs).mkFlathubRevision {
      ref = primary;
      inherit remote;
      revision = revision expression;
    };
  installation =
    appPkgs: expression:
    (mkLib appPkgs).mkLockedInstallation {
      requests = api.normalizePackageRequests [ id ];
      lock = lock // {
        inherit remote;
        revisions = lock.revisions // {
          ${primary} = revision expression;
        };
      };
    };
  permitAll = packageSet { allowUnfree = true; };
  permitId = packageSet { allowUnfreePackages = [ id ]; };
  permitPredicate = packageSet {
    allowUnfreePredicate = package: pkgs.lib.getName package == id && !package.meta.license.free;
  };
  free = app pkgs "MIT";
  unfree = app pkgs proprietary;
  rejected = value: !(builtins.tryEval value).success;
  moduleConfig = {
    flakepak = {
      enable = true;
      # As flatpak.lock.json, but ${id} has no recorded license, as in locks
      # written before the updater recorded licenses, and ${unknownId} has an
      # unrecognized one.
      lockFile = ./fixtures/license-warnings.lock.json;
      packages = [
        id
        unknownId
      ];
    };
    nixpkgs.overlays = [ fixture.overlay ];
  };
  nixosConfig =
    extraModules:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        ../modules/nixos.nix
        { system.stateVersion = "26.05"; }
        moduleConfig
      ]
      ++ extraModules;
    }).config;
  nixos = nixosConfig [ ];
  unapproved = nixosConfig [
    ({ lib, ... }: {
      flakepak = {
        lockFile = lib.mkForce ./fixtures/unfree.lock.json;
        packages = lib.mkForce [ id ];
      };
    })
  ];
  # homeManagerConfiguration prints its warnings when `config` is read, so
  # inspect the same user configuration through the NixOS module instead.
  home =
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        home-manager.nixosModules.home-manager
        {
          system.stateVersion = "26.05";
          users.users.flakepak.isNormalUser = true;
          home-manager.users.flakepak = {
            imports = [
              ../modules/home-manager.nix
              moduleConfig
            ];
            home.stateVersion = "26.05";
          };
        }
      ];
    }).config.home-manager.users.flakepak;
  warns = id': config: pkgs.lib.any (pkgs.lib.hasPrefix "Flakepak: ${id'} ") config.warnings;
in
assert free.meta.license == pkgs.lib.licenses.mit;
assert unfree.meta.license == pkgs.lib.licenses.unfree;
assert unfree.passthru.projectLicense == proprietary;
assert
  (app pkgs "LicenseRef-proprietary=https://example.org/license(v1)").meta.license
  == unfree.meta.license;
assert (app pkgs "GPL-2.0+").meta.license == pkgs.lib.licenses.gpl2Plus;
assert
  (app pkgs "Apache-2.0 WITH LLVM-exception").meta.license
  == (with pkgs.lib.licenses; WITH asl20 llvm-exception);
assert
  (app pkgs "(MIT OR Apache-2.0) AND CDDL-1.0+").meta.license == (
    with pkgs.lib.licenses;
    AND [
      (OR [
        mit
        asl20
      ])
      (PLUS cddl)
    ]
  );
assert (app pkgs "MIT OR ${proprietary}").drvPath != "";
assert rejected (app pkgs "MIT AND ${proprietary}").drvPath;
assert rejected (installation pkgs proprietary).drvPath;
assert (installation permitAll proprietary).drvPath != "";
assert (installation permitId proprietary).drvPath != "";
assert (installation permitPredicate proprietary).drvPath != "";
assert free.outPath == (app permitId proprietary).outPath;
assert free.drvPath == (app permitId proprietary).drvPath;
assert (installation pkgs "MIT").passthru.applications.${id}.meta.license == free.meta.license;
assert !(app pkgs "MIT AND (").meta ? license;
assert !(app pkgs "MIT WITH Apache-2.0").meta ? license;
assert warns id nixos && warns unknownId nixos;
assert warns id home && warns unknownId home;
assert nixos.flakepak.installation.package.drvPath != "";
assert home.flakepak.installation.package.drvPath != "";
assert rejected unapproved.flakepak.installation.package.drvPath;
assert unapproved.flakepak.normalizedRequests ? ${id};
true
