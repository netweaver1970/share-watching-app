#!/bin/zsh
# Installs the release build into /Applications. Quits the running copy by its path, never by its
# bundle id: an id can make macOS start another (older) copy of the app just to quit it, and an
# older copy saves the data file without the settings it does not know.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="build/release/Share Watching.app"
APP="/Applications/Share Watching.app"
[[ -d "$SRC" ]] || { echo "No $SRC: run scripts/package-release.sh first" >&2; exit 1; }
if pgrep -f "$APP/Contents/MacOS/ShareWatching" >/dev/null; then
  osascript -e "tell application \"$APP\" to quit"
  for i in {1..20}; do pgrep -f "$APP/Contents/MacOS/ShareWatching" >/dev/null || break; sleep 0.5; done
  if pgrep -f "$APP/Contents/MacOS/ShareWatching" >/dev/null; then echo "Share Watching did not quit" >&2; exit 1; fi
fi
rm -rf "$APP"
ditto "$SRC" "$APP"
open "$APP"
echo "Installed $(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
