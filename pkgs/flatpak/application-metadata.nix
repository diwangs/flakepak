{ lib, flakepakLib }:
# Name an application revision after its ID and map its AppStream project
# license to `meta.license`, so Nixpkgs' unfree policy applies to it.
id: revision: package:
let
  raw = revision.metadata.projectLicense or null;
  license = flakepakLib.projectLicense raw;
in
package.overrideAttrs (previous: {
  pname = id;
  meta = (previous.meta or { }) // lib.optionalAttrs (license != null) { inherit license; };
  passthru =
    (previous.passthru or { })
    // lib.optionalAttrs ((revision.metadata or { }) ? projectLicense) {
      projectLicense = raw;
    };
})
