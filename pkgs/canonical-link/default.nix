{
  writeShellApplication,
  coreutils,
  flakepakLib,
}:
writeShellApplication {
  name = "flakepak-canonical-link";
  runtimeInputs = [ coreutils ];
  text = builtins.readFile ./canonical-link.sh;
  meta = {
    description = "Check and manage the symlink at the canonical Flatpak installation path";
    platforms = flakepakLib.systems;
  };
}
