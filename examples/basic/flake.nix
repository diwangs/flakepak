{
  description = "Flakepak example with one shared system and user lock";

  inputs = {
    flakepak.url = "path:../..";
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
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      selected.flakepak = {
        enable = true;
        lockFile = ./flakepak.lock;
        packages = [ "org.gnome.Calculator" ];
      };
    in
    {
      nixosConfigurations.example = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          flakepak.nixosModules.default
          selected
          { system.stateVersion = "26.05"; }
        ];
      };
      homeConfigurations.example = home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = [
          flakepak.homeModules.default
          selected
          {
            home = {
              username = "example";
              homeDirectory = "/home/example";
              stateVersion = "26.05";
            };
          }
        ];
      };
      apps.${system} = flakepak.apps.${system};
      formatter.${system} = flakepak.formatter.${system};
    };
}
