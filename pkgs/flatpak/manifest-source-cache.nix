{
  lib,
  stdenv,
  runCommand,
  python3,
  flatpak,
  git,
  cacert,
  flakepak-flatpak-builder,
  flakepak-manifest-git,
  flakepakLib,
}:
{
  recipe,
  appId,
  hash,
}:
let
  inherit (import ./manifest-environment.nix) environment check;
  arch = flakepakLib.flatpakArch stdenv.hostPlatform;
in
runCommand "flakepak-manifest-sources"
  {
    nativeBuildInputs = [
      (python3.withPackages (ps: [ ps.pyyaml ]))
      flakepak-flatpak-builder
      flatpak
      git
    ];
    inherit appId;
    inherit (recipe) manifest;
    src = flakepakLib.checkedManifestSource appId recipe;
    FLAKEPAK_BUILDER_CA = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    FLAKEPAK_PINNED_GIT = flakepak-manifest-git;
    GIT_SSL_CAINFO = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    outputHashMode = "recursive";
    outputHash = hash;
  }
  ''
    ${environment}
    ${check}
    mkdir -p "$out"
    flatpak-builder --arch=${arch} --default-branch=stable --user --download-only \
      --disable-rofiles-fuse --allow-missing-runtimes --state-dir="$TMPDIR/state" \
      "$TMPDIR/build" "$src/$manifest"
    for name in downloads git; do
      if [[ -d "$TMPDIR/state/$name" ]]; then
        cp -a "$TMPDIR/state/$name" "$out"
      fi
    done
    # Mirror configs do not need to reference a private build directory.
    find "$out" -name '*.lock' -delete
    "$FLAKEPAK_PINNED_GIT" normalize "$TMPDIR/state/pinned-git" "$out/git"
  ''
