{
  api,
  fixture,
}:
let
  appId = "org.example.Manifest";
  ref = "app/${appId}/x86_64/stable";
  recipe = {
    src = ./fixtures/manifest;
    manifest = "${appId}.yml";
    treeHash = "sha256-abnstiibkCo6fpOf2DNgEjaDwWN4/B+YUVvG7ylX2Ek=";
  };
  sources = api.mkManifestSourceCache {
    inherit recipe appId;
    hash = "sha256-pQpattmS9VmO3ZIQUFn66az8GSmB4IvYhTTCFn6SUmo=";
  };
  build = api.mkManifestBuildRepository {
    inherit
      recipe
      appId
      sources
      ;
    buildRevisions.${fixture.runtime} = fixture.revisions.${fixture.runtime};
    expectedRefs = [ ref ];
  };
in
api.importOstreeRevision {
  inherit ref;
  sourceRepo = "${build}/repo";
}
