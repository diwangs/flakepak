{
  pkgs,
  mkLib,
  home-manager,
  nixpkgs,
}:
let
  api = mkLib pkgs;
  fixture = import ./fixtures { inherit pkgs api; };
  applications = {
    "org.example.TestApp" = {
      primary = fixture.app;
      inherit (fixture) runtime;
    };
    "org.example.OtherApp" = {
      primary = fixture.second;
      inherit (fixture) runtime;
    };
  };
  installation = api.mkFlatpakInstallation {
    inherit applications;
    inherit (fixture) revisions;
    overrides.global.Context.sockets = [
      "wayland"
      "!x11"
    ];
  };
  named =
    (nixpkgs.lib.nixosSystem {
      system = pkgs.stdenv.hostPlatform.system;
      modules = [
        ../modules/nixos.nix
        {
          system.stateVersion = "26.05";
          nixpkgs.overlays = [ fixture.overlay ];
          flakepak = {
            enable = true;
            lockFile = ./fixtures/flatpak.lock.json;
            packages = builtins.attrNames applications;
            installation.named.enable = true;
          };
        }
      ];
    }).config;
  namedExports = builtins.head (
    builtins.filter (
      package: (package.name or "") == "flakepak-named-exports"
    ) named.environment.systemPackages
  );
  namedRegistration = named.environment.etc."flatpak/installations.d/flakepak.conf".source;
  parent = fixture.revisions.${fixture.app};
  delta = api.importOstreeRevision {
    inherit parent;
    sourceRepo = fixture.repo;
    ref = fixture.second;
  };
in
{
  inherit installation;
  unit = import ./unit.nix {
    inherit
      pkgs
      api
      mkLib
      nixpkgs
      home-manager
      ;
  };
  manifest = import ./manifest.nix { inherit api fixture; };
  manifest-git = import ./manifest-git.nix { inherit pkgs api fixture; };
  manifest-sdk-extension = import ./manifest-sdk-extension.nix { inherit pkgs api fixture; };
  extra-data = import ./extra-data.nix { inherit pkgs api fixture; };
  extensions = import ./extensions.nix { inherit pkgs api fixture; };
  gsettings = import ./gsettings.nix { inherit pkgs api fixture; };
  locales = import ./locales.nix { inherit pkgs api fixture; };
  sharing = import ./sharing.nix {
    inherit
      pkgs
      api
      mkLib
      fixture
      ;
  };
  nixos-vm = import ./nixos-vm.nix {
    inherit
      pkgs
      fixture
      home-manager
      nixpkgs
      ;
  };
  inherit (fixture) repo;
  fixture-app = fixture.revisions.${fixture.app};
  fixture-other = fixture.revisions.${fixture.second};
  fixture-runtime = fixture.revisions.${fixture.runtime};
  ostree-parent =
    pkgs.runCommand "flakepak-test-ostree-parent"
      {
        nativeBuildInputs = [ pkgs.ostree ];
      }
      ''
        commit=$(ostree --repo="${delta}/repo" rev-parse "${fixture.second}")
        ostree --repo="${delta}/repo" cat "$commit" /files/bin/fixture > "$TMPDIR/delta-command"
        ostree --repo="${parent}/repo" cat "${fixture.app}" /files/bin/fixture > "$TMPDIR/parent-command"
        cmp "$TMPDIR/delta-command" "$TMPDIR/parent-command"
        test "$(find "${delta}/repo/objects" -name '*.filez' | wc -l)" -lt \
             "$(find "${fixture.revisions.${fixture.second}}/repo/objects" -name '*.filez' | wc -l)"
        touch "$out"
      '';
  integration =
    pkgs.runCommand "flakepak-test-installation"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.ostree
        ];
      }
      ''
        export HOME="$TMPDIR/home" FLATPAK_SYSTEM_DIR=${installation} FLATPAK_USER_DIR=${installation}
        mkdir -p "$HOME"
        for scope in user system; do
          # --all includes the Locale extension.
          test "$(flatpak list --"$scope" --all --columns=ref | wc -l)" -eq 5
          flatpak info --"$scope" "${fixture.app}"
          flatpak info --"$scope" "${fixture.second}"
          flatpak override --"$scope" --show | grep -Fx "sockets=wayland;!x11;"
        done
        test -e "${installation}/exports/share/applications/org.example.TestApp.desktop"
        touch "$out"
      '';
  named-installation =
    assert !(named.environment.variables ? FLATPAK_SYSTEM_DIR);
    assert !(named.systemd.services.flatpak-system-helper.environment ? FLATPAK_SYSTEM_DIR);
    assert
      !(builtins.elem "${named.system.build.flakepakInstallation}/exports" named.environment.profiles);
    pkgs.runCommand "flakepak-test-named-installation" { } ''
      grep -Fx '[Installation "flakepak"]' "${namedRegistration}"
      grep -Fx 'Path=${named.system.build.flakepakInstallation}' "${namedRegistration}"
      for app in org.example.TestApp org.example.OtherApp; do
        grep -E '^Exec=.*flatpak run --installation=flakepak ' "${namedExports}/share/applications/$app.desktop"
        grep -E '^exec .*flatpak run --installation=flakepak ' "${namedExports}/bin/$app"
        test -x "${namedExports}/bin/$app"
      done
      touch "$out"
    '';
  ostree-signed = pkgs.runCommand "flakepak-test-signed-ostree" {
    nativeBuildInputs = [
      pkgs.ostree
      pkgs.jq
      pkgs.gnupg
      pkgs.python3
    ];
    fetchRevision = ../pkgs/ostree/fetch-revision.sh;
    canonicalize = ../pkgs/ostree/canonicalize.sh;
  } "bash ${./ostree-signed.sh}";
  ostree =
    pkgs.runCommand "flakepak-test-ostree"
      {
        nativeBuildInputs = [
          pkgs.ostree
          pkgs.jq
          pkgs.diffutils
        ];
        revision = fixture.revisions.${fixture.app};
      }
      ''
        commit=$(ostree --repo="${fixture.repo}" rev-parse "${fixture.app}")
        test "$(ostree --repo="$revision/repo" refs)" = "${fixture.app}"
        test "$(ostree --repo="$revision/repo" rev-parse "${fixture.app}")" = "$commit"
        jq -e --arg commit "$commit" '.commit == $commit' "$revision/revision.json"
        ostree --repo="$revision/repo" fsck --verify-bindings

        bash ${../pkgs/ostree/canonicalize.sh} "${fixture.repo}" "${fixture.app}" "$commit" "$TMPDIR/first"
        bash ${../pkgs/ostree/canonicalize.sh} "${fixture.repo}" "${fixture.app}" "$commit" "$TMPDIR/second"
        diff -r "$TMPDIR/first" "$TMPDIR/second"
        diff -r "$TMPDIR/first" "$revision"
        if bash ${../pkgs/ostree/canonicalize.sh} "${fixture.repo}" "${fixture.app}" "$(printf %064d 1)" "$TMPDIR/wrong"; then
          exit 1
        fi
        if ostree --repo="${fixture.repo}" rev-parse "app/org.example.Missing/x86_64/stable"; then
          exit 1
        fi
        touch "$out"
      '';
  # Build scripts kept as standalone .sh files; .shellcheckrc holds the policy.
  shellcheck =
    let
      inherit (pkgs.lib) fileset;
      scripts = fileset.toSource {
        root = ../.;
        fileset = fileset.unions [
          ../.shellcheckrc
          (fileset.fileFilter (file: file.hasExt "sh") ../.)
        ];
      };
    in
    pkgs.runCommand "flakepak-test-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
      cd ${scripts}
      find . -name '*.sh' -print0 | xargs -0 shellcheck
      touch "$out"
    '';
  # Keep the JSON schema published for lock files in step with lib/lock.nix:
  # a real lock must satisfy both.
  lock-schema =
    let
      lockFile = ../examples/basic/flakepak.lock;
    in
    assert (api.readFlatpakLock lockFile) != null;
    pkgs.runCommand "flakepak-test-lock-schema" { nativeBuildInputs = [ pkgs.check-jsonschema ]; } ''
      check-jsonschema --schemafile ${../updater/lock-schema.json} ${lockFile}
      touch "$out"
    '';
}
