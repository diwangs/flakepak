# flatpak-builder with pinned Git sources and an explicit CA bundle for libcurl.
{ flatpak-builder }:
flatpak-builder.overrideAttrs (previous: {
  pname = "flakepak-flatpak-builder";
  patches = (previous.patches or [ ]) ++ [
    ./pinned-git.patch
    # Libcurl in flatpak-builder does not read the curl CLI's CA environment,
    # so take the bundle from FLAKEPAK_BUILDER_CA.
    ./curl-ca-bundle.patch
  ];
})
