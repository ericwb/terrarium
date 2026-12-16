#!/bin/bash
# Checks a built Terrarium.app: architecture, signature, entitlement, document types.
#   scripts/verify-app.sh build/arm64/Terrarium.app arm64
set -euo pipefail
APP="$1"; ARCH="$2"
BIN="$APP/Contents/MacOS/Terrarium"

archs="$(lipo -archs "$BIN")"
[ "$archs" = "$ARCH" ] || { echo "expected $ARCH binary, got: $archs" >&2; exit 1; }
codesign --verify --strict --verbose=1 "$APP"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q com.apple.security.virtualization \
  || { echo "missing com.apple.security.virtualization entitlement" >&2; exit 1; }
plutil -lint "$APP/Contents/Info.plist" >/dev/null
for t in local.terrarium.vm local.terrarium.container; do
  plutil -p "$APP/Contents/Info.plist" | grep -q "\"$t\"" || { echo "Info.plist lacks $t" >&2; exit 1; }
done
echo "OK: $APP is a signed $ARCH build ($(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist"))"
