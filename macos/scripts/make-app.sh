#!/bin/sh
# Builds "Share Watching.app" (release) into macos/build/. Usage: scripts/make-app.sh [--install]
set -eu
cd "$(dirname "$0")/.."
if [ -n "${UNIVERSAL_BIN:-}" ]; then
  BIN="$UNIVERSAL_BIN"  # set by package-release.sh
else
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)/ShareWatching"
fi
OUT="${OUT:-build}"  # package-release.sh builds elsewhere, so a running copy in build/ is left alone
APP="$OUT/Share Watching.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ShareWatching"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"  # scripts/icon/make-icons.sh
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Share Watching</string>
  <key>CFBundleDisplayName</key><string>Share Watching</string>
  <key>CFBundleIdentifier</key><string>com.sharewatching.mac</string>
  <key>CFBundleExecutable</key><string>ShareWatching</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.9</string>
  <key>CFBundleVersion</key><string>21</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.finance</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Sign with a stable identity: the Keychain remembers "Always Allow" per signing identity, so an
# ad-hoc signature (new on every build) makes macOS ask for the keychain password after each build.
# Override with SIGN_IDENTITY="..." ; falls back to ad-hoc when no Apple Development identity exists.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
if [ -n "$IDENTITY" ]; then
  codesign --force --options runtime --sign "$IDENTITY" "$APP"
  echo "Signed with: $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "Signed ad-hoc (no Apple Development identity): macOS will ask for Keychain access after each rebuild"
fi
echo "Built $APP"
if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/Share Watching.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications"
fi
