{ pkgs, api }:
let
  fixtureCommand = pkgs.runCommandCC "flakepak-fixture-command" { } ''
    $CC -static -L${pkgs.glibc.static}/lib -O2 ${./command.c} -o "$out"
    strip "$out"
  '';
  greetCommand = pkgs.runCommandCC "flakepak-fixture-greet" { } ''
    $CC -static -L${pkgs.glibc.static}/lib -O2 ${./greet.c} -o "$out"
    strip "$out"
  '';
  repo =
    pkgs.runCommand "flakepak-fixture-repo"
      {
        nativeBuildInputs = [
          pkgs.flatpak
          pkgs.ostree
        ];
        inherit fixtureCommand greetCommand;
        busybox = "${pkgs.pkgsStatic.busybox}/bin/busybox";
      }
      ''
        export HOME="$TMPDIR"
        bash ${./make.sh} "$out"
      '';
  app = "app/org.example.TestApp/x86_64/stable";
  second = "app/org.example.OtherApp/x86_64/stable";
  runtime = "runtime/org.example.Platform/x86_64/stable";
  # An app whose Locale extension has de and fr directories.
  translatedId = "org.example.Translated";
  translated = "app/org.example.Translated/x86_64/stable";
  locale = "runtime/org.example.Translated.Locale/x86_64/stable";
  # An SDK with an extension point and an extension that fills it.
  sdk = "runtime/org.example.Sdk/x86_64/stable";
  sdkExtension = "runtime/org.example.Sdk.Extension.tool/x86_64/stable";
  importRef =
    ref:
    api.importOstreeRevision {
      inherit ref;
      sourceRepo = repo;
    };
  importLocked =
    ref: revision:
    api.importOstreeRevision {
      inherit ref;
      sourceRepo = repo;
      expectedCommit = revision.commit;
      expectedContentChecksum = revision.contentChecksum;
      hash = revision.narHash;
    };
in
{
  inherit
    repo
    fixtureCommand
    app
    second
    runtime
    translatedId
    translated
    locale
    sdk
    sdkExtension
    importRef
    importLocked
    ;
  # Serves locked revisions from the fixture repository instead of Flathub.
  # Apply it to the package set of a configuration under test: the modules use
  # `pkgs.flakepak` when it is present.
  overlay = final: _prev: {
    flakepak = (import ../../pkgs { inherit (final) lib newScope; }).overrideScope (
      _: _: {
        fetchFlathubRevision = { ref, revision, ... }: importLocked ref revision;
      }
    );
  };
  revisions = pkgs.lib.genAttrs [
    app
    second
    runtime
    translated
    locale
  ] importRef;
}
