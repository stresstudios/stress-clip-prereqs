#!/bin/bash
# Builds Release and assembles "stressclip.app" with the Whisper model, ffmpeg and whisper-cli inside it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODEL="$HOME/whisper-models/ggml-small.en.bin"
OUT="${OUT_DIR:-$ROOT/build}/stressclip.app"

if [ ! -f "$MODEL" ]; then
  echo "error: $MODEL not found. Download the model first (see the setup steps)." >&2
  exit 1
fi

xcodebuild -scheme StreamClipper -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  MACOSX_DEPLOYMENT_TARGET=13.0 \
  -derivedDataPath "$ROOT/build/Release" build

BIN="$ROOT/build/Release/Build/Products/Release/StreamClipper"
[ -x "$BIN" ] || { echo "error: built binary not found at $BIN" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$(dirname "$OUT")"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/StreamClipper"
cp "$ROOT/scripts/Info.plist" "$OUT/Contents/Info.plist"
cp "$MODEL" "$OUT/Contents/Resources/ggml-small.en.bin"
cp "$ROOT/scripts/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"
# License texts and notices for the bundled tools (GPL source obligations).
cp -R "$ROOT/Licenses" "$OUT/Contents/Resources/Licenses"
WM="$HOME/Desktop/stress logo"
for f in stress-mark.png stress-rotation.gif outro_v3_alpha_1080x1920.mov; do cp "$WM/$f" "$OUT/Contents/Resources/$f"; done
# ffmpeg, whisper-cli and their libraries, relinked to run without Homebrew.
# The .pkg skips this: its installer downloads ffmpeg and whisper for the user's Mac instead.
if [ "${SKIP_RUNTIME:-0}" != "1" ]; then
  bash "$ROOT/scripts/bundle-runtime.sh" "$OUT"
fi
xattr -cr "$OUT"
codesign --force --deep --sign - "$OUT"
echo "Built: $OUT"
