{
  lib,
  fetchFromGitHub,
  writeText,
}:
{
  appId,
  revision,
  hash,
  fetchSubmodules ? false,
}:
fetchFromGitHub (
  {
    owner = "flathub";
    repo = appId;
    rev = revision;
    inherit hash;
  }
  // lib.optionalAttrs fetchSubmodules {
    fetchSubmodules = true;
    gitConfigFile = writeText "flakepak-recipe-gitconfig" ''
      [protocol]
        allow = never
      [protocol "https"]
        allow = always
      [http]
        followRedirects = false
    '';
  }
)
