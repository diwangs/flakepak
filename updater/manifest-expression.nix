# Builds one stage of a manifest recipe for the updater. The updater package
# binds `nixpkgs`, `system`, and `flakepakSrc`; the updater passes `dataFile`
# with `nix build --file ... --argstr dataFile <path>`.
{
  nixpkgs,
  system,
  flakepakSrc,
  dataFile,
}:
let
  data = builtins.fromJSON (builtins.readFile dataFile);
  pkgs = import nixpkgs {
    inherit system;
    config = { };
    overlays = [ ];
  };
  flakepak = import (flakepakSrc + "/pkgs") { inherit (pkgs) lib newScope; };
  recipe = data.recipe // {
    src = /. + data.recipe.src;
  };
  sources = flakepak.mkManifestSourceCache {
    inherit recipe;
    inherit (data) appId;
    hash = data.recipe.sourceCacheHash or pkgs.lib.fakeHash;
  };
in
if data.stage == "recipe-tree" then
  flakepak.fetchFlathubManifestRecipe {
    inherit (data) appId;
    inherit (data.recipe) revision fetchSubmodules;
    hash = data.recipe.treeHash or pkgs.lib.fakeHash;
  }
else if data.stage == "sources" then
  sources
else
  flakepak.mkManifestBuildRepository {
    inherit recipe sources;
    inherit (data) appId;
    expectedRefs = null;
    buildRevisions = builtins.mapAttrs (
      ref: revision:
      flakepak.mkFlathubRevision {
        inherit ref revision;
        inherit (data) remote;
      }
    ) data.recipe.buildRevisions;
  }
