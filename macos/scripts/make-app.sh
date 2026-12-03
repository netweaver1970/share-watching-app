#!/bin/sh
# Builds "Share Watching.app" (release) into macos/build/. Usage: scripts/make-app.sh [--install]
set -eu
cd "$(dirname "$0")/.."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/ShareWatching"
APP="build/Share Watching.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ShareWatching"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Share Watching</string>
  <key>CFBundleDisplayName</key><string>Share Watching</string>
  <key>CFBundleIdentifier</key><string>com.sharewatching.mac</string>
  <key>CFBundleExecutable</key><string>ShareWatching</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Ad-hoc signature so Keychain access and Gatekeeper behave on this Mac.
codesign --force --sign - "$APP"
echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Share Watching.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications"
fi
