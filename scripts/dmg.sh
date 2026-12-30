#!/bin/bash
# Builds build/Agentboard.dmg, for Apple silicon and Intel, with a window to drag the app
# to Applications. Needs internet access once, for the dmgbuild tool.
set -euo pipefail
cd "$(dirname "$0")/.."
UNIVERSAL=1 ./scripts/build.sh
tools=build/dmgtools
python3 -m venv "$tools"
"$tools/bin/pip" install --quiet --disable-pip-version-check dmgbuild==2.0.0
"$tools/bin/dmgbuild" -s scripts/dmg_settings.py Agentboard build/Agentboard.dmg
rm -rf "$tools"
echo "Built build/Agentboard.dmg"
