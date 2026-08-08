#!/usr/bin/env bash
# Wraps the SPM build output into a real double-clickable Guzzler.app.
#
# Day-to-day iteration doesn't need this — `swift run Guzzler` is faster and
# already suppresses the Dock icon via NSApp.setActivationPolicy(.accessory).
# This script exists for producing a real bundle to sanity-check bundle
# behavior (LSUIElement, icon, etc.) end to end.
set -euo pipefail

CONFIG="${1:-debug}" # debug|release
APP_NAME="Guzzler"
BUNDLE_ID="com.austinhermann.guzzler"
MIN_SYSTEM_VERSION="13.0"
VERSION="0.1.0"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT/dist/$APP_NAME.app"
ZIP_PATH="$ROOT/dist/$APP_NAME-$VERSION.zip"

swift build --package-path "$ROOT" -c "$CONFIG"
BIN_DIR="$(swift build --package-path "$ROOT" -c "$CONFIG" --show-bin-path)"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_SYSTEM_VERSION</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "Built $APP_DIR — run with: open \"$APP_DIR\""

# `ditto --keepParent` zips the bundle *itself*, not its contents — a plain
# `zip -r . Guzzler.app` (or Finder's "Compress") run from inside the bundle
# produces a zip with Contents/ at the top level and no Guzzler.app to drag
# to /Applications. ditto also skips the __MACOSX/ cruft and preserves
# symlinks/bundle metadata that a bare `zip` can mangle.
rm -f "$ZIP_PATH"
ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"
echo "Packaged $ZIP_PATH — sha256: $(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
