{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.flakepak;
  installation = cfg.installation.package;
  scope = import ./scope.nix pkgs;
  canonicalLink = scope.flakepak-canonical-link;
  # The session's LANG and LC_* variables. Without home.language.base, LANG
  # comes from outside Home Manager, so English stands in for it.
  language = config.home.language;
  languages = scope.flakepakLib.languagesFromLocales (
    lib.optional (language.base == null) "en"
    ++ lib.filter (value: value != null) (
      lib.attrVals [
        "base"
        "ctype"
        "numeric"
        "time"
        "collate"
        "monetary"
        "messages"
        "paper"
        "name"
        "address"
        "telephone"
        "measurement"
      ] language
    )
  );
in
{
  imports = [ ./common.nix ];
  options.flakepak.flatpakPackage = lib.mkPackageOption pkgs "flatpak" { };

  config = lib.mkIf cfg.enable {
    flakepak.languages = lib.mkOptionDefault languages;
    flakepak.flatpakPackage = lib.mkDefault scope.flatpak;
    home = {
      packages = [ cfg.flatpakPackage ];
      sessionVariables.FLATPAK_USER_DIR = toString installation;
      sessionPath = [ "${installation}/exports/bin" ];
      activation = lib.mkIf cfg.installation.canonicalLink.enable {
        flakepakCheck = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
          ${lib.getExe canonicalLink} check ${installation} ${lib.escapeShellArg "${config.xdg.dataHome}/flatpak"}
        '';
        flakepak = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe canonicalLink} link ${installation} ${lib.escapeShellArg "${config.xdg.dataHome}/flatpak"}
        '';
      };
    };
    systemd.user.sessionVariables.FLATPAK_USER_DIR = toString installation;
    xdg.systemDirs.data = [ "${installation}/exports/share" ];
  };
}
