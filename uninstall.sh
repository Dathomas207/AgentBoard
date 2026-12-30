#!/bin/bash
# Removes the agent hooks and the app. Your tasks and settings stay in
# ~/Library/Application Support/Agentboard until you delete that folder.
set -euo pipefail
cd "$(dirname "$0")"
id=io.github.dathomas207.agentboard
/usr/bin/python3 app/agentfeed.py uninstall
osascript -e "if application id \"$id\" is running then quit application id \"$id\"" >/dev/null 2>&1 || true
for app in "/Applications/Agentboard.app" "/Applications/Agentboard Desktop.app" "$HOME/Applications/Agentboard.app" "$HOME/Applications/Agentboard Desktop.app"; do
  if [ "$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)" = "$id" ]; then rm -rf "$app"; echo "Removed $app"; fi
done
