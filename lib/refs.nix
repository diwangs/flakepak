{ lib }:
let
  parse =
    ref:
    let
      parts = lib.splitString "/" ref;
    in
    if builtins.length parts == 4 then
      {
        kind = builtins.elemAt parts 0;
        id = builtins.elemAt parts 1;
        arch = builtins.elemAt parts 2;
        branch = builtins.elemAt parts 3;
      }
    else
      null;
  # Store path names: <id>-<version>.<suffix>, where a runtime's version is its
  # branch and an app's is its locked version, or else its commit.
  storeName =
    suffix: generic: ref: revision:
    let
      parsed = parse ref;
      version = if parsed.kind == "runtime" then parsed.branch else revision.metadata.version or null;
      nameFor = label: "${parsed.id}-${label}.${suffix}";
      fallback = nameFor (revision.commit or parsed.branch);
    in
    if
      parsed == null
      || !(builtins.elem parsed.kind [
        "app"
        "runtime"
      ])
    then
      generic
    else if
      builtins.isString version
      && builtins.match "[A-Za-z0-9][A-Za-z0-9.+_-]*" version != null
      && builtins.stringLength (nameFor version) <= 211
    then
      nameFor version
    else if builtins.stringLength fallback <= 211 then
      fallback
    else
      generic;
in
{
  inherit parse;

  # Flatpak names architectures after the CPU, e.g. x86_64 or aarch64.
  flatpakArch = platform: platform.parsed.cpu.name;

  revisionName = storeName "ostree" "flakepak-revision";
  deploymentName = storeName "deployment" "flakepak-deployment";
}
