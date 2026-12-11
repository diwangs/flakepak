{
  writeShellApplication,
  flakepakLib,
  nix,
  jq,
}:
writeShellApplication {
  name = "update-locks";
  runtimeInputs = [
    nix
    jq
  ];
  # Run the updater from the freshly updated Flakepak input, so the new lock
  # matches the Flakepak version the configuration will build with. The input
  # is named `flakepak` unless FLAKEPAK_INPUT says otherwise.
  text = ''
    input=''${FLAKEPAK_INPUT:-flakepak}
    nix flake update
    if ! nix flake metadata --json | jq -e --arg input "$input" '.locks.nodes.root.inputs | has($input)' >/dev/null; then
      echo "update-locks: this flake has no input named $input; set FLAKEPAK_INPUT to Flakepak's input name" >&2
      exit 1
    fi
    nix run --inputs-from . "$input#update-flatpaks" -- "$@"
    nix fmt
  '';
  meta = {
    description = "Update flake inputs and the Flakepak lock of the current flake";
    platforms = flakepakLib.systems;
  };
}
