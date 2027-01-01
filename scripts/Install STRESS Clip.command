#!/bin/bash
# STRESS Clip installer, shipped inside the DMG next to stressclip.app.
# Copies the app to /Applications, removes the macOS quarantine flag so it opens
# without the "unidentified developer" block, then opens it.
# Uses only system tools (ditto, xattr, osascript, open). No Xcode or developer tools needed.
#
# Test options (not used by normal installs):
#   STRESS_INSTALL_DIR=/some/folder   install somewhere other than /Applications
#   STRESS_NO_OPEN=1                  do not open the app at the end
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/stressclip.app"
DEST_DIR="${STRESS_INSTALL_DIR:-/Applications}"
DEST="$DEST_DIR/stressclip.app"

say() { echo "[STRESS Clip] $*"; }

finish() {
  # Keep the Terminal window open when the installer was double-clicked.
  if [ -t 0 ]; then
    echo
    read -r -p "Press Return to close this window. " _ || true
  fi
  exit "$1"
}

if [ ! -d "$SRC" ]; then
  say "Could not find stressclip.app next to this installer. Open the DMG and run it from there."
  finish 1
fi

say "Installing to $DEST"

# Copy, then clear the quarantine flag on the installed copy. ditto --noqtn avoids copying the flag,
# and xattr -dr removes it from everything inside the app. Both run as root when the folder needs an admin password.
if [ -w "$DEST_DIR" ] && { [ ! -e "$DEST" ] || [ -w "$DEST" ]; }; then
  rm -rf "$DEST" \
    && /usr/bin/ditto --norsrc --noextattr --noqtn "$SRC" "$DEST" \
    && /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
  status=$?
else
  say "An administrator password is needed to write to $DEST_DIR."
  /usr/bin/osascript -e "do shell script \"rm -rf '$DEST' && /usr/bin/ditto --norsrc --noextattr --noqtn '$SRC' '$DEST' && /usr/bin/xattr -dr com.apple.quarantine '$DEST'; true\" with administrator privileges"
  status=$?
fi

if [ "$status" -ne 0 ] || [ ! -d "$DEST" ]; then
  say "The copy failed (exit $status). Nothing was opened. Try again, or drag stressclip.app to Applications yourself."
  finish 1
fi

# Confirm the flag is gone.
if /usr/bin/xattr -r "$DEST" 2>/dev/null | grep -q com.apple.quarantine; then
  say "Warning: the quarantine flag is still present on some files. If macOS blocks the app, right-click it and choose Open."
else
  say "Quarantine flag removed."
fi

say "Installed."
if [ "${STRESS_NO_OPEN:-0}" != "1" ]; then
  /usr/bin/open "$DEST"
fi
finish 0
