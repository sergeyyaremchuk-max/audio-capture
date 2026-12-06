#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dest="${1:-$PWD/build}"
mkdir -p "$dest"
dest="$(cd "$dest" && pwd)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
app="$stage/Audio Capture.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/ru.lproj"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/LAME"
Vendor/LAME/build-lame.sh "$app/Contents/Helpers/lame"
cp Vendor/LAME/{COPYING,LICENSE,NOTICE.txt,lame-4.0.tar.gz,build-lame.sh} "$app/Contents/Resources/LAME/"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for cpu in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -O -parse-as-library -target "$cpu-apple-macosx15.0" \
    -sdk "$sdk" -module-cache-path "${SWIFT_MODULECACHE_PATH:-$stage/cache}" Sources/*.swift -o "$stage/AudioCapture-$cpu"
done
lipo -create "$stage/AudioCapture-arm64" "$stage/AudioCapture-x86_64" -output "$app/Contents/MacOS/AudioCapture"
lipo "$app/Contents/MacOS/AudioCapture" -verify_arch arm64 x86_64
codesign --force --sign - --identifier local.audiocapture.recorder "$app"
codesign --verify --deep --strict "$app"
ditto "$app" "$dest/Audio Capture.app"
codesign --verify --deep --strict "$dest/Audio Capture.app"
echo "$dest/Audio Capture.app"

