#!/bin/bash
# Packages a built Terrarium.app into a compressed, drag-to-install disk image:
# the window shows Terrarium.app next to an Applications shortcut.
#   scripts/make-dmg.sh build/arm64/Terrarium.app Terrarium-0.1.0-arm64.dmg
set -euo pipefail
APP="$1"; DMG="$2"
VOLNAME="${VOLNAME:-Terrarium}"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Terrarium.app"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create -quiet -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ \
  -format UDZO -imagekey zlib-level=9 -ov "$DMG"
hdiutil verify -quiet "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
