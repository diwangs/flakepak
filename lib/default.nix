# Pure Flakepak functions. Nothing here depends on a package set; builders that
# produce derivations live in ../pkgs and are exposed through `mkLib pkgs`.
{ lib }:
let
  requests = import ./package-request.nix { inherit lib; };
  locks = import ./lock.nix { inherit lib requests; };
  refs = import ./refs.nix { inherit lib; };
  locales = import ./locales.nix { inherit lib; };
in
{
  # Systems with a tested Flathub architecture mapping.
  systems = [ "x86_64-linux" ];

  inherit (refs) flatpakArch revisionName deploymentName;
  parseRef = refs.parse;
  validAppId = requests.validId;
  checkedManifestSource = import ./manifest-source.nix { inherit lib; };
  flathubRemote = import ./flathub-remote.nix;
  projectLicense = import ./project-license.nix { inherit lib; };
  validExtraData = import ./extra-data.nix { inherit lib; };

  # Languages for Locale extensions, as Flatpak selects them.
  localeCategories = locales.categories;
  localeLanguage = locales.language;
  languagesFromLocales = locales.fromLocales;
  validLanguage = locales.valid;
  localeSubpaths = locales.subpaths;
  isLocaleRef = locales.isLocaleRef;

  normalizePackageRequest = requests.normalize;
  normalizePackageRequests = requests.normalizeAll;
  readFlatpakLock = locks.read;
  validateFlatpakLock = locks.validate;
  selectFlatpakLock = locks.select;
  mkFlatpakApplication =
    {
      id,
      request,
      lock,
      allowManifestFallback ? false,
    }:
    (locks.select {
      inherit lock allowManifestFallback;
      selected.${id} = requests.normalize request;
    }).applications.${id};
}
