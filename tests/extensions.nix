{
  pkgs,
  api,
  fixture,
}:
let
  id = "org.example.Extensible";
  ref = "app/${id}/x86_64/stable";
  point = "${id}.systemconfig";
  plugin = "${id}.Plugin.One";
  repo =
    pkgs.runCommand "flakepak-extension-point-fixture"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.ostree
        ];
      }
      ''
        export HOME="$TMPDIR"
        mkdir -p build/files/bin build/files/etc/extensible build/files/plugins build/export
        install -m755 ${fixture.fixtureCommand} build/files/bin/fixture
        cat > build/metadata <<'EOF'
        [Application]
        name=${id}
        runtime=${pkgs.lib.removePrefix "runtime/" fixture.runtime}
        sdk=${pkgs.lib.removePrefix "runtime/" fixture.runtime}
        command=fixture

        [Extension ${point}]
        directory=etc/extensible
        no-autodownload=true

        [Extension ${id}.Plugin]
        directory=plugins
        subdirectories=true
        versions=stable;test
        EOF
        ostree --repo="$out" init --mode=archive
        ostree --repo="$out" config set core.min-free-space-percent 0
        flatpak build-export --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$out" build stable
      '';
  content = pkgs.runCommand "flakepak-extension-content" { } ''
    mkdir -p "$out"
    echo managed > "$out/config.txt"
    ln -s ${pkgs.writeText "linked" "linked\n"} "$out/linked.txt"
  '';
  compose =
    extensions:
    api.mkFlatpakInstallation {
      unmaintainedExtensions.${id} = extensions;
      applications.${id} = {
        primary = ref;
        inherit (fixture) runtime;
      };
      revisions = {
        ${ref} = api.importOstreeRevision {
          inherit ref;
          sourceRepo = repo;
        };
        ${fixture.runtime} = fixture.revisions.${fixture.runtime};
      };
    };
  installation = compose {
    ${point} = content;
    ${plugin} = content;
  };
  undeclared = pkgs.testers.testBuildFailure (compose {
    "org.example.Undeclared.systemconfig" = content;
  });
in
pkgs.runCommand "flakepak-test-extensions" { nativeBuildInputs = [ pkgs.flatpak ]; } ''
  staged=${installation}/extension/${point}/x86_64/stable
  grep -Fx managed "$staged/config.txt"
  test ! -L "$staged/linked.txt"
  grep -Fx linked "$staged/linked.txt"
  grep -Fx managed ${installation}/extension/${plugin}/x86_64/stable/config.txt
  export HOME="$TMPDIR" FLATPAK_USER_DIR=${installation} XDG_RUNTIME_DIR="$TMPDIR/run"
  mkdir -m700 "$XDG_RUNTIME_DIR"
  flatpak info --user ${id}
  # Flatpak follows the installation's links and mounts the content.
  test -L "$staged"
  test "$(flatpak run --user --command=fixture ${id} read /app/etc/extensible/config.txt)" = managed
  test "$(flatpak run --user --command=fixture ${id} read /app/plugins/One/linked.txt)" = linked
  grep -F 'no extension point for org.example.Undeclared.systemconfig in ${ref} or ${fixture.runtime}' \
    ${undeclared}/testBuildFailure.log
  touch "$out"
''
