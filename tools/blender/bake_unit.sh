#!/bin/sh
# Bake a RETARGETED unit (tools/blender/retarget_units.sh) into ascension_data/units/
# with the brave's clip set (same sub-ranges as bake_brave.sh), for the units that
# share the brave's state table: warrior, preacher, wildman, spy, firewarrior.
#   tools/blender/bake_unit.sh warrior [/path/to/units_v1/retargeted]
# EXTRA adds the unit's own clips beyond the brave's set, e.g.
#   EXTRA='--clip slash=@#Charged_Slash!once' tools/blender/bake_unit.sh warrior
# where @ stands for the unit's retargeted glb.
# (the warrior's: EXTRA='--clip slash=@#Charged_Slash!once --clip guard=@#Combat_Stance')
# TAIL is EXTRA's twin that lands after the drowning (the last built-in clip), so adding a clip
# moves no earlier VAT row, e.g. TAIL='--clip juggle=@#sm_juggle+ground%24' for the spy.
# The unit's own texture is used as it comes; the tribe mask is the blue cloth the
# baker finds by the hut's blueness rule.
set -e
UNIT=$1
REPO=$(cd "$(dirname "$0")/../.." && pwd)
SRC=${2:-$REPO/ascension/meshy/units_v1/retargeted}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
G=$SRC/$UNIT.glb
# the Mixamo / Meshy-motion clips (and the new pray), NEWCLIPS
. "$REPO/tools/blender/new_unit_clips.sh"
. "$REPO/tools/blender/signature_clips.sh"
# The warrior's shield and sword go on his back and hip for the PRAY (tools/blender/warrior_stow.json,
# docs/ascension/units.md "The warrior's pray"); STOW=off bakes the earlier hands-up props.
STOWARG=
if [ "$UNIT" = warrior ] && [ "${STOW:-on}" != off ]; then
	STOWARG="--stow $REPO/tools/blender/warrior_stow.json"
fi
"$BLENDER" -b --python "$REPO/tools/blender/bake_unit_vat.py" -- \
	--unit "$UNIT" --rig "$G" --tris 3300 \
	--clip "stand=$G#Idle" \
	--clip "run=$G#Run" \
	--clip "chop=$G#Axe@80-112" \
	--clip "hammer=$G#Hammer@6-41" \
	--clip "carry=$G#Carry@6-58" \
	--clip "die=$G#dying!once" \
	--clip "fly=$G#Fall1" \
	--clip "knocked=$G#falling_down!once" \
	--clip "swim=$G#Swim" \
	--clip "sit=$G#Sit" \
	$(printf %s "$NEWCLIPS" | sed 's/sm_pray+ground/sm_pray+ground+stow/') \
	$STOWARG \
	$(printf %s "$EXTRA" | sed "s#=@#=$G#g") \
	$DROWNCLIP \
	$(printf %s "$TAIL" | sed "s#=@#=$G#g") \
	$DEATHCLIPS \
	$(signature_clips "$UNIT" "$G") \
	--samples 24 --tex 1024 \
	--out "${OUT:-$REPO/ascension_data/units}" \
	${PREVIEW:+--preview "$PREVIEW" --preview-size 120}
# his open book follows the hand of the rows just baked
[ "$UNIT" != preacher ] || python3 "$REPO/tools/unit_book_anchors.py" "${OUT:-$REPO/ascension_data/units}"
# the warrior's sword turns in his fist for his lunge
[ "$UNIT" != warrior ] || python3 "$REPO/tools/regrip_sword.py" "${OUT:-$REPO/ascension_data/units}"
