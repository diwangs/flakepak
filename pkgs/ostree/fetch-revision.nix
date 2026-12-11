{
  lib,
  stdenvNoCC,
  ostree,
  jq,
  gnupg,
  cacert,
}:
{
  url,
  remoteName,
  name ? "flakepak-revision",
  collectionId ? "",
  ref,
  commit,
  gpgKey,
  hash,
  expectedContentChecksum ? null,
}:
assert lib.assertMsg (lib.hasPrefix "https://" url) "OSTree remote must use HTTPS";
assert lib.assertMsg (
  builtins.match "[0-9a-f]{64}" commit != null
) "Invalid OSTree commit for ${ref}";
stdenvNoCC.mkDerivation {
  inherit name;
  nativeBuildInputs = [
    ostree
    jq
    gnupg
  ];
  dontUnpack = true;
  dontFixup = true;
  outputHashMode = "recursive";
  outputHash = hash;
  impureEnvVars = lib.fetchers.proxyImpureEnvVars;
  SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  inherit
    url
    remoteName
    collectionId
    ref
    commit
    gpgKey
    expectedContentChecksum
    ;
  caBundle = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  canonicalize = ./canonicalize.sh;
  buildCommand = "bash ${./fetch-revision.sh}";
}
