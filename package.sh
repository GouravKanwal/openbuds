#!/bin/bash
# Builds RealmeBuds.app and wraps it in a drag-to-install disk image.
set -e
cd "$(dirname "$0")"

./build.sh

APP="build/RealmeBuds.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG="dist/RealmeBuds-$VERSION.dmg"
STAGE="build/dmg-stage"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE" dist

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"   # drag target

# Strip the quarantine flag so the local copy opens without a Gatekeeper prompt.
xattr -cr "$STAGE/RealmeBuds.app" 2>/dev/null || true

hdiutil create \
  -volname "RealmeBuds" \
  -srcfolder "$STAGE" \
  -ov -format UDZO \
  "$DMG" >/dev/null

rm -rf "$STAGE"
echo "packaged: $DMG  ($(du -h "$DMG" | cut -f1))"
