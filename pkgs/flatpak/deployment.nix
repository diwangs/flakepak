# One locked ref deployed by Flatpak, as its own store path. An installation
# links it in, so every generation that deploys the same commit with the same
# subpaths shares it. Besides the revision, the subpaths, any extra-data
# payloads and the deployments those payloads are applied in, it depends on
# the Flatpak, OSTree and stdenv of the package set it is built with.
{
  lib,
  runCommand,
  flatpak,
  ostree,
  jq,
  python3,
  glib,
  gobject-introspection,
  flakepakLib,
}:
{
  ref,
  # Revision output with repo/ and revision.json.
  revision,
  commit ? null,
  contentChecksum ? null,
  # Subpaths such as "/de", or none for the whole ref.
  subpaths ? [ ],
  # Locked extra-data sources of the commit, and their fetched payloads.
  extraData ? [ ],
  extraDataPaths ? [ ],
  # Deployments, keyed by ref, of the runtimes an apply_extra step may run in.
  runtimes ? { },
  # Address the output by its content (needs Nix's experimental
  # ca-derivations feature), so that rebuilding it with other tools yields
  # the same store path when the deployed files are the same.
  contentAddressed ? false,
  # Store path name; by default <id>-<version>.deployment, as for revisions.
  name ? null,
}:
let
  parsed = flakepakLib.parseRef ref;
  hasExtraData = extraData != [ ];
in
assert lib.assertMsg (
  parsed != null
  && builtins.elem parsed.kind [
    "app"
    "runtime"
  ]
) "Invalid Flatpak ref: ${ref}";
assert lib.assertMsg (lib.all (
  subpath: builtins.match "/[A-Za-z0-9_.@-]+" subpath != null
) subpaths) "${ref}: invalid subpaths";
assert lib.assertMsg (flakepakLib.validExtraData extraData) "${ref}: invalid extra data";
assert lib.assertMsg (
  builtins.length extraData == builtins.length extraDataPaths
) "${ref}: every extra-data source needs a payload";
runCommand
  (
    if name != null then
      name
    else
      flakepakLib.deploymentName ref (lib.optionalAttrs (commit != null) { inherit commit; })
  )
  (
    {
      nativeBuildInputs = [
        flatpak
        ostree
        jq
      ]
      ++ lib.optional hasExtraData (python3.withPackages (ps: [ ps.pygobject3 ]));
      inherit ref revision;
      expectedCommit = if commit == null then "" else commit;
      expectedContentChecksum = if contentChecksum == null then "" else contentChecksum;
      subpaths = lib.concatStringsSep " " subpaths;
      runtimes = builtins.toJSON (lib.mapAttrs (_: deployment: "${deployment}") runtimes);
      passAsFile = [ "runtimes" ];
      passthru = { inherit ref subpaths; };
    }
    // lib.optionalAttrs contentAddressed {
      __contentAddressed = true;
      outputHashMode = "recursive";
      outputHashAlgo = "sha256";
    }
    // lib.optionalAttrs hasExtraData {
      extraDataTool = ../../updater/extra_data.py;
      revisions = builtins.toJSON {
        ${ref} = {
          path = "${revision}";
          inherit extraData;
          extraDataPaths = map toString extraDataPaths;
        };
      };
      passAsFile = [
        "runtimes"
        "revisions"
      ];
      GI_TYPELIB_PATH = lib.makeSearchPath "lib/girepository-1.0" [
        ostree
        glib
        gobject-introspection
      ];
    }
  )
  ''
    bash ${./deploy.sh}
  ''
