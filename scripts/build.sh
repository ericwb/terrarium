#!/bin/bash
# Builds build/Terrarium.app, signs it with the virtualization entitlement, and
# registers it with Launch Services so Finder opens .terrarium/.terrariumctr files.
#   scripts/build.sh            # release build
#   scripts/build.sh install    # also copy to ~/Applications
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f Resources/Terrarium.icns ] || swift scripts/make-icons.swift

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=build/Terrarium.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Terrarium" "$APP/Contents/MacOS/Terrarium"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/*.icns "$APP/Contents/Resources/"
# SwiftPM resource bundles (SwiftTerm ships none today, but be future-proof)
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

# Ad-hoc signature is enough to run VMs on your own Mac.
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime \
  --entitlements Resources/Terrarium.entitlements "$APP"

if [ "${1:-}" = "install" ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Terrarium.app
  cp -R "$APP" ~/Applications/Terrarium.app
  APP=~/Applications/Terrarium.app
fi

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
echo "Built and registered $APP"
