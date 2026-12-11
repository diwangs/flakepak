{
  lib,
  stdenv,
  flakepakLib,
  fetchFlathubRevision,
  fetchFlathubManifestRecipe,
  importOstreeRevision,
  mkFlatpakInstallation,
  mkManifestBuildRepository,
  mkManifestSourceCache,
  withApplicationMetadata,
}:
{
  lock,
  requests,
  overrides ? { },
  filesystemOverrides ? { },
  unmaintainedExtensions ? { },
  gsettings ? { },
  languages ? [ "*" ],
  contentAddressed ? false,
  allowManifestFallback ? false,
  stripPayloadObjects ? false,
}:
let
  graph = flakepakLib.selectFlatpakLock {
    inherit lock allowManifestFallback;
    selected = requests;
    arch = flakepakLib.flatpakArch stdenv.hostPlatform;
  };
  checkFallback =
    id: app:
    let
      fallback = requests.${id}.source.fallback or null;
    in
    fallback == null
    || (app.recipe or null) != null
    || builtins.seq (flakepakLib.checkedManifestSource id {
      inherit (fallback) src;
      treeHash =
        app.fallback.treeHash or (throw "${id}: stale fallback recipe. Run update-flatpaks ${id}");
    }) true;
  binary =
    ref: revision:
    fetchFlathubRevision {
      inherit ref revision;
      inherit (lock) remote;
    };
  buildRepositories = lib.mapAttrs (
    id: app:
    let
      locked = app.recipe or (throw "${id}: lock is missing its manifest recipe");
      source = requests.${id}.source;
      request = if source.provider == "manifest" then source else source.fallback;
      recipe = locked // {
        src =
          if request != null then
            request.src
          else if (locked.sourceKind or null) == "flathub-github" then
            fetchFlathubManifestRecipe {
              appId = id;
              inherit (locked) revision;
              hash = locked.treeHash;
              fetchSubmodules = locked.fetchSubmodules or false;
            }
          else
            throw "${id}: declare the locked fallback source";
      };
    in
    mkManifestBuildRepository {
      inherit recipe;
      appId = id;
      expectedRefs = locked.outputs;
      sources = mkManifestSourceCache {
        inherit recipe;
        appId = id;
        hash = locked.sourceCacheHash;
      };
      buildRevisions = lib.mapAttrs binary locked.buildRevisions;
    }
  ) (lib.filterAttrs (_: app: (app.recipe or null) != null) graph.applications);
  build =
    ref: revision:
    if revision.provider == "flathub" then
      binary ref revision
    else
      importOstreeRevision {
        inherit ref;
        sourceRepo = "${buildRepositories.${revision.recipe}}/repo";
        name = flakepakLib.revisionName ref revision;
        expectedCommit = revision.commit;
        expectedContentChecksum = revision.contentChecksum;
        hash = revision.narHash;
      };
  applicationPackages = lib.mapAttrs (
    id: app:
    let
      revision = graph.revisions.${app.primary};
    in
    withApplicationMetadata id revision (build app.primary revision)
  ) graph.applications;
  primaryIds = lib.mapAttrs' (id: app: lib.nameValuePair app.primary id) graph.applications;
in
assert lib.all (id: checkFallback id graph.applications.${id}) (
  builtins.attrNames graph.applications
);
mkFlatpakInstallation {
  inherit
    applicationPackages
    overrides
    filesystemOverrides
    unmaintainedExtensions
    gsettings
    languages
    contentAddressed
    stripPayloadObjects
    ;
  inherit (graph) applications;
  revisions = lib.mapAttrs (ref: revision: {
    path = toString (
      if primaryIds ? ${ref} then applicationPackages.${primaryIds.${ref}} else build ref revision
    );
    inherit (revision) commit contentChecksum;
    metadata = revision.metadata or { };
    extraData = revision.extraData or [ ];
  }) graph.revisions;
}
