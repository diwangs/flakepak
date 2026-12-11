# Opt-in end-to-end test of the manifest provider against Flathub. It needs
# network access and downloads the Freedesktop runtime and SDK (several GB),
# so it is an app rather than a flake check: nix run 'path:.?dir=tests#test-e2e-manifest'
# It also locks two opt-in Flathub extensions of the Freedesktop runtime.
{
  stdenv,
  path,
  writeShellApplication,
  writeText,
  coreutils,
  flatpak,
  jq,
  nix,
  update-flatpaks,
}:
let
  installationExpression = writeText "flakepak-e2e-installation.nix" ''
    { lockFile, src }:
    import ${./installation.nix} {
      nixpkgs = ${path};
      system = ${builtins.toJSON stdenv.hostPlatform.system};
      flakepakSrc = ${update-flatpaks.flakepakSrc};
      inherit lockFile src;
    }
  '';
in
writeShellApplication {
  name = "flakepak-test-e2e-manifest";
  runtimeInputs = [
    coreutils
    flatpak
    jq
    nix
    update-flatpaks
  ];
  text = ''
    work=$(mktemp -d -t flakepak-e2e.XXXXXX)
    if [[ -z ''${FLAKEPAK_E2E_KEEP:-} ]]; then
      trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
    else
      echo "Keeping $work"
    fi
    cp -r --no-preserve=mode ${./hello} "$work/hello"
    cd "$work"
    cat > requests.json <<'JSON'
    [{"appId": "org.gnu.Hello",
      "extensions": ["org.freedesktop.Platform.VAAPI.nvidia", "org.freedesktop.Platform.GStreamer.openmpt"],
      "source": {"provider": "manifest", "src": "hello", "manifest": "org.gnu.Hello.yml"}}]
    JSON

    echo "==> Locking org.gnu.Hello with update-flatpaks"
    update-flatpaks --requests requests.json --lock-file flakepak.lock

    echo "==> Checking the lock"
    jq -e '
      .applications["org.gnu.Hello"] as $app
      | .revisions[$app.primary] as $primary
      | $primary.provider == "manifest"
        and $primary.metadata.projectLicense == "GPL-3.0-or-later"
        and ($app.recipe.outputs | index($app.primary)) != null
        and ($app.runtime | startswith("runtime/org.freedesktop.Platform/"))
        and ($app.related | index("runtime/org.freedesktop.Platform.VAAPI.nvidia/x86_64/25.08")) != null
        and ($app.related | index("runtime/org.freedesktop.Platform.GStreamer.openmpt/x86_64/25.08")) != null
    ' flakepak.lock > /dev/null

    echo "==> Rebuilding the installation from the lock"
    installation=$(nix build --no-link --print-out-paths \
      --file ${installationExpression} \
      --argstr lockFile "$work/flakepak.lock" --argstr src "$work/hello")
    echo "$installation"

    echo "==> Running org.gnu.Hello"
    mkdir -p "$work/home"
    output=$(HOME="$work/home" FLATPAK_USER_DIR="$installation" flatpak run --user org.gnu.Hello)
    if [[ $output != "Hello, world!" ]]; then
      echo "Unexpected output: $output" >&2
      exit 1
    fi
    echo "==> Checking the opt-in extensions inside the sandbox"
    # The script expands inside the sandbox, not here.
    # shellcheck disable=SC2016
    HOME="$work/home" FLATPAK_USER_DIR="$installation" flatpak run --user --command=sh org.gnu.Hello -c '
      for directory in /usr/lib/x86_64-linux-gnu/dri/nvidia-vaapi-driver /usr/lib/extensions/gstreamer-1.0/openmpt; do
        [ -n "$(ls -A "$directory")" ] || { echo "missing extension at $directory" >&2; exit 1; }
      done
    '
    echo "PASS: $output, with both extensions mounted"
  '';
  meta.description = "End-to-end test: lock, rebuild, and run GNU Hello from a Flatpak manifest";
}
