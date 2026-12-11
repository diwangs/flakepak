{
  lib,
  fetchOstreeRevision,
  flakepakLib,
}:
{
  ref,
  revision,
  remote,
}:
let
  flathub = flakepakLib.flathubRemote;
in
assert lib.assertMsg (
  remote == flathub.metadata
) "Flatpak lock does not match the pinned Flathub remote";
fetchOstreeRevision {
  inherit ref;
  inherit (revision) commit;
  inherit (flathub.metadata) url collectionId;
  remoteName = flathub.metadata.name;
  inherit (flathub) gpgKey;
  name = flakepakLib.revisionName ref revision;
  expectedContentChecksum = revision.contentChecksum;
  hash = revision.narHash;
}
