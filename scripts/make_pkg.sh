#!/bin/bash
# Builds the app (without bundled tools) and wraps it in a .pkg installer for macOS 13 and later.
# The installer's preinstall step downloads and checksums ffmpeg and whisper for the user's Mac;
# postinstall moves them into the app. Uses pkgbuild and productbuild, which ship with macOS.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SKIP_RUNTIME=1 OUT_DIR="$WORK" "$ROOT/scripts/make_app.sh"

PAYLOAD="$WORK/payload"
mkdir -p "$PAYLOAD"
mv "$WORK/stressclip.app" "$PAYLOAD/"
APP="$PAYLOAD/stressclip.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/scripts/Info.plist")"
IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ROOT/scripts/Info.plist")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$ROOT/scripts/Info.plist")"
PKG="$ROOT/build/STRESS-Clip-$VERSION.pkg"

# Strip extended attributes and AppleDouble (._) metadata so the payload holds only real files.
xattr -cr "$APP"
find "$APP" \( -name '._*' -o -name '.DS_Store' \) -delete

# Installer scripts: preinstall/postinstall, plus the fetcher and manifest they call.
SCRIPTS="$WORK/scripts"
mkdir -p "$SCRIPTS/prereqs"
cp "$ROOT/scripts/pkg/preinstall" "$ROOT/scripts/pkg/postinstall" "$SCRIPTS/"
cp "$ROOT/scripts/fetch-prereqs.sh" "$SCRIPTS/"
cp "$ROOT/scripts/prereqs/manifest.tsv" "$SCRIPTS/prereqs/"
chmod +x "$SCRIPTS/preinstall" "$SCRIPTS/postinstall" "$SCRIPTS/fetch-prereqs.sh"

# Component plist: keep the app at /Applications instead of letting the installer relocate it.
COMPONENT_PLIST="$WORK/component.plist"
pkgbuild --analyze --root "$PAYLOAD" "$COMPONENT_PLIST" >/dev/null
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$COMPONENT_PLIST"

COMPONENT="$WORK/component.pkg"
pkgbuild --root "$PAYLOAD" --install-location /Applications \
  --component-plist "$COMPONENT_PLIST" --scripts "$SCRIPTS" \
  --identifier "$IDENTIFIER" --version "$VERSION" "$COMPONENT"

# Distribution: refuse to install on macOS older than the minimum.
DIST="$WORK/distribution.xml"
productbuild --synthesize --package "$COMPONENT" "$DIST"
python3 - "$DIST" "$MIN_OS" <<'PY'
import sys
path, min_os = sys.argv[1], sys.argv[2]
xml = open(path).read()
allowed = f'<allowed-os-versions><os-version min="{min_os}"/></allowed-os-versions>\n'
xml = xml.replace("</installer-gui-script>", allowed + "</installer-gui-script>", 1)
open(path, "w").write(xml)
PY

mkdir -p "$ROOT/build"
rm -f "$PKG"
productbuild --distribution "$DIST" --package-path "$WORK" "$PKG"
echo "Built: $PKG"
