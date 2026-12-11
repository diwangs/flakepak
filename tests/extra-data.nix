{
  pkgs,
  api,
  fixture,
}:
let
  id = "org.example.ExtraData";
  ref = "app/${id}/x86_64/stable";
  runtimeId = "org.example.ExtraRuntime";
  runtimeRef = "runtime/${runtimeId}/x86_64/stable";
  content = "Flatpak extra data fixture\n";
  payload = pkgs.writeText "fixture.payload" content;
  source = {
    name = "fixture.payload";
    url = "https://example.invalid/fixture.payload";
    sha256 = builtins.hashString "sha256" content;
    downloadSize = builtins.stringLength content;
    installedSize = 0;
  };
  applyExtra = pkgs.runCommandCC "flakepak-fixture-apply-extra" { } ''
    cat > apply.c <<'C'
    #include <stdio.h>
    int main(void) { return rename("fixture.payload", "applied.txt") != 0; }
    C
    $CC -static -L${pkgs.glibc.static}/lib apply.c -o "$out"
  '';
  repo =
    pkgs.runCommand "flakepak-extra-data-fixture"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.ostree
        ];
      }
      ''
        export HOME="$TMPDIR"
        mkdir -p build/files/bin build/export
        install -m755 ${applyExtra} build/files/bin/apply_extra
        cat > build/metadata <<'EOF'
        [Application]
        name=${id}
        runtime=${pkgs.lib.removePrefix "runtime/" fixture.runtime}
        sdk=${pkgs.lib.removePrefix "runtime/" fixture.runtime}
        command=apply_extra

        [Extra Data]
        NoRuntime=true
        name=${source.name}
        uri=${source.url}
        checksum=${source.sha256}
        size=${toString source.downloadSize}
        EOF
        ostree --repo="$out" init --mode=archive
        ostree --repo="$out" config set core.min-free-space-percent 0
        flatpak build-export --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$out" build stable

        cp -r build runtime
        sed -i -e 's/^\[Application\]$/[Runtime]/' -e 's/^name=${id}$/name=${runtimeId}/' \
          -e '/^NoRuntime=true$/d' runtime/metadata
        flatpak build-export --runtime --files=files --arch=x86_64 \
          --timestamp=2024-01-01T00:00:00Z "$out" runtime stable
      '';
  revisionFor =
    ref:
    api.importOstreeRevision {
      inherit ref;
      sourceRepo = repo;
    };
  revision = revisionFor ref;
  compose =
    sources: provided:
    (api.mkFlatpakInstallation.override {
      fetchurl =
        args:
        assert args == { inherit (source) name url sha256; };
        provided;
    })
      {
        applications.${id} = {
          primary = ref;
          inherit (fixture) runtime;
        };
        revisions = {
          ${ref} = {
            path = toString revision;
            extraData = sources;
          };
          ${fixture.runtime} = fixture.revisions.${fixture.runtime};
          ${runtimeRef} = {
            path = toString (revisionFor runtimeRef);
            extraData = [ source ];
          };
        };
      };
  installation = compose [ source ] payload;
  # The app's own deployment verifies and applies its extra data.
  missing = pkgs.testers.testBuildFailure (compose [ ] payload).deployments.${ref};
  wrongHash =
    pkgs.testers.testBuildFailure
      (compose [ source ] (
        pkgs.writeText "wrong-extra-data" (pkgs.lib.replaceStrings [ "fixture" ] [ "failure" ] content)
      )).deployments.${ref};
in
pkgs.runCommand "flakepak-test-extra-data"
  {
    nativeBuildInputs = [ pkgs.jq ];
  }
  ''
    exported=${installation}/${ref}/active/files/extra
    cmp "$exported/applied.txt" ${payload}
    cmp ${installation}/${runtimeRef}/active/files/extra/applied.txt ${payload}
    test ! -e "$exported/${source.name}"
    test ! -e ${installation}/extra-data
    commit=$(jq -er .commit ${revision}/revision.json)
    detached="objects/''${commit:0:2}/''${commit:2}.commitmeta"
    if [[ -e ${revision}/repo/$detached ]]; then
      cmp "${revision}/repo/$detached" "${installation}/repo/$detached"
    else
      test ! -s "${installation}/repo/$detached"
    fi
    grep -F "extra data disagrees with the commit" ${missing}/testBuildFailure.log
    grep -F "Invalid checksum for extra data" ${wrongHash}/testBuildFailure.log
    touch "$out"
  ''
