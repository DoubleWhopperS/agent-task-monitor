#!/bin/bash
# Builds build/AgentTaskMonitor.app: a menu bar app (LSUIElement, no Dock icon), signed ad hoc.
# The app icon is drawn by the app's own code (AppIconView) and turned into AppIcon.icns here.
# usage: scripts/build-app.sh   (then: open build/AgentTaskMonitor.app)
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

APP=build/AgentTaskMonitor.app
VERSION=0.1.0

swift build -c release --product AgentTaskMonitor
BIN="$(swift build -c release --show-bin-path)/AgentTaskMonitor"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AgentTaskMonitor"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
"$BIN" --render-icon "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>AgentTaskMonitor</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>io.github.doublewhoppers.AgentTaskMonitor</string>
    <key>CFBundleName</key><string>Agent Task Monitor</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP"
echo "built $APP"
