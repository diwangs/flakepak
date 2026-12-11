# Locale extensions deploy only the selected languages. The fixture's
# org.example.Translated.Locale has de and fr directories.
{
  pkgs,
  api,
  fixture,
}:
let
  inherit (fixture) translated locale;
  compose =
    args:
    api.mkFlatpakInstallation (
      {
        applications."org.example.Translated" = {
          primary = translated;
          inherit (fixture) runtime;
        };
        revisions = pkgs.lib.getAttrs [ translated locale fixture.runtime ] fixture.revisions;
      }
      // args
    );
  # pt has no directory in the ref, so Flatpak records it but checks out nothing.
  selected = compose {
    languages = [
      "pt"
      "de"
    ];
  };
  only = compose { languages = [ "de" ]; };
  every = compose { };
in
pkgs.runCommand "flakepak-test-locales"
  {
    nativeBuildInputs = [
      pkgs.flatpak
      pkgs.jq
    ];
    revision = fixture.revisions.${locale};
  }
  ''
    export HOME="$TMPDIR"
    commit=$(jq -er .commit "$revision/revision.json")
    subdirectories() {
      FLATPAK_USER_DIR=$1 flatpak info --user "''${2:-${locale}}" | sed -n 's/^ *Subdirectories: //p'
    }
    # Flatpak also writes files/.ref into each deployment.
    languages() {
      find "$1/${locale}/active/files" -mindepth 1 -maxdepth 1 -not -name '.*' -printf '%f\n' |
        sort | paste -sd ' '
    }

    test "$(languages ${selected})" = de
    test "$(subdirectories ${selected})" = /de,/pt
    test "$(readlink ${selected}/${locale}/active)" = ".deployment/$commit-de-pt"
    test "$(FLATPAK_USER_DIR=${selected} flatpak info --user --show-commit ${locale})" = "$commit"
    grep -Fx Hallo ${selected}/${locale}/active/files/de/share/de/LC_MESSAGES/greeting
    # The app and runtime stay complete.
    test -x ${selected}/${translated}/active/files/bin/greet
    test -z "$(subdirectories ${selected} ${translated})"
    # The commit stays marked partial, so OSTree does not expect the other
    # languages. The composer's fsck skips its content.
    test -e ${selected}/repo/state/$commit.commitpartial

    test "$(languages ${only})" = de
    test "$(subdirectories ${only})" = /de

    test "$(languages ${every})" = "de fr"
    test -z "$(subdirectories ${every})"
    test "$(readlink ${every}/${locale}/active)" = ".deployment/$commit"
    test ! -e ${every}/repo/state/$commit.commitpartial

    # The app and runtime deployments do not depend on the languages.
    for ref in ${translated} ${fixture.runtime}; do
      for installation in ${only} ${every}; do
        test "$(readlink -f $installation/$ref/.deployment)" = "$(readlink -f ${selected}/$ref/.deployment)"
      done
    done
    # No installation keeps OSTree payload objects, only commits.
    for installation in ${selected} ${only} ${every}; do
      test -z "$(find $installation/repo/objects -name '*.file' -o -name '*.dirtree')"
    done
    touch "$out"
  ''
