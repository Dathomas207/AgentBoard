#!/bin/bash
# Builds build/Agentboard.app. Needs Apple's command line tools: xcode-select --install
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Agentboard.app
rm -rf build && mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/icon.iconset
# UNIVERSAL=1 builds for Apple silicon and Intel.
archs=$(uname -m); [ -z "${UNIVERSAL:-}" ] || archs="arm64 x86_64"
parts=()
for arch in $archs; do
  xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos14.0" app/main.swift -o "build/Agentboard-$arch"
  parts+=("build/Agentboard-$arch")
done
lipo -create "${parts[@]}" -output "$app/Contents/MacOS/Agentboard"
rm "${parts[@]}"
cp app/Info.plist "$app/Contents/Info.plist"
cp app/agentfeed.py "$app/Contents/Resources/"
cp -R web "$app/Contents/Resources/web"
for size in 16 32 128 256 512; do
  sips -z $size $size app/icon.png --out "build/icon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) app/icon.png --out "build/icon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$app/Contents/Resources/Agentboard.icns"
rm -rf build/icon.iconset
codesign --force --sign - "$app"
echo "Built $app"
