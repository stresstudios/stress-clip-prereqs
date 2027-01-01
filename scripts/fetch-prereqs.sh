#!/bin/bash
# Checks this Mac's macOS version and CPU, picks the matching ffmpeg and whisper builds from
# scripts/prereqs/manifest.tsv, downloads them, verifies their SHA-256 checksums, and stages them.
#
# Usage: fetch-prereqs.sh [--manifest FILE] [--stage DIR]
#   --stage  where the verified files go (default: /private/var/tmp/stressclip-prereqs)
#
# Environment (for testing only):
#   STRESS_HOST_MACOS=13.0   pretend to be this macOS version
#   STRESS_HOST_ARCH=arm64   pretend to be this CPU
#
# Exit codes: 0 ok, 2 no matching build for this Mac, 3 download or checksum failed, 4 bad manifest.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$HERE/prereqs/manifest.tsv"
STAGE="/private/var/tmp/stressclip-prereqs"

while [ $# -gt 0 ]; do
  case "$1" in
    --manifest) MANIFEST="$2"; shift 2 ;;
    --stage) STAGE="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 4 ;;
  esac
done

say() { echo "[STRESS Clip prereqs] $*"; }
die() { local code="$1"; shift; say "$*" >&2; exit "$code"; }

# Compares dotted versions: returns 0 if $1 >= $2.
version_ge() {
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]
}

HOST_MACOS="${STRESS_HOST_MACOS:-$(sw_vers -productVersion)}"
HOST_ARCH="${STRESS_HOST_ARCH:-$(uname -m)}"
# Keep major.minor only, so "13.6.7" compares as "13.6".
HOST_MACOS="$(echo "$HOST_MACOS" | awk -F. '{print $1"."($2==""?0:$2)}')"
say "This Mac: macOS $HOST_MACOS, $HOST_ARCH"

[ -f "$MANIFEST" ] || die 4 "Manifest not found: $MANIFEST"

# Picks the newest compatible row for a tool. Prints the row (tab-separated), or nothing.
pick_row() {
  local tool="$1" best_row="" best_version=""
  while IFS=$'\t' read -r t version min arch sha url size; do
    case "$t" in ""|\#*|tool) continue ;; esac
    [ "$t" = "$tool" ] || continue
    [ "$arch" = "$HOST_ARCH" ] || continue
    version_ge "$HOST_MACOS" "$min" || continue
    if [ -z "$best_version" ] || version_ge "$version" "$best_version"; then
      best_version="$version"
      best_row="$t	$version	$min	$arch	$sha	$url	$size"
    fi
  done < "$MANIFEST"
  printf '%s\n' "$best_row"
}

FFMPEG_ROW="$(pick_row ffmpeg)"
WHISPER_ROW="$(pick_row whisper)"
[ -n "$FFMPEG_ROW" ] && [ -n "$WHISPER_ROW" ] || \
  die 2 "No ffmpeg or whisper build in the manifest supports macOS $HOST_MACOS on $HOST_ARCH. STRESS Clip needs macOS 13 or later on Apple silicon."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fetch_one() {
  local row="$1"
  IFS=$'\t' read -r tool version min arch sha url size <<< "$row"
  local file="$WORK/$tool-$version.tar.gz"

  case "$sha" in
    TBD|"") die 3 "$tool $version has no published checksum yet, so it will not be installed." ;;
  esac

  say "Downloading $tool $version for macOS $min+ ($arch), about ${size} MB"
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$file" "$url"; then
    die 3 "Download failed for $tool $version: $url"
  fi

  local actual
  actual="$(shasum -a 256 "$file" | awk '{print $1}')"
  if [ "$actual" != "$sha" ]; then
    die 3 "Checksum mismatch for $tool $version (expected $sha, got $actual). Not installed."
  fi
  say "Verified $tool $version"

  local unpack="$WORK/unpack-$tool"
  mkdir -p "$unpack"
  tar -xzf "$file" -C "$unpack"
  local bin="bin/$([ "$tool" = whisper ] && echo whisper-cli || echo ffmpeg)"
  [ -x "$unpack/$bin" ] || die 4 "$tool archive is missing $bin"

  # Stage: one folder with bin/ and Frameworks/ shared by both tools.
  mkdir -p "$STAGE/bin" "$STAGE/Frameworks"
  cp -f "$unpack/$bin" "$STAGE/$bin"
  chmod 755 "$STAGE/$bin"
  if [ -d "$unpack/Frameworks" ]; then
    cp -f "$unpack/Frameworks/"*.dylib "$STAGE/Frameworks/" 2>/dev/null || true
  fi
}

rm -rf "$STAGE"
mkdir -p "$STAGE"
fetch_one "$FFMPEG_ROW"
fetch_one "$WHISPER_ROW"
say "All prerequisites are staged in $STAGE"
