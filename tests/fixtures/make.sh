#!/usr/bin/env bash
set -euo pipefail

repo=$1
ostree --repo="$repo" init --mode=archive
ostree --repo="$repo" config set core.min-free-space-percent 0
runtime=org.example.Platform
app=org.example.TestApp
second=org.example.OtherApp

mkdir -p runtime/usr/bin
cat > runtime/metadata <<METADATA
[Runtime]
name=$runtime
runtime=$runtime/x86_64/stable
sdk=$runtime/x86_64/stable
METADATA
flatpak build-export --runtime --files=usr --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$repo" runtime stable

for id in "$app" "$second"; do
    mkdir -p "build-$id/files/bin" "build-$id/export/share/applications"
    install -m755 "$fixtureCommand" "build-$id/files/bin/fixture"
    cat > "build-$id/metadata" <<METADATA
[Application]
name=$id
runtime=$runtime/x86_64/stable
sdk=$runtime/x86_64/stable
command=fixture
METADATA
    cat > "build-$id/export/share/applications/$id.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=$id
Exec=fixture
DESKTOP
    flatpak build-export --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$repo" "build-$id" stable
done

# An app with a Locale extension, laid out as flatpak-builder separates locales:
# each language under files/<language>/share/<locale>, linked from share/locale.
translated=org.example.Translated
build=build-$translated
mkdir -p "$build/files/bin" "$build/files/share/runtime/locale" "$build/files/share/locale" "$build/export"
install -m755 "$greetCommand" "$build/files/bin/greet"
cat > "$build/metadata" <<METADATA
[Application]
name=$translated
runtime=$runtime/x86_64/stable
sdk=$runtime/x86_64/stable
command=greet

[Extension $translated.Locale]
directory=share/runtime/locale
autodelete=true
locale-subset=true
METADATA
mkdir -p locale/files
for entry in de:Hallo fr:Bonjour; do
    language=${entry%%:*}
    mkdir -p "locale/files/$language/share/$language/LC_MESSAGES"
    echo "${entry#*:}" > "locale/files/$language/share/$language/LC_MESSAGES/greeting"
    ln -s "../../share/runtime/locale/$language/share/$language" "$build/files/share/locale/$language"
done
cat > locale/metadata <<METADATA
[Runtime]
name=$translated.Locale

[ExtensionOf]
ref=app/$translated/x86_64/stable
METADATA
flatpak build-export --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$repo" "$build" stable
flatpak build-export --runtime --files=files --arch=x86_64 --timestamp=2024-01-01T00:00:00Z \
    "$repo" locale stable
