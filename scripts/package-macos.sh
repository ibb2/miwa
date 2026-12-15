#!/bin/zsh

set -euo pipefail

VERSION=$(bun -e 'console.log(require("./app.json").expo.version)')
DMG="macos/build/Miwa-$VERSION.dmg"
STAGING="macos/build/dmg-staging"
MOUNT="miwa-dmg-verify"

echo "Building Miwa Release..."
if [[ "${1:-}" == "--rn" ]]; then
  APP="macos/build/Build/Products/Release/Miwa.app"
  xcodebuild -workspace macos/Miwa.xcworkspace -scheme Miwa-macOS -configuration Release -derivedDataPath macos/build -allowProvisioningUpdates
else
  BUILD=$(cd desktop && bun exact.mjs mac --release --json)
  APP=$(bun -e 'console.log(JSON.parse(process.argv[1]).path)' "$BUILD")
fi
codesign --verify --deep --strict "$APP"

rm -f "$DMG"
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

hdiutil create -volname "Miwa $VERSION" -srcfolder "$STAGING" -format UDZO -o "$DMG" >/dev/null
rm -rf "$STAGING"

hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "/tmp/$MOUNT" >/dev/null
codesign -v "/tmp/$MOUNT/Miwa.app"
diskutil eject "/tmp/$MOUNT" >/dev/null

echo "Packaged $DMG"
