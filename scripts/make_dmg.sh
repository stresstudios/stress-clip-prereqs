#!/bin/bash
# Builds the app (via make_app.sh) and wraps it in a drag-to-Applications .dmg.
# The bundle is assembled in a temp folder: the project sits in a synced Desktop folder,
# which keeps re-adding Finder/file-provider attributes that codesign rejects.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

OUT_DIR="$WORK" "$ROOT/scripts/make_app.sh"

APP="$WORK/stressclip.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/scripts/Info.plist")"
STAGE="$WORK/dmg-stage"
DMG="$ROOT/build/STRESS-Clip-$VERSION.dmg"

mkdir -p "$STAGE" "$ROOT/build"
rm -f "$DMG"
ditto --norsrc --noextattr --noqtn "$APP" "$STAGE/stressclip.app"
cp "$ROOT/scripts/Install STRESS Clip.command" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "STRESS Clip" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "Built: $DMG"
