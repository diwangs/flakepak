# Flakepak builders and tools as a package scope. Every member is called with
# `callPackage`, so dependencies can be replaced with `.override` and the whole
# set with `overrideScope`. Use it through `flakepak.lib.mkLib pkgs` or the
# `flakepak.overlays.default` overlay (`pkgs.flakepak`).
{ lib, newScope }:
let
  # Keep the caller's Flatpak overrides, then add support for Flakepak's
  # shared checkouts. The regular checksum directory still takes precedence.
  baseFlatpak = (newScope { }) ({ flatpak }: flatpak) { };
in
lib.makeScope newScope (
  self:
  let
    inherit (self) callPackage;
  in
  {
    flakepakLib = import ../lib { inherit lib; };

    # The spawn portal requests exact commits. Resolve those through the
    # same intermediate .deployment link as active, keeping the checkout and
    # files directories real so Flatpak's no-symlink checks remain intact.
    flatpak = baseFlatpak.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
          substituteInPlace common/flatpak-dir.c --replace-fail \
            'deploy_dir = g_file_get_child (deploy_base, checksum);' \
            'deploy_dir = g_file_get_child (deploy_base, checksum);
        if (!g_file_query_exists (deploy_dir, cancellable))
          {
            g_autoptr(GFile) shared_base = g_file_get_child (deploy_base, ".deployment");
            g_clear_object (&deploy_dir);
            deploy_dir = g_file_get_child (shared_base, checksum);
          }'
      '';
    });

    # OSTree revisions as store paths.
    fetchOstreeRevision = callPackage ./ostree/fetch-revision.nix { };
    importOstreeRevision = callPackage ./ostree/import-revision.nix { };

    # Flathub binaries.
    fetchFlathubRevision = callPackage ./flatpak/fetch-flathub-revision.nix { };
    withApplicationMetadata = callPackage ./flatpak/application-metadata.nix { };
    mkFlathubRevision = callPackage ./flatpak/flathub-revision.nix { };

    # Manifest (fallback) builds.
    flakepak-flatpak-builder = callPackage ./flatpak/flatpak-builder.nix { };
    flakepak-manifest-git = callPackage ./flatpak/manifest-git.nix { };
    fetchFlathubManifestRecipe = callPackage ./flatpak/manifest-recipe.nix { };
    mkManifestSourceCache = callPackage ./flatpak/manifest-source-cache.nix { };
    mkManifestBuildRepository = callPackage ./flatpak/manifest-build-repository.nix { };

    # Installations.
    mkApplicationFiles = callPackage ./flatpak/application-files.nix { };
    mkGSettingsSchemas = callPackage ./flatpak/gsettings-schemas.nix { };
    mkFlatpakDeployment = callPackage ./flatpak/deployment.nix { };
    mkFlatpakInstallation = callPackage ./flatpak/compose-installation.nix { };
    mkLockedInstallation = callPackage ./flatpak/locked-installation.nix { };

    # Content for app extension points.
    mkFirefoxSystemConfig = callPackage ./extension-helper/firefox-system-config { };

    # Tools.
    flakepak-canonical-link = callPackage ./canonical-link { };
    flakepak-inspect = callPackage ./inspect.nix { };
    update-flatpaks = callPackage ../updater/package.nix { };
    update-locks = callPackage ./update-locks.nix { };
  }
)
