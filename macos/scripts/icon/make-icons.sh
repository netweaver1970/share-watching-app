#!/bin/sh
# Renders the app icon (the eye) and writes Resources/AppIcon.icns for the Mac app and
# Resources/AppIcon-iOS-1024.png for the iOS app. Usage: scripts/icon/make-icons.sh [design]
set -eu
cd "$(dirname "$0")/../.."
DESIGN="${1:-eye}"
TMP="$(mktemp -d)"
swift scripts/icon/render-icon.swift "$DESIGN" "$TMP/mac.png" mac
swift scripts/icon/render-icon.swift "$DESIGN" "$TMP/ios.png" ios
SET="$TMP/AppIcon.iconset"
mkdir -p "$SET" Resources
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/mac.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); sips -z $d $d "$TMP/mac.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
# iOS: one 1024 pt square without transparency (App Store rule).
sips -s format jpeg "$TMP/ios.png" --out "$TMP/ios.jpg" >/dev/null
sips -s format png "$TMP/ios.jpg" --out Resources/AppIcon-iOS-1024.png >/dev/null
rm -rf "$TMP"
ls -la Resources/AppIcon.icns Resources/AppIcon-iOS-1024.png
