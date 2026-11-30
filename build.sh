#!/bin/sh
# Builds build/Touchbar Claude.app
set -e
cd "$(dirname "$0")"
APP="build/Touchbar Claude.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/TouchbarClaude" Sources/*.swift -framework Cocoa
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Touchbar Claude</string>
  <key>CFBundleDisplayName</key><string>Touchbar Claude</string>
  <key>CFBundleIdentifier</key><string>com.touchbarclaude.app</string>
  <key>CFBundleExecutable</key><string>TouchbarClaude</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>10.15</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP"

# Touchbar Claude Assist (Sources/Assist): presses buttons in the Claude app for the Touch Bar.
# Rebuilt only when its source changes: macOS ties its Accessibility permission to the exact
# build, so leaving it alone keeps the permission you granted.
ASSIST="build/Touchbar Claude Assist.app"
SUM=$(shasum Sources/Assist/main.swift | cut -c1-16)
if [ "$(cat "$ASSIST/Contents/Resources/source.sum" 2>/dev/null)" != "$SUM" ]; then
  rm -rf "$ASSIST"
  mkdir -p "$ASSIST/Contents/MacOS" "$ASSIST/Contents/Resources"
  swiftc -O -o "$ASSIST/Contents/MacOS/TouchbarClaudeAssist" Sources/Assist/main.swift -framework Cocoa -framework ApplicationServices
  cat > "$ASSIST/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Touchbar Claude Assist</string>
  <key>CFBundleDisplayName</key><string>Touchbar Claude Assist</string>
  <key>CFBundleIdentifier</key><string>com.touchbarclaude.assist</string>
  <key>CFBundleExecutable</key><string>TouchbarClaudeAssist</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>10.15</string>
</dict></plist>
PLIST
  echo "$SUM" > "$ASSIST/Contents/Resources/source.sum"
  codesign --force --sign - "$ASSIST" >/dev/null 2>&1 || true
  echo "Built $ASSIST (grant it Accessibility again if you had)"
fi
