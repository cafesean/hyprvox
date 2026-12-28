#!/usr/bin/env bash
# Installs the latest HyprVox release from GitHub into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/cafesean/hyprvox/main/scripts/install.sh | bash
#
# Downloads the release zip and its .sha256, checks the checksum, replaces
# /Applications/HyprVox.app and starts it. The app's old name was CallScribe: an old
# /Applications/CallScribe.app is quit and moved to the Trash (never deleted outright).
set -euo pipefail

REPO="cafesean/hyprvox"
TAG="${HYPRVOX_VERSION:-${CALLSCRIBE_VERSION:-latest}}"
if [[ "$TAG" == "latest" ]]; then
  BASE="https://github.com/$REPO/releases/latest/download"
else
  BASE="https://github.com/$REPO/releases/download/$TAG"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Releases before the rename only have CallScribe.zip (holding CallScribe.app).
ZIP=HyprVox.zip
if ! curl -fsSL -o "$TMP/$ZIP" "$BASE/$ZIP" 2>/dev/null; then
  ZIP=CallScribe.zip
  curl -fsSL -o "$TMP/$ZIP" "$BASE/$ZIP"
fi
curl -fsSL -o "$TMP/$ZIP.sha256" "$BASE/$ZIP.sha256"
(cd "$TMP" && shasum -a 256 -c "$ZIP.sha256")

ditto -x -k "$TMP/$ZIP" "$TMP/app"
NAME=HyprVox.app
[[ -d "$TMP/app/$NAME" ]] || NAME=CallScribe.app
codesign --verify --deep --strict "$TMP/app/$NAME"

# The running Mac app: executable HyprVox (0.6+) or CallScribe (before), matched by its
# /Applications path, so an iPhone simulator's HyprVox app is never counted or killed.
NEW_RE='/Applications/HyprVox\.app/Contents/MacOS/'
OLD_RE='/Applications/CallScribe\.app/Contents/MacOS/'
running() { pgrep -f "$NEW_RE" >/dev/null || pgrep -f "$OLD_RE" >/dev/null; }

# Never cut a call: wait while the app is recording (newest session has no end time).
recording() {
  local dir last
  running || return 1
  for dir in "$HOME/Library/Application Support/HyprVox/Recordings" "$HOME/Library/Application Support/CallScribe/Recordings"; do
    last="$(ls -td "$dir"/*/ 2>/dev/null | head -1)"
    [[ -n "$last" && -f "$last/session.json" ]] || continue
    ! grep -q '"ended"' "$last/session.json" && return 0
    return 1
  done
  return 1
}
if recording; then
  echo "HyprVox is recording a call; installing when it stops (Ctrl-C to cancel)"
  while recording; do sleep 10; done
fi

# Quit politely so any open files are closed, then make sure it is gone. The bundle id kept its
# old name (it holds the macOS permissions and settings), so it is the same for every version.
if running; then
  osascript -e 'tell application id "io.github.cafesean.CallScribe" to quit' 2>/dev/null || true
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do running || break; sleep 1; done
pkill -f "$NEW_RE" 2>/dev/null || true
pkill -f "$OLD_RE" 2>/dev/null || true

# The app before the rename: move it to the Trash so the user can still get it back.
if [[ "$NAME" == HyprVox.app && -d /Applications/CallScribe.app ]]; then
  if ! osascript -e 'tell application "Finder" to delete (POSIX file "/Applications/CallScribe.app" as alias)' >/dev/null; then
    mv /Applications/CallScribe.app "$HOME/.Trash/CallScribe-$(date +%Y%m%d-%H%M%S).app"
  fi
  echo "moved /Applications/CallScribe.app to the Trash"
fi

rm -rf "/Applications/$NAME"
ditto "$TMP/app/$NAME" "/Applications/$NAME"
open "/Applications/$NAME"
echo "installed $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "/Applications/$NAME/Contents/Info.plist") to /Applications/$NAME"
