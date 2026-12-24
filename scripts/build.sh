#!/bin/bash
# Builds Terrarium.app, signs it with the virtualization entitlement, and
# registers it with Launch Services so Finder opens .terra files.
#
#   scripts/build.sh                 # this Mac's architecture → build/Terrarium.app
#   scripts/build.sh install         # same, then copy to ~/Applications
#   ARCH=x86_64 scripts/build.sh     # Intel build on Apple silicon → build/x86_64/Terrarium.app
#   (cross-architecture builds, and all builds on CI, go to build/<arch>/)
#
# Environment:
#   ARCH           arm64 | x86_64 (default: this Mac's)
#   VERSION        sets CFBundleShortVersionString, e.g. 0.2.0 (default: Info.plist's)
#   SIGN_IDENTITY  codesigning identity (default: ad-hoc "-")
#   NO_REGISTER=1  skip Launch Services registration (set automatically on CI)
set -euo pipefail
cd "$(dirname "$0")/.."

NATIVE="$(uname -m)"
ARCH="${ARCH:-$NATIVE}"
case "$ARCH" in arm64|x86_64) ;; *) echo "ARCH must be arm64 or x86_64" >&2; exit 1 ;; esac

# Native builds keep the familiar path; explicit cross builds get their own folder.
if [ "$ARCH" != "$NATIVE" ] || [ -n "${CI:-}" ]; then
  OUT="build/$ARCH"
else
  OUT="build"
fi

[ -f Resources/Terrarium.icns ] || swift scripts/make-icons.swift

swift build -c release --arch "$ARCH"
BIN="$(swift build -c release --arch "$ARCH" --show-bin-path)"
APP="$OUT/Terrarium.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Terrarium" "$APP/Contents/MacOS/Terrarium"
# macOS picks the look of windows and controls by the SDK an app was built with.
# Some SwiftPM versions record the minimum macOS there instead, which gets the
# app the old look with mismatched colors: record the real one.
EXE="$APP/Contents/MacOS/Terrarium"
SDK="$(xcrun --sdk macosx --show-sdk-version)"
MINOS="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
if ! xcrun vtool -show-build "$EXE" | grep -q "sdk $SDK\$"; then
  xcrun vtool -set-build-version macos "$MINOS" "$SDK" -replace -output "$EXE.new" "$EXE" 2>/dev/null
  chmod +x "$EXE.new"
  mv "$EXE.new" "$EXE"
fi
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/*.icns "$APP/Contents/Resources/"
[ -d Resources/Logos ] || swift scripts/make-logos.swift
cp -R Resources/Logos "$APP/Contents/Resources/Logos"
cp -R Resources/Desktops "$APP/Contents/Resources/Desktops"
# SwiftPM resource bundles (SwiftTerm ships none today, but be future-proof)
find "$BIN" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$APP/Contents/Resources/" \;

if [ -n "${VERSION:-}" ]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
else
  # No release version: a development build, which skips automatic update checks.
  plutil -replace TerrariumDevelopmentBuild -bool true "$APP/Contents/Info.plist"
fi
if [ -n "${BUILD_NUMBER:-}" ]; then
  plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# Ad-hoc signature is enough to run VMs on your own Mac.
codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime \
  --entitlements Resources/Terrarium.entitlements "$APP"

if [ "${1:-}" = "install" ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Terrarium.app
  cp -R "$APP" ~/Applications/Terrarium.app
  APP=~/Applications/Terrarium.app
fi

if [ -z "${NO_REGISTER:-}" ] && [ -z "${CI:-}" ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
  echo "Built and registered $APP ($ARCH)"
else
  echo "Built $APP ($ARCH)"
fi
