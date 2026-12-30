#!/bin/bash
# Builds Agentboard on this Mac, puts it in Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")"
id=io.github.dathomas207.agentboard
if [ "$(uname)" != Darwin ]; then echo "Agentboard runs on macOS."; exit 1; fi
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's command line tools are needed. Run: xcode-select --install"
  echo "When that finishes, run ./install.sh again."
  exit 1
fi
./scripts/build.sh
folder=/Applications
[ -w "$folder" ] || { folder="$HOME/Applications"; mkdir -p "$folder"; }
target="$folder/Agentboard.app"
# Never replace a different app that happens to have the same name.
if [ -e "$target" ] && [ "$(defaults read "$target/Contents/Info" CFBundleIdentifier 2>/dev/null || true)" != "$id" ]; then
  target="$folder/Agentboard Desktop.app"
fi
osascript -e "if application id \"$id\" is running then quit application id \"$id\"" >/dev/null 2>&1 || true
sleep 1
rm -rf "$target"
cp -R build/Agentboard.app "$target"
echo "Installed $target"
open "$target"
