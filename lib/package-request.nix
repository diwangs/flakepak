{ lib }:
let
  inherit (builtins) isString match;
  validId =
    value:
    isString value && match "[A-Za-z_][A-Za-z0-9_-]*(\\.[A-Za-z_][A-Za-z0-9_-]*){2,}" value != null;
  validCommit = value: isString value && match "[0-9a-f]{64}" value != null;
  validManifest =
    value:
    isString value
    && lib.all (segment: segment != "." && segment != ".." && segment != "") (lib.splitString "/" value)
    && match "[^\n\r]+" value != null;
  normalizeRecipe =
    context: recipe:
    assert lib.assertMsg ((recipe.src or null) != null) "${context}: manifest source root is required";
    assert lib.assertMsg (validManifest (
      recipe.manifest or null
    )) "${context}: use a manifest path relative to its source root";
    {
      inherit (recipe) src manifest;
    };
  normalize =
    input:
    let
      request = if isString input then { appId = input; } else input;
      appId = request.appId or (throw "Flakepak application ID is required");
      branch = request.branch or "stable";
      commit = request.pin.commit or null;
      version = request.pin.version or null;
      provider = request.source.provider or "flathub";
      fallback = request.source.fallback or null;
      extensions = request.extensions or [ ];
      recipe = {
        src = request.source.src or null;
        manifest = request.source.manifest or null;
      };
    in
    assert lib.assertMsg (validId appId) "Invalid Flatpak application ID: ${toString appId}";
    assert lib.assertMsg (
      branch == "stable"
    ) "${appId}: only the stable application branch is supported";
    assert lib.assertMsg (
      commit == null || validCommit commit
    ) "${appId}: pin.commit must be a 64-character hexadecimal checksum";
    assert lib.assertMsg (
      version == null || (isString version && version != "")
    ) "${appId}: pin.version must be a nonempty exact version";
    assert lib.assertMsg (lib.elem provider [
      "flathub"
      "manifest"
    ]) "${appId}: unknown provider ${provider}";
    assert lib.assertMsg (
      provider != "manifest" || fallback == null
    ) "${appId}: a primary manifest cannot specify a fallback";
    assert lib.assertMsg (
      provider != "flathub" || (recipe.src == null && recipe.manifest == null)
    ) "${appId}: use source.fallback for a Flathub recipe";
    assert lib.assertMsg (
      builtins.isList extensions && lib.all validId extensions && lib.allUnique extensions
    ) "${appId}: extensions must be a list of distinct Flatpak extension IDs";
    {
      inherit appId branch extensions;
      pin = { inherit commit version; };
      source = {
        inherit provider;
      }
      // (
        if provider == "manifest" then
          normalizeRecipe appId recipe
        else
          { fallback = if fallback == null then null else normalizeRecipe appId fallback; }
      );
    };
  normalizeAll =
    requests:
    lib.foldl' (
      result: input:
      let
        request = normalize input;
      in
      if result ? ${request.appId} then
        throw "Duplicate Flatpak application: ${request.appId}"
      else
        result // { ${request.appId} = request; }
    ) { } requests;
  snapshot =
    request:
    {
      inherit (request) branch pin;
      inherit (request.source) provider;
    }
    // lib.optionalAttrs (request.source ? manifest) {
      inherit (request.source) manifest;
    }
    // lib.optionalAttrs ((request.source.fallback or null) != null) {
      fallbackManifest = request.source.fallback.manifest;
    }
    // lib.optionalAttrs ((request.extensions or [ ]) != [ ]) {
      extensions = lib.sort builtins.lessThan request.extensions;
    };
in
{
  inherit
    normalize
    normalizeAll
    snapshot
    validCommit
    validId
    validManifest
    ;
}
