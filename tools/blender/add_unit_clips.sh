#!/bin/sh
# Add (or redo) the SIGNATURE MOVES of the firewarrior, the preacher and the warrior without
# re-baking everything else: retarget only their composed takes, bake only those clips, and
# append the rows to the unit's committed VAT (tools/append_unit_clips.py refuses unless the
# baked mesh is byte-identical, so every earlier row stays exactly as it was).
# docs/ascension/units.md "Signature moves".
#   tools/blender/add_unit_clips.sh warrior|firewarrior|preacher [units_v1 folder]
set -e
U=$1
REPO=$(cd "$(dirname "$0")/../.." && pwd)
V1=${2:-$REPO/ascension/meshy/units_v1}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
M=${FIGHT:-$REPO/ascension/meshy/fight_motions_v1/composed}
W=${WORK:-${TMPDIR:-/tmp}/add_unit_clips}/$U
A=$V1/animated
. "$REPO/tools/blender/signature_clips.sh"
case "$U" in
	warrior) SRC=${WARRIOR:-$V1/warrior_shieldbearer/rigged.glb}; FIX= ;;
	firewarrior) SRC=$A/Meshy_AI_Horned_Warlord_Figure_20261103_rerig.glb; FIX= ;;
	preacher) SRC=$A/Meshy_AI_Turbaned_Desert_Warrior_20261103_animated_mixamo_All_animation_fixed.glb; FIX= ;;
	*) echo "no signature moves for $U" >&2; exit 2 ;;
esac
rm -rf "$W"; mkdir -p "$W/bake"
BVH=
for n in $(signature_takes "$U"); do BVH="$BVH $n=$M/$n.bvh"; done
"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/retarget_unit_clips.py" -- \
	--src-rig "$V1/api_brave/brave_rigged.glb" --bvh $BVH --target "$SRC" --out "$W/$U.glb"
if [ "$U" = warrior ]; then cp "$W/$U.glb" "$W/${U}_fixed.glb"; else   # his weights need no repair
"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/fix_unit_hand_weights.py" -- "$W/$U.glb" $FIX
fi
G=$W/${U}_fixed.glb
STOWARG=; [ "$U" != warrior ] || STOWARG="--stow $REPO/tools/blender/warrior_stow.json"
"$BLENDER" -b --python-exit-code 1 --python "$REPO/tools/blender/bake_unit_vat.py" -- --unit "$U" --rig "$G" --tris 3300 \
	$(signature_clips "$U" "$G") $STOWARG --samples 24 --tex 1024 --out "$W/bake" \
	${PREVIEW:+--preview "$PREVIEW" --preview-size 120}
python3 "$REPO/tools/append_unit_clips.py" "$U" "$W/bake" "$REPO/ascension_data/units"
[ "$U" != preacher ] || python3 "$REPO/tools/unit_book_anchors.py" "$REPO/ascension_data/units"
[ "$U" != warrior ] || python3 "$REPO/tools/regrip_sword.py" "$REPO/ascension_data/units"
