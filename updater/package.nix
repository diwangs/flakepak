{
  lib,
  stdenv,
  path,
  runCommand,
  writeText,
  python3Packages,
  gobject-introspection,
  wrapGAppsNoGuiHook,
  cacert,
  flatpak,
  flatpak-builder,
  glib,
  gnupg,
  jq,
  nix,
  ostree,
  flakepakLib,
}:
let
  inherit (lib) fileset;
  inherit (lib.importTOML ./pyproject.toml) project;
  noBytecode = files: fileset.difference files (fileset.fileFilter (file: file.hasExt "pyc") ../.);
  remote = flakepakLib.flathubRemote;
  # Library sources evaluated by the manifest expression at update time.
  flakepakSrc = fileset.toSource {
    root = ../.;
    fileset = noBytecode (
      fileset.unions [
        ../lib
        ../pkgs
        ./.
      ]
    );
  };
  manifestExpression = writeText "flakepak-manifest-expression.nix" ''
    { dataFile }:
    import ${flakepakSrc}/updater/manifest-expression.nix {
      nixpkgs = ${path};
      system = ${builtins.toJSON stdenv.hostPlatform.system};
      flakepakSrc = ${flakepakSrc};
      inherit dataFile;
    }
  '';
  assets =
    runCommand "flakepak-updater-assets"
      {
        metadata = builtins.toJSON remote.metadata;
      }
      ''
        mkdir -p "$out"
        cp ${remote.gpgKey} "$out/flathub.gpg"
        cp ${../pkgs/ostree/canonicalize.sh} "$out/canonicalize.sh"
        cp ${../pkgs/ostree/fetch-revision.sh} "$out/fetch-revision.sh"
        cp ${../pkgs/flatpak/manifest_policy.py} "$out/manifest_policy.py"
        printf '%s\n' "$metadata" > "$out/remote.json"
      '';
in
python3Packages.buildPythonApplication {
  pname = project.name;
  inherit (project) version;
  pyproject = true;

  src = fileset.toSource {
    root = ./.;
    fileset = noBytecode (
      fileset.unions [
        ./pyproject.toml
        ./flakepak_update.py
        ./extra_data.py
        ./tests
      ]
    );
  };

  build-system = [ python3Packages.setuptools ];
  dependencies = with python3Packages; [
    pygobject3
    pyyaml
  ];

  nativeBuildInputs = [
    gobject-introspection
    wrapGAppsNoGuiHook
  ];
  buildInputs = [
    flatpak
    glib
    ostree
  ];

  dontWrapGApps = true;
  makeWrapperArgs = [
    "--set"
    "FLAKEPAK_ARCH"
    (flakepakLib.flatpakArch stdenv.hostPlatform)
    "--set"
    "FLAKEPAK_ASSETS"
    "${assets}"
    "--set"
    "FLAKEPAK_MANIFEST_EXPRESSION"
    "${manifestExpression}"
    "--set"
    "FLAKEPAK_BUILDER"
    (lib.getExe flatpak-builder)
    "--set"
    "FLAKEPAK_CA"
    "${cacert}/etc/ssl/certs/ca-bundle.crt"
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      flatpak
      gnupg
      jq
      nix
      ostree
    ])
    # The manifest policy runs as a separate interpreter process.
    "--prefix"
    "PYTHONPATH"
    ":"
    (python3Packages.makePythonPath [ python3Packages.pyyaml ])
  ];
  preFixup = ''
    makeWrapperArgs+=("''${gappsWrapperArgs[@]}")
  '';

  nativeCheckInputs = [ python3Packages.pytestCheckHook ];
  enabledTestPaths = [ "tests" ];
  preCheck = ''
    export FLAKEPAK_MANIFEST_POLICY=${../pkgs/flatpak/manifest_policy.py}
  '';
  pythonImportsCheck = [ "flakepak_update" ];

  passthru = { inherit assets flakepakSrc manifestExpression; };

  meta = {
    description = "Resolve a selected Flatpak closure and update its Flakepak lock";
    mainProgram = "update-flatpaks";
    platforms = flakepakLib.systems;
  };
}
