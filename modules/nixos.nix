{
  config,
  lib,
  pkgs,
  options,
  ...
}:
let
  cfg = config.flakepak;
  installation = cfg.installation.package;
  named = cfg.installation.named.enable;
  namedExports = pkgs.runCommand "flakepak-named-exports" { } ''
    exports=${installation}/exports
    flatpak=${lib.getExe config.services.flatpak.package}
    mkdir -p "$out/bin" "$out/share/applications"
    if [[ -d "$exports/share/icons" ]]; then
      cp -rLs --no-preserve=mode "$exports/share/icons" "$out/share/icons"
      # The system profile gets the theme index from hicolor-icon-theme.
      rm -f "$out/share/icons/hicolor/index.theme"
    fi

    shopt -s nullglob
    for desktop in "$exports"/share/applications/*.desktop; do
      # Use the rewritten Exec line for desktop activation.
      sed -e "s|^Exec=flatpak run |Exec=$flatpak run --installation=flakepak |" \
        -e 's/^DBusActivatable=true$/DBusActivatable=false/' \
        "$desktop" > "$out/share/applications/''${desktop##*/}"
    done
    for command in "$exports"/bin/*; do
      target="$out/bin/''${command##*/}"
      sed "s|^exec flatpak run |exec $flatpak run --installation=flakepak |" "$command" > "$target"
      chmod +x "$target"
    done
  '';
  # Whether the Nix this configuration sets up allows content-addressed
  # derivations. The running Nix may differ until the configuration is active.
  contentAddressedNix =
    lib.elem "ca-derivations" config.nix.settings.experimental-features
    || lib.hasInfix "ca-derivations" config.nix.extraOptions;
  contentAddressedSet =
    options.flakepak.installation.contentAddressed.highestPrio < (lib.mkOptionDefault null).priority;
  scope = import ./scope.nix pkgs;
  canonicalLink = scope.flakepak-canonical-link;
  inherit (config) i18n;
  # Flatpak takes a system installation's languages from systemd-localed, whose
  # LANG and LC_* NixOS sets from defaultLocale and extraLocaleSettings. The
  # extra locales are those a user can switch to, like Flatpak's extra-languages.
  languages =
    if i18n.extraLocales == "all" then
      [ "*" ]
    else
      scope.flakepakLib.languagesFromLocales (
        [ i18n.defaultLocale ]
        ++ builtins.attrValues (
          lib.filterAttrs (
            name: _: builtins.elem name scope.flakepakLib.localeCategories
          ) i18n.extraLocaleSettings
        )
        ++ map (locale: builtins.head (lib.splitString "/" locale)) i18n.extraLocales
      );
in
{
  imports = [ ./common.nix ];
  options.flakepak.installation.named.enable =
    lib.mkEnableOption "a separate system installation named flakepak with exports in the NixOS system profile";

  config = lib.mkIf cfg.enable {
    flakepak.languages = lib.mkOptionDefault languages;
    warnings =
      lib.optional (contentAddressedNix && !contentAddressedSet)
        "Nix allows content-addressed derivations here. Set flakepak.installation.contentAddressed = true to keep the store paths of Flatpak deployments whose files do not change, or set it to false to silence this warning.";
    services.flatpak.enable = true;
    services.flatpak.package = lib.mkDefault scope.flatpak;
    xdg.portal.enable = lib.mkDefault true;
    environment = {
      variables.FLATPAK_SYSTEM_DIR = lib.mkIf (!named) (toString installation);
      profiles = lib.mkIf (!named) [ "${installation}/exports" ];
      etc."flatpak/installations.d/flakepak.conf" = lib.mkIf named {
        text = ''
          [Installation "flakepak"]
          Path=${installation}
          DisplayName=Flakepak
        '';
      };
      systemPackages = lib.mkIf named [
        namedExports
        pkgs.hicolor-icon-theme
      ];
      pathsToLink = lib.mkIf named [
        "/share/applications"
        "/share/icons"
      ];
    };
    systemd.services.flatpak-system-helper.environment.FLATPAK_SYSTEM_DIR = lib.mkIf (!named) (
      toString installation
    );
    assertions = [
      {
        # With nix.enable off, Nix is configured outside this module.
        assertion = !cfg.installation.contentAddressed || !config.nix.enable || contentAddressedNix;
        message = ''
          flakepak.installation.contentAddressed needs Nix's experimental ca-derivations feature.
          Add "ca-derivations" to nix.settings.experimental-features and switch to that
          configuration first; the Nix that builds this configuration must already have it.
        '';
      }
      {
        assertion = !(named && cfg.installation.canonicalLink.enable);
        message = "Flakepak's named installation and canonical link cannot be enabled together.";
      }
    ]
    ++ lib.optional (options ? home-manager.users) {
      assertion = lib.all (home: !(home.flakepak.enable or false)) (
        builtins.attrValues config.home-manager.users
      );
      message = "Flakepak system and embedded Home Manager user installations cannot be enabled together.";
    };
    system = {
      build.flakepakInstallation = installation;
      preSwitchChecks.flakepak = lib.mkIf cfg.installation.canonicalLink.enable ''
        ${lib.getExe canonicalLink} check ${installation} /var/lib/flatpak
      '';
      activationScripts.flakepak = lib.mkIf cfg.installation.canonicalLink.enable {
        deps = [ "var" ];
        text = "${lib.getExe canonicalLink} link ${installation} /var/lib/flatpak";
      };
    };
  };
}
