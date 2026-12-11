{
  description = "Declarative, read-only Flatpak installations built by Nix";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      flakepakLib = import ./lib { inherit lib; };
      forAllSystems = f: lib.genAttrs flakepakLib.systems (system: f nixpkgs.legacyPackages.${system});
      scopeFor = pkgs: import ./pkgs { inherit (pkgs) lib newScope; };
    in
    {
      # Pure functions, plus `mkLib pkgs` for the builders bound to a package set.
      lib = flakepakLib // {
        mkLib = pkgs: flakepakLib // scopeFor pkgs;
      };

      overlays.default = final: _prev: { flakepak = scopeFor final; };

      nixosModules = {
        flakepak = ./modules/nixos.nix;
        default = self.nixosModules.flakepak;
      };
      homeModules = {
        flakepak = ./modules/home-manager.nix;
        default = self.homeModules.flakepak;
      };

      packages = forAllSystems (
        pkgs:
        let
          scope = scopeFor pkgs;
        in
        {
          inherit (scope) update-flatpaks update-locks flakepak-inspect;
          default = scope.update-flatpaks;
        }
      );

      apps = forAllSystems (
        pkgs:
        let
          app = package: {
            type = "app";
            program = lib.getExe package;
            meta.description = package.meta.description;
          };
          packages = self.packages.${pkgs.stdenv.hostPlatform.system};
        in
        {
          update-flatpaks = app packages.update-flatpaks;
          update-locks = app packages.update-locks;
          flakepak-inspect = app packages.flakepak-inspect;
          default = self.apps.${pkgs.stdenv.hostPlatform.system}.update-flatpaks;
        }
      );

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          inputsFrom = [ self.packages.${pkgs.stdenv.hostPlatform.system}.update-flatpaks ];
          packages = [
            pkgs.nixfmt-tree
            pkgs.flatpak
            pkgs.flatpak-builder
            pkgs.ostree
            pkgs.jq
          ];
        };
      });

      # flake.nix marks the tree root, so formatting also works outside a Git checkout.
      formatter = forAllSystems (
        pkgs: pkgs.nixfmt-tree.override { settings.tree-root-file = "flake.nix"; }
      );

      # Checks live in ./tests so that consumers do not inherit test-only inputs:
      # nix flake check 'path:.?dir=tests'
    };
}
