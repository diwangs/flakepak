# A read-only Flatpak installation. Each locked ref is deployed in its own
# store path (mkFlatpakDeployment), which this derivation links in, so that
# generations share unchanged refs. It holds only what is specific to the
# configuration: links, commit metadata, exports, overrides and extensions.
{
  lib,
  runCommand,
  fetchurl,
  flatpak,
  ostree,
  jq,
  python3,
  glib,
  gobject-introspection,
  hicolor-icon-theme,
  flakepakLib,
  mkApplicationFiles,
  mkGSettingsSchemas,
  mkFlatpakDeployment,
}:
{
  revisions,
  applications,
  applicationPackages ? { },
  overrides ? { },
  # Per-application files exposed read-only inside the sandbox:
  # { <appId>.files.<relative destination> = <store path>; }
  filesystemOverrides ? { },
  # Unmaintained extensions per application:
  # { <appId>.<extension ID> = <directory>; }. Each fills an extension point
  # that the application or its runtime declares, and Flatpak mounts it there.
  unmaintainedExtensions ? { },
  # GSettings defaults per application: { <appId>.<schema ID>.<key> = <value>; },
  # compiled into the app's own schemas and exposed read-only to it.
  gsettings ? { },
  # Languages deployed from Locale extensions, as in `flatpak config --set
  # languages`: language codes such as "de", or "*" for every language.
  languages ? [ "*" ],
  # Content-address each deployment; needs Nix's ca-derivations feature.
  contentAddressed ? false,
  # Ignored: installations no longer contain OSTree payload objects.
  stripPayloadObjects ? false,
}:
let
  inherit (flakepakLib) validExtraData;
  localeSubpaths = flakepakLib.localeSubpaths languages;
  closure =
    app:
    [
      app.primary
      app.runtime
    ]
    ++ app.related or [ ];
  hasExtraData = revision: !(lib.isDerivation revision) && (revision.extraData or [ ]) != [ ];
  # The runtimes an extra-data ref's apply_extra step may run in: the runtime
  # of each application whose closure includes it, or else every runtime
  # without extra data. Flatpak picks the one the ref's metadata names.
  applyRuntimes =
    ref:
    let
      parents = lib.filter (app: builtins.elem ref (closure app)) (builtins.attrValues applications);
      candidates =
        if parents != [ ] then
          map (app: app.runtime) parents
        else
          lib.filter (other: lib.hasPrefix "runtime/" other && !hasExtraData revisions.${other}) (
            builtins.attrNames revisions
          );
    in
    lib.filter (runtime: runtime != ref && revisions ? ${runtime}) (lib.unique candidates);
  deployments = lib.mapAttrs (
    ref: revision:
    let
      record = if lib.isDerivation revision then { path = revision; } else revision;
      sources = record.extraData or [ ];
    in
    assert lib.assertMsg (validExtraData sources) "${ref}: invalid extra data";
    mkFlatpakDeployment {
      inherit ref contentAddressed;
      # Named after the locked version, like the revision.
      name = flakepakLib.deploymentName ref record;
      revision = record.path;
      commit = record.commit or null;
      contentChecksum = record.contentChecksum or null;
      subpaths = if flakepakLib.isLocaleRef ref then localeSubpaths else [ ];
      extraData = sources;
      extraDataPaths = map (
        source:
        fetchurl {
          inherit (source) name url sha256;
        }
      ) sources;
      runtimes = lib.optionalAttrs (sources != [ ]) (
        lib.genAttrs (applyRuntimes ref) (runtime: deployments.${runtime})
      );
    }
  ) revisions;
  fileDirectories = lib.mapAttrs (
    appId: override:
    mkApplicationFiles {
      inherit appId;
      files = override.files or { };
    }
  ) filesystemOverrides;
  schemaDirectories = lib.mapAttrs (
    appId: settings:
    let
      ref = applications.${appId}.primary;
      revision = revisions.${ref};
    in
    mkGSettingsSchemas {
      inherit appId ref settings;
      revision = if lib.isDerivation revision then revision else revision.path;
    }
  ) (lib.filterAttrs (_: settings: settings != { }) gsettings);
  # Nix-built directories exposed read-only to each app, keyed by the
  # environment variable that points the app at them.
  exposedDirectories = lib.zipAttrsWith (_: lib.mergeAttrsList) [
    (lib.mapAttrs (_: directory: { FLAKEPAK_NIX_FILES = directory; }) (
      lib.filterAttrs (_: directory: directory != null) fileDirectories
    ))
    (lib.mapAttrs (_: directory: { GSETTINGS_SCHEMA_DIR = directory; }) schemaDirectories)
  ];
  owners = {
    FLAKEPAK_NIX_FILES = "filesystemOverrides";
    GSETTINGS_SCHEMA_DIR = "gsettings";
  };
  exposedOverrides = lib.mapAttrs (
    appId: directories:
    let
      context = overrides.${appId}.Context or { };
      reserved =
        variable: groups:
        (groups.Environment or { }) ? ${variable}
        || builtins.elem variable (lib.toList (groups.Context.unset-environment or [ ]));
    in
    assert lib.all (
      variable:
      lib.assertMsg (
        !(reserved variable (overrides.${appId} or { }) || reserved variable (overrides.global or { }))
      ) "${appId}: ${variable} is reserved by ${owners.${variable}}"
    ) (builtins.attrNames directories);
    {
      Context.filesystems =
        lib.toList (context.filesystems or [ ])
        ++ map (directory: "${directory}:ro") (builtins.attrValues directories);
      Environment = lib.mapAttrs (_: toString) directories;
    }
  ) exposedDirectories;
  effectiveOverrides = lib.recursiveUpdate overrides exposedOverrides;
  names = builtins.attrNames effectiveOverrides;
  missing = lib.attrNames (
    removeAttrs (filesystemOverrides // unmaintainedExtensions // gsettings) (
      lib.attrNames applications
    )
  );
  # Extension content as its own store path, which installations link. Links
  # into the store would dangle inside the sandbox, so resolve them.
  extensionContent =
    id: source:
    runCommand "${id}-extension" { } ''
      cp -rL ${source} "$out"
    '';
  extensionEntries = lib.concatLists (
    lib.mapAttrsToList (
      appId: extensions:
      lib.mapAttrsToList (id: source: {
        inherit id;
        value = {
          source = "${extensionContent id source}";
          refs = [
            applications.${appId}.primary
            applications.${appId}.runtime
          ];
        };
      }) extensions
    ) unmaintainedExtensions
  );
  extensionIds = map (entry: entry.id) extensionEntries;
  extensionSources =
    assert lib.all (
      id:
      lib.assertMsg (
        builtins.match "[A-Za-z0-9_.-]+" id != null && id != "." && id != ".."
      ) "Invalid Flatpak extension ID: ${id}"
    ) extensionIds;
    assert lib.assertMsg (lib.allUnique extensionIds)
      "Unmaintained extensions must have distinct IDs across applications";
    builtins.listToAttrs (map (entry: lib.nameValuePair entry.id entry.value) extensionEntries);
  validName =
    name:
    name == "global" || builtins.match "[A-Za-z0-9_.-]+" name != null && name != "." && name != "..";
  mkOverride = lib.generators.toINI {
    mkKeyValue =
      key: value:
      let
        atom =
          value:
          let
            text = if builtins.isBool value then lib.boolToString value else toString value;
          in
          if lib.hasInfix "\n" text || lib.hasInfix "\r" text || lib.hasInfix ";" text then
            throw "Invalid Flatpak override value for ${key}"
          else
            text;
      in
      assert lib.assertMsg (builtins.match "[^=\n\r]+" key != null) "Invalid Flatpak override key";
      "${key}=${
        if builtins.isList value then lib.concatMapStrings (item: "${atom item};") value else atom value
      }";
  };
  serialize =
    name: groups:
    assert lib.assertMsg (lib.all (group: builtins.match "[A-Za-z0-9 ._-]+" group != null) (
      builtins.attrNames groups
    )) "Invalid section name in Flatpak override ${name}";
    mkOverride groups;
in
assert lib.assertMsg (
  builtins.isList languages && languages != [ ] && lib.all flakepakLib.validLanguage languages
) "Flakepak languages must be language codes such as \"de\", or \"*\" for every language";
assert lib.assertMsg (missing == [ ])
  "Flakepak filesystemOverrides, unmaintainedExtensions and gsettings require installed applications: ${lib.concatStringsSep ", " missing}";
assert lib.assertMsg (lib.all validName names) "Invalid Flatpak override filename";
lib.warnIf stripPayloadObjects
  "Flakepak: stripPayloadObjects has no effect; installations no longer contain OSTree payload objects"
  runCommand
  "flakepak-installation"
  {
    nativeBuildInputs = [
      flatpak
      ostree
      jq
      (python3.withPackages (ps: [ ps.pygobject3 ]))
    ];
    GI_TYPELIB_PATH = lib.makeSearchPath "lib/girepository-1.0" [
      flatpak
      ostree
      glib
      gobject-introspection
    ];
    stageExtensionsTool = ./stage_extensions.py;
    passAsFile = [
      "deployments"
      "applications"
      "overrides"
      "extensions"
    ];
    extensions = builtins.toJSON extensionSources;
    deployments = builtins.toJSON (lib.mapAttrs (_: deployment: "${deployment}") deployments);
    passthru = {
      applications = applicationPackages;
      inherit deployments;
    };
    applications = builtins.toJSON (
      lib.mapAttrs (_: app: { inherit (app) primary runtime; }) applications
    );
    overrides = builtins.toJSON (lib.mapAttrs serialize effectiveOverrides);
    hicolorTheme = "${hicolor-icon-theme}/share/icons/hicolor/index.theme";
  }
  ''
    bash ${./compose-installation.sh}
  ''
