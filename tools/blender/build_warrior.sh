#!/bin/sh
# The Ascension warrior's model from Meshy's original: light version, rig, shield, sword (SWORD=<glb> for another), texture.
# Writes <workdir>/rigged.glb, which retarget_units.sh gives the moves (WARRIOR=<that file>).
#   tools/blender/build_warrior.sh <workdir> [original.glb]
# docs/ascension/units.md "The warrior".
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
R=$REPO/tools/blender/warrior
W=$(mkdir -p "$1" && cd "$1" && pwd)
SRC=${2:-$REPO/ascension/meshy/warrior_shieldbearer_v1/Meshy_AI_Shieldbearer_Warrior_20261228_texture.glb}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
b() { "$BLENDER" -b --factory-startup --python-exit-code 1 -P "$@"; }
b "$R/mid.py" -- "$SRC" "$W"
python3 "$R/high.py" "$SRC" "$W"
cp "${SWORD:-$REPO/ascension/meshy/warrior_shieldbearer_v1/sword_d.glb}" "$W/sword.glb"
b "$R/build.py" -- "$W"
python3 "$R/paint.py" "$W"
b "$R/export.py" -- "$W"
