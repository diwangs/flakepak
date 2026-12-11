{ lib, requests }:
let
  refParser = import ./refs.nix { inherit lib; };
  validExtraData = import ./extra-data.nix { inherit lib; };
  validHash =
    value: builtins.isString value && builtins.match "sha256-[A-Za-z0-9+/]{43}=" value != null;
  validRef =
    ref:
    let
      parts = lib.splitString "/" ref;
    in
    builtins.length parts == 4
    && lib.elem (builtins.elemAt parts 0) [
      "app"
      "runtime"
    ]
    && requests.validId (builtins.elemAt parts 1)
    && builtins.match "[A-Za-z0-9_]+" (builtins.elemAt parts 2) != null
    && builtins.match "[A-Za-z0-9_][A-Za-z0-9_.-]*" (builtins.elemAt parts 3) != null;
  validateRevision =
    ref: revision:
    assert lib.assertMsg (validRef ref) "Invalid or unsupported lock ref: ${ref}";
    assert lib.assertMsg (requests.validCommit (
      revision.commit or null
    )) "${ref}: invalid locked commit";
    assert lib.assertMsg (requests.validCommit (
      revision.contentChecksum or null
    )) "${ref}: invalid locked content checksum";
    assert lib.assertMsg (validHash (revision.narHash or null)) "${ref}: invalid locked NAR hash";
    assert lib.assertMsg (lib.elem (revision.provider or null) [
      "flathub"
      "manifest"
    ]) "${ref}: invalid locked provider";
    assert lib.assertMsg (
      validExtraData (revision.extraData or [ ])
      && ((revision.extraData or [ ]) == [ ] || revision.provider == "flathub")
    ) "${ref}: invalid locked extra data";
    assert lib.assertMsg (
      (revision.metadata.projectLicense or null) == null
      || (
        builtins.isString revision.metadata.projectLicense
        && builtins.match "[[:space:]]*" revision.metadata.projectLicense == null
      )
    ) "${ref}: invalid locked project license";
    true;
  closure =
    app:
    [
      app.primary
      app.runtime
    ]
    ++ app.related;
  validateApp =
    revisions: id: app:
    let
      pin = app.request.pin;
      primary = revisions.${app.primary};
      provider = app.request.provider;
      recipe = app.recipe or null;
      outputs = lib.filter (ref: revisions.${ref}.provider == "manifest") (closure app);
      arch = (refParser.parse app.primary).arch or null;
    in
    assert lib.assertMsg (requests.validId id) "Invalid locked app ID: ${id}";
    assert lib.assertMsg (
      app.primary == "app/${id}/${toString arch}/${app.request.branch}"
    ) "${id}: locked app ref disagrees with request";
    assert lib.assertMsg (lib.all (ref: (refParser.parse ref).arch or null == arch) (
      closure app
    )) "${id}: locked closure mixes architectures";
    assert lib.assertMsg (app.request.branch == "stable") "${id}: unsupported branch in lock";
    assert lib.assertMsg (lib.hasPrefix "runtime/" app.runtime) "${id}: expected a runtime ref";
    assert lib.assertMsg (lib.all (lib.hasPrefix "runtime/") app.related)
      "${id}: expected related runtime refs";
    assert lib.assertMsg (
      lib.length (lib.unique (closure app)) == lib.length (closure app)
    ) "${id}: duplicate closure ref";
    assert lib.assertMsg (lib.all (ref: builtins.hasAttr ref revisions) (
      closure app
    )) "${id}: lock is missing a closure revision";
    assert lib.assertMsg (
      primary.provider == provider
      || (
        provider == "flathub"
        && primary.provider == "manifest"
        && (app.provenance.originalCommit or null) != null
      )
    ) "${id}: request and locked provider disagree";
    assert lib.assertMsg (
      pin.commit == null
      || (
        requests.validCommit pin.commit
        &&
          (if primary.provider == provider then primary.commit else app.provenance.originalCommit)
          == pin.commit
      )
    ) "${id}: lock does not satisfy the commit pin";
    assert lib.assertMsg (
      pin.version == null || (primary.metadata.version or null) == pin.version
    ) "${id}: lock does not satisfy the version pin";
    assert lib.all (
      extension:
      lib.assertMsg (lib.any (lib.hasPrefix "runtime/${extension}/") app.related) "${id}: requested extension ${extension} is missing from the lock. Run update-flatpaks ${id}"
    ) (app.request.extensions or [ ]);
    assert
      if outputs == [ ] then
        recipe == null
      else
        recipe != null
        && primary.provider == "manifest"
        && requests.validManifest (recipe.manifest or null)
        && builtins.isBool (recipe.fetchSubmodules or false)
        && validHash (recipe.treeHash or null)
        && validHash (recipe.sourceCacheHash or null)
        && lib.sort builtins.lessThan recipe.outputs == lib.sort builtins.lessThan outputs
        && lib.all (ref: (revisions.${ref}.recipe or null) == id) outputs
        && lib.all (
          ref:
          validateRevision ref recipe.buildRevisions.${ref}
          && recipe.buildRevisions.${ref}.provider == "flathub"
          && (recipe.buildRevisions.${ref}.extraData or [ ]) == [ ]
        ) (builtins.attrNames recipe.buildRevisions)
        && (
          recipe.manifest == (app.request.manifest or app.request.fallbackManifest or null)
          || (
            (recipe.sourceKind or null) == "flathub-github"
            && builtins.match "[0-9a-f]{40}" (recipe.revision or "") != null
          )
        );
    true;
  validate =
    lock:
    assert lib.assertMsg ((lock.schemaVersion or null) == 1) "Unsupported Flatpak lock schema version";
    assert lib.assertMsg (builtins.isAttrs (
      lock.remote or null
    )) "Flatpak lock is missing remote metadata";
    assert lib.all (ref: validateRevision ref lock.revisions.${ref}) (
      builtins.attrNames lock.revisions
    );
    assert lib.all (id: validateApp lock.revisions id lock.applications.${id}) (
      builtins.attrNames lock.applications
    );
    assert lib.assertMsg (
      lib.sort builtins.lessThan (
        lib.unique (lib.concatMap closure (builtins.attrValues lock.applications))
      ) == builtins.attrNames lock.revisions
    ) "Flatpak lock contains revisions outside the application closure";
    lock;
  read = path: validate (builtins.fromJSON (builtins.readFile path));
  select =
    {
      lock,
      selected,
      allowManifestFallback ? false,
      # Flatpak architecture of the host, or null to skip the check.
      arch ? null,
    }:
    let
      applications = lib.mapAttrs (
        id: request:
        let
          app = lock.applications.${id} or (throw "${id}: absent from Flatpak lock. Run update-flatpaks");
          primary = lock.revisions.${app.primary};
        in
        assert lib.assertMsg (request.appId == id) "Package request does not match application ${id}";
        assert lib.assertMsg (
          arch == null || (refParser.parse app.primary).arch == arch
        ) "${id}: lock targets ${(refParser.parse app.primary).arch}, but the host architecture is ${arch}";
        assert lib.assertMsg (
          app.request == requests.snapshot request
        ) "${id}: stale Flatpak lock. Run update-flatpaks ${id}";
        assert lib.assertMsg (
          request.source.provider != "flathub" || primary.provider == "flathub" || allowManifestFallback
        ) "${id}: manifest fallback is disabled";
        app
      ) selected;
      refs = lib.unique (lib.concatMap closure (builtins.attrValues applications));
    in
    {
      inherit applications;
      revisions = lib.getAttrs refs lock.revisions;
    };
in
{
  inherit read select validate;
}
