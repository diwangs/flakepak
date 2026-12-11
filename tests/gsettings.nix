{
  pkgs,
  api,
  fixture,
}:
let
  inherit (pkgs) lib;
  id = "org.example.Configurable";
  ref = "app/${id}/x86_64/stable";
  repo =
    pkgs.runCommand "flakepak-gsettings-fixture"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.glib.dev
          pkgs.ostree
        ];
      }
      ''
        export HOME="$TMPDIR"
        schemas=build/files/share/glib-2.0/schemas
        mkdir -p "$schemas" build/export
        cat > build/metadata <<'EOF'
        [Application]
        name=${id}
        runtime=${lib.removePrefix "runtime/" fixture.runtime}
        sdk=${lib.removePrefix "runtime/" fixture.runtime}
        EOF
        cat > "$schemas/${id}.gschema.xml" <<'EOF'
        <schemalist>
          <schema id="${id}" path="/org/example/Configurable/">
            <key name="greeting" type="s"><default>'hello'</default></key>
            <key name="count" type="u"><default>1</default></key>
            <key name="untouched" type="b"><default>true</default></key>
          </schema>
        </schemalist>
        EOF
        cat > "$schemas/00-vendor.gschema.override" <<'EOF'
        [${id}]
        greeting='vendor'
        count=2
        EOF
        glib-compile-schemas "$schemas"
        ostree --repo="$out" init --mode=archive
        ostree --repo="$out" config set core.min-free-space-percent 0
        flatpak build-export --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$out" build stable
      '';
  revision = api.importOstreeRevision {
    inherit ref;
    sourceRepo = repo;
  };
  installation = api.mkFlatpakInstallation {
    gsettings.${id}.${id} = {
      greeting = "it's managed";
      count = lib.gvariant.mkUint32 3;
    };
    applications.${id} = {
      primary = ref;
      inherit (fixture) runtime;
    };
    revisions = {
      ${ref} = revision;
      ${fixture.runtime} = fixture.revisions.${fixture.runtime};
    };
  };
  schemas =
    settings:
    pkgs.testers.testBuildFailure (
      api.mkGSettingsSchemas {
        appId = id;
        inherit ref revision settings;
      }
    );
  unknownKey = schemas { ${id}.missing = true; };
  illTyped = schemas { ${id}.count = "three"; };
  unknownSchema = schemas { "org.example.Other".greeting = "hello"; };
  noSchemas = pkgs.testers.testBuildFailure (
    api.mkGSettingsSchemas {
      appId = "org.example.TestApp";
      ref = fixture.app;
      revision = fixture.revisions.${fixture.app};
      settings.${id}.greeting = "hello";
    }
  );
in
pkgs.runCommand "flakepak-test-gsettings" { nativeBuildInputs = [ pkgs.glib.bin ]; } ''
  override=${installation}/overrides/${id}
  dir=$(sed -n 's/^GSETTINGS_SCHEMA_DIR=//p' "$override")
  test -n "$dir"
  grep -Fx "filesystems=$dir:ro;" "$override"
  export HOME="$TMPDIR" GSETTINGS_BACKEND=memory GSETTINGS_SCHEMA_DIR="$dir"
  test "$(gsettings get ${id} greeting)" = "\"it's managed\""
  test "$(gsettings get ${id} count)" = "uint32 3"
  test "$(gsettings get ${id} untouched)" = true
  grep -F 'No such key' ${unknownKey}/testBuildFailure.log
  grep -F 'count' ${illTyped}/testBuildFailure.log
  grep -F 'No such schema' ${unknownSchema}/testBuildFailure.log
  grep -F 'org.example.TestApp: the application ships no GSettings schemas' \
    ${noSchemas}/testBuildFailure.log
  touch "$out"
''
