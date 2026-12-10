#!/bin/bash
# Packs dist-mac/Murah Player.app into dist-mac/Murah-Player-<version>.dmg with an Applications link.
# Run scripts/bundle.sh first.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist-mac/Murah Player.app"
[ -d "$APP" ] || { echo "no app at $APP (run scripts/bundle.sh)" >&2; exit 1; }

VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
DMG="$ROOT/dist-mac/Murah-Player-$VERSION.dmg"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Murah Player.app"
ln -s /Applications "$STAGE/Applications"

# hdiutil on GitHub's macOS runners intermittently fails with "Resource busy"; a retry clears it.
for attempt in 1 2 3; do
    hdiutil create -quiet -ov -volname "Murah Player" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG" && break
    [ "$attempt" -lt 3 ] || exit 1
    sleep 5
done
echo "Built $DMG ($(du -h "$DMG" | awk '{print $1}'))"
