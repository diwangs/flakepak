# A Flathub revision, with application metadata for app refs.
{
  flakepakLib,
  fetchFlathubRevision,
  withApplicationMetadata,
}:
args:
let
  package = fetchFlathubRevision args;
  parsed = flakepakLib.parseRef args.ref;
in
if parsed != null && parsed.kind == "app" then
  withApplicationMetadata parsed.id args.revision package
else
  package
