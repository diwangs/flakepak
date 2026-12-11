{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.flakepak;
  scope = import ./scope.nix pkgs;
  inherit (scope) flakepakLib;
  nullableString = types.nullOr types.str;
  recipe = types.submodule {
    options = {
      src = mkOption {
        type = types.path;
        description = "Root of the Flatpak manifest source tree.";
      };
      manifest = mkOption {
        type = types.str;
        description = "Manifest path relative to {option}`src`.";
        example = "org.example.App.yml";
      };
    };
  };
  package = types.submodule {
    options = {
      appId = mkOption {
        type = types.str;
        description = "Flatpak application ID.";
        example = "org.gnome.Calculator";
      };
      branch = mkOption {
        type = types.str;
        default = "stable";
        description = "Application branch. Only `stable` is supported.";
      };
      pin = {
        commit = mkOption {
          type = nullableString;
          default = null;
          description = "Exact OSTree commit to lock, as a 64-character hexadecimal checksum.";
        };
        version = mkOption {
          type = nullableString;
          default = null;
          description = "Exact application version to lock.";
        };
      };
      extensions = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "org.freedesktop.Platform.GStreamer.openmpt" ];
        description = ''
          Opt-in extensions published on Flathub, such as plugins or codecs, locked
          and installed with the application. Each must fill an extension point
          declared by the application or its runtime. Run `update-flatpaks` after
          changing this list.
        '';
      };
      unmaintainedExtensions = mkOption {
        type = types.attrsOf types.path;
        default = { };
        example = lib.literalExpression ''
          {
            "org.mozilla.firefox.systemconfig" = ./firefox-systemconfig;
          }
        '';
        description = ''
          Unmaintained Flatpak extensions with content of your own: directories
          keyed by extension ID. Each fills an extension point that the application or
          its runtime declares: an exact `no-autodownload` point, or a
          `subdirectories` point whose ID is a prefix. Flatpak mounts it at the
          point's directory. They are not part of the lock.
        '';
      };
      gsettings = mkOption {
        type = types.attrsOf (types.attrsOf types.anything);
        default = { };
        example = lib.literalExpression ''
          {
            "org.gnome.calculator" = {
              button-mode = "advanced";
              accuracy = 12;
            };
          }
        '';
        description = ''
          GSettings defaults for the application's own schemas, keyed by schema
          ID and key. Values are converted with `lib.gvariant.mkValue`; use the
          `lib.gvariant` constructors for other types. The app's schemas are
          compiled with these defaults and exposed to it through
          `GSETTINGS_SCHEMA_DIR`, so unknown keys or ill-typed values fail the
          build. Values the user has changed in the app still take precedence.
        '';
      };
      source = {
        provider = mkOption {
          type = types.enum [
            "flathub"
            "manifest"
          ];
          default = "flathub";
          description = "Install Flathub's binary, or build the application from a manifest.";
        };
        src = mkOption {
          type = types.nullOr types.path;
          default = null;
          description = "Manifest source tree for the `manifest` provider.";
        };
        manifest = mkOption {
          type = nullableString;
          default = null;
          description = "Manifest path relative to {option}`source.src` for the `manifest` provider.";
        };
        fallback = mkOption {
          type = types.nullOr recipe;
          default = null;
          description = "Manifest recipe used when a Flathub binary is unavailable.";
        };
      };
    };
  };
  filesystemOverrides = types.submodule (
    { config, name, ... }:
    {
      options = {
        files = mkOption {
          type = types.attrsOf (types.either types.path types.package);
          default = { };
          description = "Package files exposed read-only inside this Flatpak, keyed by relative destination.";
        };
        filesDirectory = mkOption {
          type = types.nullOr types.package;
          readOnly = true;
          default = scope.mkApplicationFiles {
            appId = name;
            inherit (config) files;
          };
          defaultText = lib.literalMD "a directory built from {option}`files`";
          description = "Directory containing the selected files, also available as FLAKEPAK_NIX_FILES inside the app.";
        };
      };
    }
  );
in
{
  options.flakepak = {
    enable = lib.mkEnableOption "declarative Flatpak installation";
    lockFile = mkOption {
      type = types.path;
      example = lib.literalExpression "./flakepak.lock";
      description = ''
        Path to the Flatpak lock for the selected applications, usually
        `./flakepak.lock` next to your flake. Generate and update it by
        running `update-flatpaks` from your configuration directory.
      '';
    };
    packages = mkOption {
      type = types.listOf (types.coercedTo types.str (appId: { inherit appId; }) package);
      default = [ ];
      description = "Flatpak application IDs and structured package requests.";
    };
    overrides = mkOption {
      type = types.attrsOf (types.attrsOf (types.attrsOf types.anything));
      default = { };
      description = "Flatpak override files keyed by application ID or global.";
    };
    filesystemOverrides = mkOption {
      type = types.attrsOf filesystemOverrides;
      default = { };
      description = "Nix-built files exposed read-only to an app through a Flatpak filesystem override, keyed by installed Flatpak application ID.";
    };
    languages = mkOption {
      type = types.nonEmptyListOf (types.strMatching "[a-z]{2,}|C|POSIX|\\*|\\*all\\*");
      example = [
        "de"
        "en"
      ];
      defaultText = lib.literalMD ''
        On NixOS, the languages of {option}`i18n.defaultLocale`,
        {option}`i18n.extraLocaleSettings` and {option}`i18n.extraLocales`.
        With Home Manager, the languages of {option}`home.language`, plus
        `en` when {option}`home.language.base` is unset. `[ "*" ]` when
        these name no language, for example with only the `C` locale.
      '';
      description = ''
        Languages to deploy from Locale extensions such as
        `org.gnome.Platform.Locale`, like Flatpak's `languages` setting:
        language codes without territory, codeset or modifier (`de` covers
        `de_AT.UTF-8`), or `[ "*" ]` for every language. Changing this
        list does not require running `update-flatpaks`.
      '';
    };
    allowManifestFallback = lib.mkEnableOption "locks whose Flathub apps were transitioned to a manifest build (see `update-flatpaks --provider manifest`)";
    installation = {
      canonicalLink.enable = lib.mkEnableOption "an activation-managed symlink at the canonical Flatpak installation path";
      contentAddressed = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether to build each app's and runtime's deployment as a
          content-addressed derivation. A Nixpkgs update that changes Flatpak,
          OSTree or the standard environment still deploys every ref again,
          but deployments whose files did not change keep their store paths
          instead of adding a copy. Needs Nix's experimental `ca-derivations`
          feature in the Nix that evaluates and builds the configuration:
          enable the feature and switch to it before enabling this option.
          Anything that depends on the installation, such as the system
          itself, then only gets its store path once the deployments are
          built.
        '';
      };
      stripPayloadObjects = mkOption {
        type = types.bool;
        default = false;
        visible = false;
        description = "Has no effect: installations no longer contain OSTree payload objects.";
      };
      package = mkOption {
        type = types.package;
        readOnly = true;
        internal = true;
        description = "The composed read-only Flatpak installation.";
      };
    };
    normalizedRequests = mkOption {
      type = types.raw;
      readOnly = true;
      internal = true;
      description = "Validated package requests keyed by application ID, read by the updater.";
    };
  };

  config = lib.mkIf cfg.enable {
    warnings =
      lib.optional cfg.installation.stripPayloadObjects "flakepak.installation.stripPayloadObjects has no effect and can be removed: installations no longer contain OSTree payload objects."
      ++ lib.concatLists (
        lib.mapAttrsToList (
          id: package:
          lib.optional (!(package.meta ? license)) (
            if !(package.passthru ? projectLicense) then
              "Flakepak: ${id} has no recorded project license. Run update-flatpaks ${id} to refresh its license metadata."
            else if package.passthru.projectLicense == null then
              "Flakepak: ${id} does not declare a project license in its locked revision."
            else
              "Flakepak: ${id} has an unrecognized project license ${builtins.toJSON package.passthru.projectLicense}."
          )
        ) cfg.installation.package.passthru.applications
      );
    assertions = [
      {
        assertion = lib.elem pkgs.stdenv.hostPlatform.system flakepakLib.systems;
        message = "Flakepak currently supports ${lib.concatStringsSep ", " flakepakLib.systems}.";
      }
    ];
    flakepak = {
      normalizedRequests = flakepakLib.normalizePackageRequests cfg.packages;
      installation.package = scope.mkLockedInstallation {
        inherit (cfg) allowManifestFallback overrides languages;
        inherit (cfg.installation) contentAddressed;
        filesystemOverrides = lib.mapAttrs (_: override: {
          inherit (override) files;
        }) cfg.filesystemOverrides;
        unmaintainedExtensions = builtins.listToAttrs (
          map (package: {
            name = package.appId;
            value = package.unmaintainedExtensions;
          }) (lib.filter (package: package.unmaintainedExtensions != { }) cfg.packages)
        );
        gsettings = builtins.listToAttrs (
          map (package: {
            name = package.appId;
            value = package.gsettings;
          }) (lib.filter (package: package.gsettings != { }) cfg.packages)
        );
        requests = cfg.normalizedRequests;
        lock = flakepakLib.readFlatpakLock cfg.lockFile;
      };
    };
  };
}
