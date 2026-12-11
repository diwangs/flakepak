{
  lib,
  stdenv,
  runCommand,
  writeShellScriptBin,
  python3,
  flatpak,
  appstream,
  ostree,
  git,
  jq,
  flakepak-flatpak-builder,
  flakepak-manifest-git,
  flakepakLib,
  mkFlatpakInstallation,
}:
{
  recipe,
  appId,
  sources,
  buildRevisions,
  expectedRefs,
}:
let
  inherit (import ./manifest-environment.nix) environment check;
  arch = flakepakLib.flatpakArch stdenv.hostPlatform;
  installation = mkFlatpakInstallation {
    revisions = buildRevisions;
    applications = { };
  };
  exportFlatpak = writeShellScriptBin "flatpak" ''
    if [[ $1 == build-export ]]; then
      shift
      exec ${lib.getExe flatpak} build-export --timestamp=1970-01-01T00:00:01Z "$@"
    fi
    exec ${lib.getExe flatpak} "$@"
  '';
in
runCommand "flakepak-manifest-build"
  {
    nativeBuildInputs = [
      exportFlatpak
      (python3.withPackages (ps: [ ps.pyyaml ]))
      flakepak-flatpak-builder
      appstream
      ostree
      git
      jq
    ];
    inherit appId sources installation;
    FLAKEPAK_PINNED_GIT = flakepak-manifest-git;
    FLAKEPAK_GIT_OFFLINE = "1";
    inherit (recipe) manifest;
    src = flakepakLib.checkedManifestSource appId recipe;
    expected =
      if expectedRefs == null then
        null
      else
        lib.concatStringsSep "\n" (lib.sort builtins.lessThan expectedRefs);
  }
  ''
    ${environment}
    ${check}
    mkdir -p "$out" "$TMPDIR/state"
    cp -a "$installation" "$FLATPAK_USER_DIR"
    chmod -R u+w "$FLATPAK_USER_DIR"
    cp -a "$sources/." "$TMPDIR/state/"
    chmod -R u+w "$TMPDIR/state"
    ostree --repo="$out/repo" init --mode=archive
    ostree --repo="$out/repo" config set core.min-free-space-percent 0
    flatpak-builder --user --arch=${arch} --default-branch=stable --sandbox \
      --disable-download --disable-rofiles-fuse --override-source-date-epoch=1 \
      --state-dir="$TMPDIR/state" --repo="$out/repo" "$TMPDIR/build" "$src/$manifest"
    actual=$(ostree --repo="$out/repo" refs | awk '/^(app|runtime)\//' | sort)
    if [[ -n ${"$"}{expected+x} && "$actual" != "$expected" ]]; then
      printf 'Manifest %s expected refs:\n%s\nProduced refs:\n%s\n' "$appId" "$expected" "$actual" >&2
      exit 1
    fi
    jq -nS --arg appId "$appId" --arg manifest "$manifest" \
      --arg builder "$(flatpak-builder --version)" --arg flatpak "$(flatpak --version)" \
      '{ $appId, $manifest, $builder, $flatpak }' > "$out/build.json"
  ''
