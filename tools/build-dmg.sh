#!/bin/bash
# Build the universal Release app and package it as dist/Respite.dmg.
# Used by CI and for local builds; needs only Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."

WORK=$(mktemp -d "${TMPDIR:-/tmp}/respite-build.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

echo "Building…"
if ! xcodebuild -project Respite.xcodeproj -scheme Respite -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$WORK/dd" build > "$WORK/build.log" 2>&1; then
  grep -E 'error:' "$WORK/build.log" || tail -60 "$WORK/build.log"
  exit 1
fi

APP="$WORK/dd/Build/Products/Release/Respite.app"
codesign --verify --deep --strict "$APP"
for arch in arm64 x86_64; do
  lipo "$APP/Contents/MacOS/Respite" -verify_arch "$arch" || { echo "missing architecture: $arch"; exit 1; }
done

mkdir "$WORK/dmg"
cp -R "$APP" "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
mkdir -p dist
# hdiutil can fail with "Resource busy" on busy CI machines; retry a few times.
for attempt in 1 2 3; do
  hdiutil create -volname Respite -srcfolder "$WORK/dmg" -format UDZO -ov dist/Respite.dmg && break
  [ "$attempt" = 3 ] && exit 1
  sleep 5
done
hdiutil verify -quiet dist/Respite.dmg
(cd dist && shasum -a 256 Respite.dmg > Respite.dmg.sha256)

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
echo "dist/Respite.dmg — version $VERSION"
