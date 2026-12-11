{
  writeShellApplication,
  flakepakLib,
  ostree,
  jq,
  nix,
  zstd,
  coreutils,
}:
writeShellApplication {
  name = "flakepak-inspect";
  runtimeInputs = [
    ostree
    jq
    nix
    zstd
    coreutils
  ];
  text = ''
    if [[ "''${1:-}" == --sizes ]]; then
      path="''${2:?Usage: flakepak-inspect --sizes STORE_PATH}"
      printf 'Allocated bytes: '
      du -s -B1 "$path" | cut -f1
      printf 'Apparent bytes: '
      du -sb "$path" | cut -f1
      printf 'NAR bytes: '
      nix path-info --json "$path" | jq -r '.[].narSize'
      printf 'Zstd level 3 NAR bytes: '
      nix-store --dump "$path" | zstd -3 -q -c | wc -c
      # An installation links its deployments, which its closure holds.
      mapfile -t closure < <(nix-store --query --requisites "$path")
      printf 'Closure allocated bytes: '
      du -s -B1 -c "''${closure[@]}" | tail -n1 | cut -f1
      printf 'Closure NAR bytes: '
      nix path-info --json "''${closure[@]}" | jq '[.[].narSize] | add'
      exit 0
    fi
    revision="''${1:?Usage: flakepak-inspect REVISION}"
    jq . "$revision/revision.json"
    ostree --repo="$revision/repo" show "$(jq -er .commit "$revision/revision.json")"
  '';
  meta = {
    description = "Show a Flakepak revision's metadata or a store path's sizes";
    platforms = flakepakLib.systems;
  };
}
