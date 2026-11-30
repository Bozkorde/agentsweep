#!/bin/bash
# Builds build/AgentSweep.app (menu-bar only, ad-hoc signed) from the Swift package.
# A real bundle is needed for local notifications. Nothing is installed or uploaded.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --product AgentSweepApp
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
APP="build/AgentSweep.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/AgentSweepApp" "$APP/Contents/MacOS/AgentSweep"
cp -R "$BIN/AgentSweep_AgentSweepCore.bundle" "$APP/Contents/Resources/"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0.1.0)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>org.agentsweep.AgentSweep</string>
  <key>CFBundleName</key><string>AgentSweep</string>
  <key>CFBundleDisplayName</key><string>AgentSweep</string>
  <key>CFBundleExecutable</key><string>AgentSweep</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License, AgentSweep contributors</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP/Contents/Resources/AgentSweep_AgentSweepCore.bundle" >/dev/null 2>&1 || true
codesign --force --sign - "$APP"
echo "Built $APP"
