{
  lib,
  runCommand,
  writeText,
  glib,
  ostree,
}:
# An application's GSettings schemas, compiled with `settings` as their
# defaults. The app reads them through GSETTINGS_SCHEMA_DIR, which GLib
# searches before /app, so they shadow the schemas the app ships.
{
  appId,
  # Application ref and its revision: a store path with an OSTree `repo`.
  ref,
  revision,
  # { <schema ID>.<key> = <value>; }, values as for `lib.gvariant.mkValue`.
  settings,
}:
runCommand "flakepak-${appId}-gsettings"
  {
    nativeBuildInputs = [
      glib.bin # gsettings
      glib.dev # glib-compile-schemas
      ostree
    ];
    # Sorted after any vendor override the app ships, so these take precedence.
    override = writeText "zz-flakepak.gschema.override" (lib.generators.toDconfINI settings);
  }
  ''
    if ! ostree --repo=${revision}/repo checkout --user-mode \
        --subpath=/files/share/glib-2.0/schemas ${lib.escapeShellArg ref} schemas; then
      echo "${appId}: the application ships no GSettings schemas" >&2
      exit 1
    fi
    chmod u+w schemas
    cp "$override" schemas/zz-flakepak.gschema.override
    mkdir "$out"
    # Strict: unknown keys and ill-typed values fail the build.
    glib-compile-schemas --strict --targetdir="$out" schemas
    # Overrides for schemas that are not there are skipped even then.
    for schema in ${lib.escapeShellArgs (builtins.attrNames settings)}; do
      if ! GSETTINGS_BACKEND=memory XDG_DATA_DIRS=/var/empty \
          gsettings --schemadir "$out" list-keys "$schema" >/dev/null; then
        echo "${appId}: cannot set defaults for GSettings schema $schema" >&2
        exit 1
      fi
    done
  ''
