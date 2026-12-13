# A manifest that declares sdk-extensions builds against the pinned extension,
# which flatpak-builder mounts from the build installation.
{
  pkgs,
  api,
  fixture,
}:
let
  appId = "org.example.SdkExtension";
  ref = "app/${appId}/x86_64/stable";
  recipe = {
    src = ./fixtures/manifest-sdk-extension;
    manifest = "${appId}.yml";
    treeHash = "sha256-Y90WinXt3y7SUImRZgvMTEw4Zdbw9mecrxpiPv7OS8M=";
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
    buildRevisions = pkgs.lib.genAttrs [
      fixture.runtime
      fixture.sdk
      fixture.sdkExtension
    ] fixture.importRef;
    expectedRefs = [ ref ];
  };
in
pkgs.runCommand "flakepak-test-manifest-sdk-extension" { nativeBuildInputs = [ pkgs.ostree ]; } ''
  test "$(ostree --repo=${build}/repo cat ${ref} /files/extension-output)" = extension-ok
  touch "$out"
''
