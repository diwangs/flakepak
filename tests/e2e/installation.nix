# Rebuilds the GNU Hello installation from the lock the updater wrote. The
# end-to-end script binds `nixpkgs`, `system`, and `flakepakSrc`, and passes
# `lockFile` and `src` with --argstr.
{
  nixpkgs,
  system,
  flakepakSrc,
  lockFile,
  src,
}:
let
  pkgs = import nixpkgs {
    inherit system;
    config = { };
    overlays = [ ];
  };
  flakepak = import (flakepakSrc + "/pkgs") { inherit (pkgs) lib newScope; };
  inherit (flakepak) flakepakLib;
in
flakepak.mkLockedInstallation {
  lock = flakepakLib.readFlatpakLock (/. + lockFile);
  requests = flakepakLib.normalizePackageRequests [
    {
      appId = "org.gnu.Hello";
      extensions = [
        "org.freedesktop.Platform.VAAPI.nvidia"
        "org.freedesktop.Platform.GStreamer.openmpt"
      ];
      source = {
        provider = "manifest";
        src = /. + src;
        manifest = "org.gnu.Hello.yml";
      };
    }
  ];
}
