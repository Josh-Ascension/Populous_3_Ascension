#!/bin/sh
# Retarget the new brave's clips onto the four web-rigged tribal shamans, then repair
# each result's hand weights (docs/ascension/units.md "The shamans"). Inputs are the
# gitignored Meshy files under ascension/meshy/shamans_v1/; outputs land in
# shamans_v1/retargeted/shaman_<tribe>.glb (mesh + skin + 51 actions: the 16 + Charged_Spell_Cast, the 4 idles, Walk, Run, the 26 Mixamo,
# sm_pray, sm_spirit, sm_cast, sm_drown, sm_sac_charge, sm_sac_cast). sm_cast is her spell cast: a Meshy text-to-motion (Prime) clip,
# ascension/meshy/shaman_cast_motion_v2/clip.fbx (3 s): she crouches, hops up flinging both arms out to the sides, lands and holds them out (the original's FSHAMEN_CAST).
#   tools/blender/retarget_shamans.sh [shamans_v1 folder]
#   ONLY=blue tools/blender/retarget_shamans.sh      # one tribe
#   OUT=/some/dir tools/blender/retarget_shamans.sh  # write somewhere else (A/B runs)
# sm_sac_charge / sm_sac_cast are her Sacrifice stages: Meshy Prime motions shaman_sac_charge_motion_v1 (4 s: staff raised overhead,
# leaning back, arms wide, rising onto her toes) and shaman_sac_cast_motion_v1 (3 s: the staff driven down in front with a small hop, held).
# Raw (pre-repair) retargets are kept in $TMP/shaman_<tribe>.glb.
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
V1=${1:-$REPO/ascension/meshy/shamans_v1}
B=${BRAVE:-$REPO/ascension/meshy/units_v1/api_brave}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
OUT=${OUT:-$V1/retargeted}
MX=${MIXAMO:-$REPO/ascension/mixamo}
CAST=${CAST:-$REPO/ascension/meshy/shaman_cast_motion_v2/clip.fbx}
DROWN=${DROWN:-$REPO/ascension/meshy/drown_motion_v1/clip.fbx}
SACC=${SACC:-$REPO/ascension/meshy/shaman_sac_charge_motion_v1/clip.fbx}
SACA=${SACA:-$REPO/ascension/meshy/shaman_sac_cast_motion_v1/clip.fbx}
MXF=
for n in punch kick flinch push pushed push_out_building push_stop jump throw electrocuted paddle \
	cheer_a cheer_b cheer_c death pushups \
	preach_a getup drink kneel idle_stretch_arms idle_stretch_neck \
	shockwave_cast shaman_idle; do MXF="$MXF $MX/$n.fbx"; done
TMP=${TMP:-${TMPDIR:-/tmp}/retarget_shamans}
mkdir -p "$OUT" "$TMP"
one() { # tribe  [extra fix_unit_hand_weights.py flags]
	t=$1; shift
	[ -z "$ONLY" ] || [ "$ONLY" = "$t" ] || return 0
	u=shaman_$t
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/retarget_unit_clips.py" -- \
		--src-rig "$B/brave_rigged.glb" --clips "$B/brave_clips_a.glb" "$B/brave_clips_b.glb" "$B/brave_cast.glb" "$B/brave_clips_c_idles.glb" \
		--walk "$B/brave_walk.glb" --run "$B/brave_run.glb" \
		--mixamo $MXF --smpl pray="$B/brave_pray_motion.fbx" spirit="$B/spirit_rise_motion.fbx" cast="$CAST" drown="$DROWN" sac_charge="$SACC" sac_cast="$SACA" \
		--target "$V1/$u.glb" --out "$TMP/$u.glb" --report "$OUT/${u}_report.json"
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/fix_unit_hand_weights.py" -- "$TMP/$u.glb" "$@"
	mv "$TMP/${u}_fixed.glb" "$OUT/$u.glb"
}
# Blue wears a gourd on a cord at her right hip, beside the hand that rests there, and a
# loose front and back skirt on unanimated bones: --hip-props auto keeps the gourd off
# the hand and hangs the skirt from the hips and thighs (docs/ascension/units.md).
# The others were fine without it, so they keep their exact bytes.
one yellow
one red
one green
one blue --hip-props auto
