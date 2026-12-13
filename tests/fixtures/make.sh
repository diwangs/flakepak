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

# A separate SDK with an extension point, and an SDK extension filling it, for
# manifests that declare sdk-extensions. The SDK carries a static shell so that
# build commands can run.
sdk=org.example.Sdk
# Like real SDKs, ship the extension mount point: /usr is read-only in builds.
mkdir -p sdk/usr/bin sdk/usr/lib/sdk
install -m755 "$busybox" sdk/usr/bin/busybox
ln -s busybox sdk/usr/bin/sh
cat > sdk/metadata <<METADATA
[Runtime]
name=$sdk
runtime=$runtime/x86_64/stable
sdk=$sdk/x86_64/stable

[Extension $sdk.Extension]
directory=lib/sdk
subdirectories=true
no-autodownload=true
METADATA
flatpak build-export --runtime --files=usr --arch=x86_64 --timestamp=2024-01-01T00:00:00Z "$repo" sdk stable

mkdir -p tool/files/bin
cat > tool/files/bin/tool <<'TOOL'
#!/bin/sh
echo extension-ok
TOOL
chmod 755 tool/files/bin/tool
cat > tool/metadata <<METADATA
[Runtime]
name=$sdk.Extension.tool

[ExtensionOf]
ref=runtime/$sdk/x86_64/stable
METADATA
flatpak build-export --runtime --files=files --arch=x86_64 --timestamp=2024-01-01T00:00:00Z \
    "$repo" tool stable
