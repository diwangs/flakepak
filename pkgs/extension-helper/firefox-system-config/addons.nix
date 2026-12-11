{ lib }:
entries:
let
  # An entry is an add-on package, or `{ package; privateBrowsing; }`.
  addon =
    entry:
    let
      options = if lib.isDerivation entry then { package = entry; } else entry;
      unknown = lib.subtractLists [ "package" "privateBrowsing" ] (builtins.attrNames options);
      package = options.package or (throw "Add-on entry must be a package or have a `package` attribute");
      id = package.addonId or (throw "Add-on ${lib.getName package} must expose addonId");
      privateBrowsing = options.privateBrowsing or null;
    in
    assert lib.assertMsg (builtins.isAttrs options)
      "Add-on entry must be a package or an attribute set";
    assert lib.assertMsg (
      unknown == [ ]
    ) "Unknown add-on options for ${id}: ${lib.concatStringsSep ", " unknown}";
    assert lib.assertMsg (
      builtins.match "[A-Za-z0-9_@.{}+-]+" id != null && id != "." && id != ".."
    ) "Invalid add-on ID: ${id}";
    assert lib.assertMsg (
      privateBrowsing == null || builtins.isBool privateBrowsing
    ) "privateBrowsing of ${id} must be a boolean or null";
    {
      inherit id privateBrowsing;
      path = "${package}/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}/${id}.xpi";
    };
  addons = map addon entries;
  ids = map (entry: entry.id) addons;
in
assert lib.assertMsg (lib.allUnique ids) "Duplicate add-on IDs: ${lib.concatStringsSep ", " ids}";
lib.sort (left: right: left.id < right.id) addons
