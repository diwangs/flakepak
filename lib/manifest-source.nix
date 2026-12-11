{ lib }:
# Copy a manifest source tree and check it against the locked tree hash.
appId: recipe:
if lib.isDerivation recipe.src then
  recipe.src
else
  let
    source = {
      path = recipe.src;
      name = "flakepak-manifest-source";
    };
    actual = builtins.path source;
    expected = builtins.path (source // { sha256 = recipe.treeHash; });
    stale = "${appId}: stale manifest source tree. Run update-flatpaks ${appId}";
  in
  builtins.addErrorContext stale (
    assert lib.assertMsg (toString actual == toString expected) stale;
    actual
  )
