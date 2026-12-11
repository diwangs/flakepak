{
  pkgs,
  api,
  fixture,
}:
let
  installation = api.mkFlatpakInstallation {
    applications = { };
    revisions = {
      "${fixture.runtime}" = fixture.revisions."${fixture.runtime}";
    };
  };
in
pkgs.runCommand "flakepak-test-manifest-git"
  {
    nativeBuildInputs = [
      api.flakepak-flatpak-builder
      pkgs.flatpak
      pkgs.git
      pkgs.openssl
      pkgs.python3
    ];
    FLAKEPAK_PINNED_GIT = api.flakepak-manifest-git;
    FLAKEPAK_TEST_NIX = pkgs.lib.getExe pkgs.nix;
  }
  ''
    export HOME="$TMPDIR/home"
    export XDG_CACHE_HOME="$HOME/cache" XDG_CONFIG_HOME="$HOME/config" XDG_DATA_HOME="$HOME/data"
    export XDG_RUNTIME_DIR="$HOME/run" FLATPAK_USER_DIR="$HOME/flatpak" FLATPAK_SYSTEM_DIR="$HOME/system"
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    cp -a ${installation} "$FLATPAK_USER_DIR"
    chmod -R u+w "$FLATPAK_USER_DIR"
    python ${./manifest_git.py}
    touch "$out"
  ''
