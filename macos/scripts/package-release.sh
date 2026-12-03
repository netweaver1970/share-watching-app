#!/bin/sh
# Builds a universal (Apple silicon + Intel) "Share Watching.app" and zips it for a GitHub
# release: build/ShareWatching-macOS-<version>.zip. Usage: scripts/package-release.sh [version]
# Without a Developer ID certificate the app is not notarized: on another Mac, open it the first
# time with right-click → Open (or System Settings → Privacy & Security → Open Anyway).
set -eu
cd "$(dirname "$0")/.."
VERSION="${1:-$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\([^<]*\).*/\1/p' scripts/make-app.sh)}"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/ShareWatching"
OUT=build/release  # not build/: the app you run from there stays as it is
UNIVERSAL_BIN="$BIN" OUT="$OUT" scripts/make-app.sh
ZIP="build/ShareWatching-macOS-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$OUT/Share Watching.app" "$ZIP"
lipo -archs "$OUT/Share Watching.app/Contents/MacOS/ShareWatching"
shasum -a 256 "$ZIP"
