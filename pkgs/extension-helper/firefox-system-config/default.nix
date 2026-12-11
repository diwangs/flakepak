# A systemconfig extension for Firefox-based Flatpaks that manages add-ons in
# every profile through AutoConfig. Use the result as the app's unmaintained
# systemconfig extension, e.g.
#   unmaintainedExtensions."app.zen_browser.zen.systemconfig" = mkFirefoxSystemConfig { ... };
# The AutoConfig script finds its mount point through Gecko's system config
# directory (/app/etc/<app name>), so the result works for any such app.
{
  lib,
  runCommand,
  python3,
}:
{
  # Add-on packages exposing `addonId`, as in the rycee Firefox add-on set, or
  # `{ package; privateBrowsing = true; }` to also manage private window access:
  # true allows it, false disallows it, and leaving it out keeps the user's choice.
  addons ? [ ],
}:
let
  records = import ./addons.nix { inherit lib; } addons;
in
runCommand "flakepak-firefox-system-config"
  {
    nativeBuildInputs = [ python3 ];
    addons = builtins.toJSON records;
    passAsFile = [ "addons" ];
  }
  ''
    python3 ${./build.py} "$out" "$addonsPath" ${./autoconfig.js}
  ''
