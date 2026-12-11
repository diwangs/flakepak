{
  pkgs,
  fixture,
  home-manager,
  nixpkgs,
}:
let
  inherit (pkgs) lib;
  app = "org.example.TestApp";
  other = "org.example.OtherApp";
  # Its Locale extension has de and fr directories.
  translated = "org.example.Translated";
  firstFile = pkgs.writeText "flakepak-first" "first generation\n";
  secondFile = pkgs.writeText "flakepak-second" "second generation\n";
  shareFile = file: {
    filesystemOverrides.${app}.files."examples/input.txt" = file;
  };
  fixtureFiles = { config, ... }: {
    flakepak.overrides.${app}.Environment.FIXTURE_FILE = "${
      config.flakepak.filesystemOverrides.${app}.filesDirectory
    }/examples/input.txt";
  };
  fixtureOptions = {
    enable = true;
    lockFile = ./fixtures/flatpak.lock.json;
    packages = [
      app
      other
      translated
    ];
    overrides.global.Context.sockets = [
      "wayland"
      "!x11"
    ];
  };
  home =
    packages: canonicalLink:
    home-manager.lib.homeManagerConfiguration {
      pkgs = pkgs.extend fixture.overlay;
      modules = [
        ../modules/home-manager.nix
        fixtureFiles
        {
          home = {
            username = "tester";
            homeDirectory = "/home/tester";
            stateVersion = "26.05";
            # Selects the fr directory of Locale extensions.
            language.base = "fr_FR.UTF-8";
          };
          flakepak =
            fixtureOptions
            // shareFile (if canonicalLink then secondFile else firstFile)
            // {
              inherit packages;
              installation.canonicalLink.enable = canonicalLink;
            };
        }
      ];
    };
  userFirst = home [ app other translated ] false;
  userSecond = home [ app ] true;
in
nixpkgs.lib.nixos.runTest {
  name = "flakepak";
  hostPkgs = pkgs;
  requiredFeatures.kvm = false;
  globalTimeout = 900;
  defaults = {
    users.users.tester = {
      isNormalUser = true;
      uid = 1000;
      linger = true;
    };
    virtualisation.writableStore = true;
    virtualisation.memorySize = 1536;
    xdg.portal = {
      enable = true;
      extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
      config.common.default = "gtk";
    };
  };
  nodes.systemScope = {
    nixpkgs.overlays = [ fixture.overlay ];
    imports = [
      ../modules/nixos.nix
      fixtureFiles
    ];
    flakepak = fixtureOptions // shareFile (lib.mkDefault firstFile);
    # Selects the de directory of Locale extensions, besides en from the default locale.
    i18n.extraLocales = [ "de_DE.UTF-8/UTF-8" ];
    specialisation.second.configuration.flakepak = shareFile secondFile // {
      packages = lib.mkForce [ app ];
      installation.canonicalLink.enable = true;
    };
  };
  nodes.userScope = {
    environment.systemPackages = [ pkgs.flatpak ];
    system.extraDependencies = [
      userFirst.activationPackage
      userSecond.activationPackage
    ];
  };
  testScript = ''
    import shlex

    start_all()

    def as_user(machine, command):
        return machine.succeed("runuser -l tester -c " + shlex.quote(
            "export XDG_RUNTIME_DIR=/run/user/1000; "
            "export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus; " + command
        ))

    def test_scope(machine, scope, app_id, env):
        data = f".var/app/{app_id}/data/flakepak-test"
        variable = "FLATPAK_SYSTEM_DIR" if scope == "system" else "FLATPAK_USER_DIR"
        as_user(machine, env + f"""
            set -e
            test -n "${"$"}{variable}"
            test ! -w "${"$"}{variable}"
            flatpak list --{scope} --columns=application | grep -Fx {app_id}
            flatpak info --{scope} {app_id}
            flatpak run --{scope} {app_id}
            # Match the spawn portal's exact app/runtime selection.
            app_commit=$(flatpak info --{scope} --show-commit {app_id})
            runtime=$(flatpak info --{scope} --show-runtime {app_id})
            runtime_commit=$(flatpak info --{scope} --show-commit "runtime/$runtime")
            flatpak run --{scope} --commit="$app_commit" --runtime-commit="$runtime_commit" {app_id}
            grep -Fx 'flakepak fixture launched' {data}
        """)

    def test_languages(machine, scope, env, deployed, greeting):
        variable = "FLATPAK_SYSTEM_DIR" if scope == "system" else "FLATPAK_USER_DIR"
        files = f'"${"$"}{variable}/runtime/${translated}.Locale/x86_64/stable/active/files"'
        assert as_user(machine, env + f"ls {files}").split() == [deployed]
        run = f"flatpak run --{scope} ${translated}"
        selected = as_user(machine, env + f"LANG={deployed}_XX.UTF-8 {run}").strip()
        assert selected == greeting, selected
        missing = "fr" if deployed == "de" else "de"
        fallback = as_user(machine, env + f"LANG={missing}_XX.UTF-8 {run}").strip()
        assert fallback == "Hello", fallback

    def test_files(machine, scope, text, env, isolated=False):
        run = f"flatpak run --{scope}"
        configured = as_user(machine, env + f"flatpak override --{scope} --show ${app}")
        directory = next(line.split("=", 1)[1] for line in configured.splitlines()
                         if line.startswith("FLAKEPAK_NIX_FILES="))
        assert f"{directory}:ro;" in configured, configured
        assert as_user(machine, env + f"{run} ${app} read").strip() == text
        if isolated:
            path = shlex.quote(directory + "/examples/input.txt")
            as_user(machine, env + f"{run} ${other} read {path}; test \"$?\" = 2")

    systemScope.wait_for_unit("user@1000.service")
    userScope.wait_for_unit("user@1000.service")

    with subtest("Read-only NixOS installation"):
        as_user(systemScope, 'case ":$XDG_DATA_DIRS:" in *"$FLATPAK_SYSTEM_DIR/exports/share"*) ;; *) exit 1;; esac')
        as_user(systemScope, 'test -f "$FLATPAK_SYSTEM_DIR/exports/share/applications/${app}.desktop"')
        test_scope(systemScope, "system", "${app}", "")
        test_files(systemScope, "system", "first generation", "", isolated=True)

    with subtest("NixOS Locale extensions deploy the system languages"):
        test_languages(systemScope, "system", "", "de", "Hallo")

    with subtest("NixOS switch, canonical path, and rollback"):
        base = systemScope.succeed("readlink -f /run/current-system").strip()
        second = systemScope.succeed(f"readlink -f {base}/specialisation/second").strip()
        profile = "/nix/var/nix/profiles/flakepak-test"
        systemScope.succeed(f"nix-env -p {profile} --set {base}")
        systemScope.succeed(f"nix-env -p {profile} --set {second}")
        systemScope.succeed("mkdir -p /var/lib/flatpak; touch /var/lib/flatpak/keep")
        systemScope.fail(f"{profile}/bin/switch-to-configuration test")
        systemScope.succeed("test -f /var/lib/flatpak/keep; rm /var/lib/flatpak/keep; rmdir /var/lib/flatpak")
        systemScope.succeed(f"{profile}/bin/switch-to-configuration test")
        systemScope.succeed("test -L /var/lib/flatpak")
        test_scope(systemScope, "system", "${app}", "")
        test_files(systemScope, "system", "second generation", "")
        as_user(systemScope, 'if flatpak info --system ${other}; then exit 1; fi')
        systemScope.succeed(f"nix-env -p {profile} --rollback")
        systemScope.succeed(f"{profile}/bin/switch-to-configuration test")
        test_scope(systemScope, "system", "${app}", "")
        test_files(systemScope, "system", "first generation", "", isolated=True)

    with subtest("Standalone Home Manager activation, switch, and rollback"):
        first = "${userFirst.activationPackage}"
        second = "${userSecond.activationPackage}"
        env = '. "$HOME/.nix-profile/etc/profile.d/hm-session-vars.sh"; '
        as_user(userScope, f"{first}/activate")
        as_user(userScope, 'test ! -e "$HOME/.local/share/flatpak"')
        test_scope(userScope, "user", "${app}", env)
        test_files(userScope, "user", "first generation", env, isolated=True)
        test_languages(userScope, "user", env, "fr", "Bonjour")
        assert as_user(userScope, env + "flatpak run --user ${translated}").strip() == "Bonjour"
        as_user(userScope, env + 'case ":$XDG_DATA_DIRS:" in *"$FLATPAK_USER_DIR/exports/share"*) ;; *) exit 1;; esac')
        as_user(userScope, env + 'case ":$PATH:" in *"$FLATPAK_USER_DIR/exports/bin"*) ;; *) exit 1;; esac')
        as_user(userScope, 'mkdir -p "$HOME/.local/share/flatpak"; touch "$HOME/.local/share/flatpak/keep"')
        as_user(userScope, f'if {second}/activate; then exit 1; fi; test -f "$HOME/.local/share/flatpak/keep"')
        as_user(userScope, 'rm "$HOME/.local/share/flatpak/keep"; rmdir "$HOME/.local/share/flatpak"')
        as_user(userScope, f"{second}/activate")
        as_user(userScope, env + 'test "$(readlink "$HOME/.local/share/flatpak")" = "$FLATPAK_USER_DIR"')
        test_scope(userScope, "user", "${app}", env)
        test_files(userScope, "user", "second generation", env)
        as_user(userScope, f"{first}/activate")
        test_scope(userScope, "user", "${app}", env)
        test_files(userScope, "user", "first generation", env, isolated=True)
  '';
}
