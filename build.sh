#!/bin/bash
# Builds RealmeBuds.app (menu bar, Liquid Glass). Ad-hoc signed, unsandboxed.
set -e
cd "$(dirname "$0")"
APP="build/RealmeBuds.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>RealmeBuds</string>
  <key>CFBundleIdentifier</key><string>local.realmebuds.menubar</string>
  <key>CFBundleName</key><string>RealmeBuds</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleIconFile</key><string>RealmeBuds</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Controls your paired realme earbuds.</string>
</dict>
PLIST
echo "</plist>" >> "$APP/Contents/Info.plist"

# Artwork: menu bar template glyph, app icon, and the optional product render.
cp assets/menubar.png       "$APP/Contents/Resources/" 2>/dev/null || true
cp assets/RealmeBuds.icns   "$APP/Contents/Resources/" 2>/dev/null || true
cp assets/product.png       "$APP/Contents/Resources/" 2>/dev/null || true

swiftc -O -swift-version 5 \
  -framework IOBluetooth -framework SwiftUI -framework AppKit \
  -o "$APP/Contents/MacOS/RealmeBuds" \
  src/app/BudsProtocol.swift src/app/BudsController.swift src/app/BudsApp.swift

codesign -s - -f "$APP" >/dev/null 2>&1
echo "built: $APP"
