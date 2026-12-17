#!/bin/zsh
# Builds build/AudioEQ.app and build/AudioEQMic.driver
set -euo pipefail
cd "$(dirname "$0")"
OUT=build
rm -rf "$OUT" && mkdir -p "$OUT"

# Signing identity: first local "Apple Development" one, else ad-hoc.
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')
IDENTITY=${IDENTITY:--}
echo "Signature : $IDENTITY"

echo "→ Pilote"
DRV="$OUT/AudioEQMic.driver"
mkdir -p "$DRV/Contents/MacOS"
clang -Wall -Wextra -O2 -arch arm64 -arch x86_64 -mmacosx-version-min=14.2 -bundle \
  -framework CoreAudio -framework CoreFoundation \
  Driver/AudioEQMic/AudioEQMic.c -o "$DRV/Contents/MacOS/AudioEQMic"
cp Driver/AudioEQMic/Info.plist "$DRV/Contents/Info.plist"
# Version = hash of the driver sources, so the app can tell when the installed copy is stale.
DRV_VERSION=$(cat Driver/AudioEQMic/AudioEQMic.c Driver/AudioEQMic/Info.plist | shasum | cut -c1-12)
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $DRV_VERSION" "$DRV/Contents/Info.plist"
codesign --force --sign "$IDENTITY" "$DRV"

echo "→ App"
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/AudioEQ
APP="$OUT/AudioEQ.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AudioEQ"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R "$DRV" "$APP/Contents/Resources/"
codesign --force --sign "$IDENTITY" --options runtime --entitlements Resources/AudioEQ.entitlements "$APP"

echo "OK : $APP et $DRV"
