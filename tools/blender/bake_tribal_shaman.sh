#!/bin/sh
# Bake one TRIBAL SHAMAN (docs/ascension/units.md "The tribal shamans") into
# ascension_data/units/shaman_<tribe>.*: blue | red | yellow | green.
#   tools/blender/bake_tribal_shaman.sh red [/path/to/shamans_v1]
# Inputs are the gitignored Meshy files: shamans_v1/retargeted/shaman_<tribe>.glb
# (tools/blender/retarget_shamans.sh: 50 actions, hand weights repaired) and
# shamans_v1/staff_<tribe>.glb. Blue's is ours, modelled from the intro film:
# tools/blender/make_blue_staff.py writes staff_blue.glb.
# Step 1 (prep_shaman_staff.py) decimates and bakes the staff and puts it in her
# right fist; step 2 is the brave's VAT baker with the shaman's clips.
#   ONLY-style env: PREVIEW=sheet.png adds a contact sheet; STAFF=<glb> overrides
#   the staff; TMP=<dir> holds the prep's intermediates; OUT=<dir> bakes somewhere
#   other than ascension_data/units (to look first); PREP_FLAGS replaces the prep's
#   staff-fit flags (--head-scale, --abduct, --abduct-clear, --staff-height ...);
#   VAT_STAFF_CHECK=1 prints the staff's nearest approach to her body per clip.
# `+upright` turns her wrist each sample so the staff stands vertical (every clip
# where she holds it up: stand, walk, run, cast, pray); the falling, swimming,
# swinging clips leave the staff swinging with the arm. Her pray is the Meshy
# text-to-motion kneeling worship (sm_pray), her cast the Meshy text-to-motion
# crouch, hop and arms-out hold (sm_cast, shaman_cast_motion_v2: frames 0-62 of the 24 fps resample, the crouch, hop, landing and hold before the arms come down); punch, kick, electric are the Mixamo clips
# of bake_unit.sh's set, sac_charge / sac_cast the Meshy text-to-motion Sacrifice stages (shaman_sac_charge_motion_v1: 4 s, staff raised overhead and held while she leans back, arms wide, onto her toes; shaman_sac_cast_motion_v1: 3 s, the staff driven down in front with a small hop, held; whole clips, +upright keeps the staff vertical, +feet puts her feet at the floor), spirit the rising-spirit clip (baked, not yet drawn). `!once` marks a one-shot.
# Which engine bank plays which clip: shaman_<tribe>_clips.json
# (tools/make_shaman_clip_tables.py writes the four).
set -e
T=$1
REPO=$(cd "$(dirname "$0")/../.." && pwd)
V1=${2:-$REPO/ascension/meshy/shamans_v1}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
TMP=${TMP:-${TMPDIR:-/tmp}/bake_shaman}
mkdir -p "$TMP"
G=$V1/retargeted/shaman_$T.glb
if [ -z "$STAFF" ]; then
	STAFF=$V1/staff_$T.glb
	if [ "$T" = blue ] && [ ! -f "$STAFF" ]; then
		"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/make_blue_staff.py" -- "$STAFF"
	fi
fi
# The staff's fit (docs/ascension/units.md "Holding the staff clear"): 0.76 of her
# height (its head stays below her headdress), her staff arm swung out from the
# torso at least 25 degrees and as much more as it takes (to 65) to keep the staff
# 3 cm clear of her body sample by sample. PREP_FLAGS (even empty) replaces these.
if [ -z "${PREP_FLAGS+x}" ]; then
	PREP_FLAGS="--staff-height 0.76 --abduct 25 --abduct-clear 3 --abduct-max 65 --lean-max 48"
fi
RIG=$TMP/shaman_${T}_staff.glb
ATLAS=$TMP/shaman_${T}_atlas.png
"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/prep_shaman_staff.py" -- \
	--rig "$G" --staff "$STAFF" --name "shaman_$T" \
	--out-rig "$RIG" --out-albedo "$ATLAS" $PREP_FLAGS
"$BLENDER" -b --factory-startup --python-exit-code 1 --python "$REPO/tools/blender/bake_unit_vat.py" -- \
	--unit "shaman_$T" --rig "$RIG" --upright "$RIG.json" --no-mask \
	--clip "stand=$G#mx_shaman_idle+idle=4.15+feet%40+upright" \
	--clip "walk=$G#Walk+feet+upright" \
	--clip "run=$G#Run+feet+upright" \
	--clip "cast=$G#sm_cast@0-62+feet+upright+armsout+hop=0.28%48!once" \
	--clip "pray=$G#sm_pray+knees%16+upright!once" \
	--clip "punch=$G#mx_punch%10!once" \
	--clip "kick=$G#mx_kick%10!once" \
	--clip "electric=$G#mx_electrocuted@1-80%10" \
	--clip "spirit=$G#sm_spirit+ground%8" \
	--clip "slash=$G#Charged_Slash!once" \
	--clip "die=$G#dying!once" \
	--clip "fly=$G#Fall1" \
	--clip "knocked=$G#falling_down!once" \
	--clip "swim=$G#Swim" \
	--clip "sac_charge=$G#sm_sac_charge+feet+upright+armsout%30!once" \
	--clip "sac_cast=$G#sm_sac_cast+feet+upright%24!once" \
	--clip "shock_cast=$G#mx_shockwave_cast%24!once" \
	--clip "drown=$G#sm_drown@40-60+ground%20" \
	--albedo "$ATLAS" \
	--tris 8000 --samples 24 --tex 2048 \
	--out "${OUT:-$REPO/ascension_data/units}" \
	${PREVIEW:+--preview "$PREVIEW" --preview-size 140}
