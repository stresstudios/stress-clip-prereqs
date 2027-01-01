#!/bin/bash
# Copies ffmpeg and whisper-cli, plus every Homebrew library they need, into an app bundle,
# and rewrites the library paths so the copies run without Homebrew.
#
# Layout inside the app:
#   Contents/Resources/bin/ffmpeg, Contents/Resources/bin/whisper-cli
#   Contents/Frameworks/*.dylib           (all bundled libraries, flat)
#
# Needs the Xcode command line tools on the BUILD machine (install_name_tool, codesign).
# End users never need them: the work happens once, here, at build time.
#
# Usage: bash bundle-runtime.sh /path/to/stressclip.app
set -euo pipefail

APP="${1:?usage: bundle-runtime.sh /path/to/stressclip.app}"
BIN_DIR="$APP/Contents/Resources/bin"
FW_DIR="$APP/Contents/Frameworks"
FFMPEG_SRC="${FFMPEG_SRC:-/opt/homebrew/bin/ffmpeg}"
WHISPER_SRC="${WHISPER_SRC:-/opt/homebrew/bin/whisper-cli}"

say() { echo "[bundle-runtime] $*"; }

mkdir -p "$BIN_DIR" "$FW_DIR"

# Is this a dependency we must bundle? Anything that is not part of macOS itself is bundled,
# wherever it lives (Homebrew, or the source build prefix). System libraries stay as they are.
is_bundled_candidate() {
  case "$1" in
    /usr/lib/*|/System/*) return 1 ;;
    /*|@rpath/*|@loader_path/*|@executable_path/*) return 0 ;;
    *) return 1 ;;
  esac
}

# Finds a library file by its name (used for @rpath references). Searches STRESS_LIB_DIRS
# (colon-separated, the source build prefixes) first, then Homebrew.
find_lib() {
  local dir found
  if [ -n "${STRESS_LIB_DIRS:-}" ]; then
    local IFS=:
    for dir in $STRESS_LIB_DIRS; do
      found="$(find "$dir" -name "$1" \( -type f -o -type l \) 2>/dev/null | head -1)"
      if [ -n "$found" ]; then echo "$found"; return 0; fi
    done
  fi
  find /opt/homebrew/opt /opt/homebrew/lib /opt/homebrew/Cellar -name "$1" \( -type f -o -type l \) 2>/dev/null | head -1
}

# Lists the non-system dependencies of a Mach-O file, one per line.
deps_of() {
  otool -L "$1" | tail -n +2 | awk '{print $1}' | while read -r dep; do
    is_bundled_candidate "$dep" && echo "$dep"
  done || true
}

# Fills DEPS with the non-system dependencies of a file. (bash 3.2 has no mapfile.)
read_deps() {
  DEPS=()
  while IFS= read -r line; do
    [ -n "$line" ] && DEPS+=("$line")
  done < <(deps_of "$1")
}

# Copies a library into Frameworks (once) and returns its bundled file name.
copy_lib() {
  local src="$1"
  local real
  real="$(readlink -f "$src")"
  local base
  base="$(basename "$src")"
  if [ ! -f "$FW_DIR/$base" ]; then
    cp "$real" "$FW_DIR/$base"
    chmod u+w "$FW_DIR/$base"
    QUEUE+=("$FW_DIR/$base")
  fi
  echo "$base"
}

QUEUE=()

# Bundle the two executables.
for pair in "ffmpeg:$FFMPEG_SRC" "whisper-cli:$WHISPER_SRC"; do
  name="${pair%%:*}"
  src="${pair#*:}"
  real="$(readlink -f "$src")"
  cp "$real" "$BIN_DIR/$name"
  chmod u+w "$BIN_DIR/$name"
  say "copied $name from $real"
  # Executables in Contents/Resources/bin find bundled libraries at Contents/Frameworks.
  install_name_tool -add_rpath "@executable_path/../../Frameworks" "$BIN_DIR/$name" 2>/dev/null || true
done

# Walk the dependency tree breadth-first, copying every Homebrew library.
EXECUTABLES=("$BIN_DIR/ffmpeg" "$BIN_DIR/whisper-cli")
for f in "${EXECUTABLES[@]}"; do QUEUE+=("$f"); done

# ggml loads its compute backends (CPU, Metal, BLAS) at runtime from the folder of libggml,
# so they are not visible as dependencies. Copy them explicitly from the source build folders.
if [ -n "${STRESS_LIB_DIRS:-}" ]; then
  OLD_IFS="$IFS"
  IFS=:
  for dir in $STRESS_LIB_DIRS; do
    for f in "$dir"/libggml-*.dylib; do
      [ -e "$f" ] || continue
      copy_lib "$f" >/dev/null
    done
  done
  IFS="$OLD_IFS"
fi

while [ "${#QUEUE[@]}" -gt 0 ]; do
  current="${QUEUE[0]}"
  QUEUE=("${QUEUE[@]:1}")

  # Read the whole list first, because the loop below rewrites this file.
  read_deps "$current"
  for dep in ${DEPS[@]+"${DEPS[@]}"}; do
    [ -z "$dep" ] && continue
    base="$(basename "$dep")"
    if [[ "$dep" == @rpath/* ]]; then
      src="$(find_lib "$base")"
      if [ -z "$src" ]; then
        say "ERROR: cannot find $base for $(basename "$current")"; exit 1
      fi
    else
      src="$dep"
    fi
    if [ ! -e "$src" ]; then
      say "ERROR: missing dependency $dep (needed by $(basename "$current"))"; exit 1
    fi
    copy_lib "$src" >/dev/null
    # Point this file at the bundled copy, by name, through @rpath.
    install_name_tool -change "$dep" "@rpath/$base" "$current"
  done
done

# Every bundled library gets a relocatable install name and can find its siblings.
for lib in "$FW_DIR"/*.dylib; do
  base="$(basename "$lib")"
  install_name_tool -id "@rpath/$base" "$lib" 2>/dev/null || true
  install_name_tool -add_rpath "@loader_path" "$lib" 2>/dev/null || true
  # Repoint its own dependencies too (they were copied after this file was processed).
  read_deps "$lib"
  for dep in ${DEPS[@]+"${DEPS[@]}"}; do
    [ -z "$dep" ] && continue
    install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$lib" 2>/dev/null || true
  done
done

# Remove absolute runtime search paths (LC_RPATH) left by the build. dyld would search them before the bundle.
strip_absolute_rpaths() {
  otool -l "$1" | awk '/LC_RPATH/{getline; getline; print $2}' | while read -r rp; do
    case "$rp" in
      /*) install_name_tool -delete_rpath "$rp" "$1" 2>/dev/null || true ;;
    esac
  done
}
for f in "$BIN_DIR"/* "$FW_DIR"/*.dylib; do
  strip_absolute_rpaths "$f"
done

# Sign everything ad-hoc; rewriting paths invalidated the original signatures.
for f in "$BIN_DIR"/* "$FW_DIR"/*.dylib; do
  codesign --force --sign - "$f" >/dev/null 2>&1
done

count="$(ls "$FW_DIR" | wc -l | tr -d ' ')"
say "bundled $count libraries into Contents/Frameworks"
