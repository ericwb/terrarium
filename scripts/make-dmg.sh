#!/bin/bash
# Packages a built Terrarium.app into a compressed, drag-to-install disk image
# with the usual layout: Terrarium.app on the left, an arrow, and an Applications
# shortcut on the right, in a fixed window without toolbar or sidebar.
#   scripts/make-dmg.sh build/arm64/Terrarium.app Terrarium-0.1.0-arm64.dmg
# The layout is written by dmgbuild (no Finder scripting, so it works headless in
# CI), installed on first use into build/.dmgbuild-venv.
set -euo pipefail
APP="$1"; DMG="$2"
VOLNAME="${VOLNAME:-Terrarium}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENV="$ROOT/build/.dmgbuild-venv"
DMGBUILD_VERSION=2.0.0

if [ ! -x "$VENV/bin/dmgbuild" ] || ! "$VENV/bin/dmgbuild" --help >/dev/null 2>&1; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==$DMGBUILD_VERSION"
fi

rm -f "$DMG"
"$VENV/bin/dmgbuild" -s "$ROOT/scripts/dmg-settings.py" \
  -D app="$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")" -D root="$ROOT" \
  "$VOLNAME" "$DMG" >/dev/null
hdiutil verify -quiet "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
