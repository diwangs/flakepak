{
  lib,
  writeShellScript,
  python3,
}:
writeShellScript "flakepak-manifest-git" ''
  exec ${lib.getExe python3} ${./manifest_git.py} "$@"
''
