{
  lib,
  stdenvNoCC,
  ostree,
  jq,
}:
{
  sourceRepo,
  ref,
  name ? "flakepak-revision",
  expectedCommit ? null,
  expectedContentChecksum ? null,
  hash ? null,
  parent ? null,
}:
assert lib.assertMsg (
  parent == null || hash == null
) "A parent-backed revision uses an input-addressed output";
stdenvNoCC.mkDerivation (
  {
    inherit name;
    nativeBuildInputs = [
      ostree
      jq
    ];
    dontUnpack = true;
    dontFixup = true;
    ostreeParent = if parent == null then null else "${parent}/repo";
    inherit
      sourceRepo
      ref
      expectedCommit
      expectedContentChecksum
      ;
    buildCommand = ''
      commit=$(ostree --repo="$sourceRepo" rev-parse "$ref")
      if [[ -n ${"$"}{expectedCommit:-} && $commit != "$expectedCommit" ]]; then
        echo "$ref: expected $expectedCommit but $sourceRepo contains $commit" >&2
        exit 1
      fi
      bash ${./canonicalize.sh} "$sourceRepo" "$ref" "$commit" "$out" "" "${"$"}{ostreeParent:-}"
    '';
  }
  // lib.optionalAttrs (hash != null) {
    outputHashMode = "recursive";
    outputHash = hash;
  }
)
