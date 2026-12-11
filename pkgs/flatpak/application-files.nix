{
  lib,
  runCommand,
  flakepakLib,
}:
{
  appId,
  files,
}:
let
  names = builtins.attrNames files;
  validPart = part: part != "" && part != "." && part != "..";
  validName =
    name:
    lib.all validPart (lib.splitString "/" name) && !(lib.hasInfix "\n" name || lib.hasInfix "\r" name);
  sourcePath =
    name:
    let
      source = "${files.${name}}";
    in
    assert lib.assertMsg (
      lib.hasPrefix "${builtins.storeDir}/" source && builtins.hasContext source
    ) "${appId}: file ${name} must refer to a Nix store input";
    source;
in
if names == [ ] then
  null
else
  assert lib.assertMsg (flakepakLib.validAppId appId) "Invalid Flatpak application ID: ${appId}";
  assert lib.assertMsg (lib.all validName names) "${appId}: invalid file destination";
  assert lib.assertMsg (lib.all (
    name: !(lib.any (other: lib.hasPrefix "${name}/" other) names)
  ) names) "${appId}: conflicting file destinations";
  runCommand "flakepak-${appId}-files" { } (
    lib.concatMapStringsSep "\n" (name: ''
      source=${lib.escapeShellArg (sourcePath name)}
      destination=${lib.escapeShellArg name}
      if [[ ! -f "$source" ]]; then
        echo "${appId}: source for $destination must be a regular file: $source" >&2
        exit 1
      fi
      resolved=$(realpath -e -- "$source")
      if [[ $resolved != ${lib.escapeShellArg "${builtins.storeDir}/"}* ]]; then
        echo "${appId}: source for $destination resolves outside the Nix store: $source" >&2
        exit 1
      fi
      install -Dm644 -- "$resolved" "$out/$destination"
    '') names
  )
