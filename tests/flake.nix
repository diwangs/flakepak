# Flake for Flakepak's checks and opt-in tests. It is separate from the root
# flake so that consumers do not inherit test-only inputs such as Home Manager.
# Run `nix flake check 'path:.?dir=tests'` from the repository root.
{
  description = "Flakepak checks and tests";

  inputs = {
    flakepak.url = "path:..";
    nixpkgs.follows = "flakepak/nixpkgs";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      flakepak,
      nixpkgs,
      home-manager,
      ...
    }:
    let
      inherit (nixpkgs) lib;
      forAllSystems = f: lib.genAttrs flakepak.lib.systems (system: f nixpkgs.legacyPackages.${system});
      packagesFor = pkgs: flakepak.packages.${pkgs.stdenv.hostPlatform.system};
    in
    {
      checks = forAllSystems (
        pkgs:
        import ./. {
          inherit pkgs home-manager nixpkgs;
          inherit (flakepak.lib) mkLib;
        }
        // {
          inherit (packagesFor pkgs) update-flatpaks;
        }
      );

      apps = forAllSystems (pkgs: {
        # Opt-in: needs network access and downloads the Freedesktop SDK.
        test-e2e-manifest =
          let
            test = pkgs.callPackage ./e2e { inherit (packagesFor pkgs) update-flatpaks; };
          in
          {
            type = "app";
            program = lib.getExe test;
            meta = { inherit (test.meta) description; };
          };
      });

      inherit (flakepak) formatter;
    };
}
