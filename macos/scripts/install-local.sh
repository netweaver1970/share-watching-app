#!/bin/zsh
# Installs the release build into /Applications. Quits the running copy by its path, never by its
# bundle id: an id can make macOS start another (older) copy of the app just to quit it, and an
# older copy saves the data file without the settings it does not know.
# Until 0.3.9 the app was "Share Watching.app": that copy is quit and removed too (same bundle id,
# same data folder, so nothing else changes).
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="build/release/SharesWatch.app"
APP="/Applications/SharesWatch.app"
OLD="/Applications/Share Watching.app"
[[ -d "$SRC" ]] || { echo "No $SRC: run scripts/package-release.sh first" >&2; exit 1; }
quit() {
  if pgrep -f "$1/Contents/MacOS/ShareWatching" >/dev/null; then
    osascript -e "tell application \"$1\" to quit"
    for i in {1..20}; do pgrep -f "$1/Contents/MacOS/ShareWatching" >/dev/null || break; sleep 0.5; done
    if pgrep -f "$1/Contents/MacOS/ShareWatching" >/dev/null; then echo "$1 did not quit" >&2; exit 1; fi
  fi
}
quit "$APP"
[[ -d "$OLD" ]] && quit "$OLD"
rm -rf "$APP"
ditto "$SRC" "$APP"
[[ -d "$OLD" ]] && rm -rf "$OLD" && echo "Removed the old $OLD"
open "$APP"
echo "Installed $(defaults read "$APP/Contents/Info" CFBundleShortVersionString)"
