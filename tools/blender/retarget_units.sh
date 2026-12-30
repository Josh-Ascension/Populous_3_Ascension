#!/bin/sh
# Retarget the new brave's clips onto the five web-rigged units, then repair each
# result's hand weights (docs/ascension/units.md "The other units"). Inputs are the
# gitignored Meshy files under ascension/meshy/units_v1/; outputs land in
# units_v1/retargeted/<unit>.glb (mesh + skin + 17 actions), which bake_unit.sh bakes.
#   tools/blender/retarget_units.sh [units_v1 folder]
# Besides the brave's 17 clips each unit gets: the four idles of api_brave/brave_clips_c_idles.glb,
# the 22 free Mixamo FBX of ascension/mixamo/ (actions mx_<name>), and the Meshy text-to-motion
# FBX of api_brave (sm_pray, sm_spirit; sm_eat on the wild man) - docs/ascension/units.md "Mixamo
# and motion clips". The BRAVE himself (API rig) gets only those new ones, in brave_new.glb.
#   OUT=<dir> writes somewhere else; ONLY=<unit> runs one (brave included).
set -e
REPO=$(cd "$(dirname "$0")/../.." && pwd)
V1=${1:-$REPO/ascension/meshy/units_v1}
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
B=$V1/api_brave
OUT=${OUT:-$V1/retargeted}
MX=${MIXAMO:-$REPO/ascension/mixamo}
MXF=
for n in punch kick flinch push pushed push_out_building push_stop jump throw electrocuted paddle \
	cheer_a cheer_b cheer_c death pushups \
	preach_a getup drink kneel idle_stretch_arms idle_stretch_neck; do MXF="$MXF $MX/$n.fbx"; done
# The brave's wood-carry clips (Meshy text-to-motion, Prime): sm_carry_run, sm_carry_stand.
CARRY_RUN=${CARRY_RUN:-$REPO/ascension/meshy/brave_carry_walk_motion_v4/clip.fbx}
CARRY_STAND=${CARRY_STAND:-$REPO/ascension/meshy/brave_carry_stand_motion_v1/clip.fbx}
# Every unit's drowning (Meshy text-to-motion, Prime): sm_drown, a man panicking in deep water.
DROWN=${DROWN:-$REPO/ascension/meshy/drown_motion_v1/clip.fbx}
# The spy's juggling (SPY_JUGGLE, bank 92): Meshy text-to-motion, Prime, 4 s, three balls tossed in a loop: sm_juggle.
JUGGLE=${JUGGLE:-$REPO/ascension/meshy/spy_juggle_motion_v1/clip.fbx}
# The ten Meshy text-to-motion (Prime) deaths, ascension/meshy/death_motions_v1/<name>.fbx, retargeted as
# sm_d_<name> onto every unit that has a body to fall (docs/ascension/units.md "Death clips").
DEATHS=
for n in generic_back_thrown generic_back_stagger generic_knees_side generic_twist_face generic_crumple \
	lightning fire melee blast swarm; do DEATHS="$DEATHS d_${n#generic_}=${DEATH_DIR:-$REPO/ascension/meshy/death_motions_v1}/$n.fbx"; done
# The signature moves of the firewarrior, the preacher and the warrior: Meshy text-to-motion takes cut
# together by tools/blender/compose_unit_motions.py (docs/ascension/units.md "Signature moves").
. "$REPO/tools/blender/signature_clips.sh"
FIGHT=${FIGHT:-$REPO/ascension/meshy/fight_motions_v1/composed}
TMP=${TMPDIR:-/tmp}/retarget_units
mkdir -p "$OUT" "$TMP"
one() { # unit  source-glb  [extra fix_unit_hand_weights.py flags]
	u=$1; src=$2; shift 2
	[ -z "$ONLY" ] || [ "$ONLY" = "$u" ] || return 0
	eat=
	[ "$u" != wildman ] || eat="eat=$B/wildman_eat_motion.fbx"
	[ "$u" != spy ] || eat="juggle=$JUGGLE"
	bvh=
	for n in $(signature_takes "$u"); do bvh="$bvh $n=$FIGHT/$n.bvh"; done
	[ -z "$bvh" ] || bvh="--bvh $bvh"
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/retarget_unit_clips.py" -- \
		--src-rig "$B/brave_rigged.glb" --clips "$B/brave_clips_a.glb" "$B/brave_clips_b.glb" "$B/brave_clips_c_idles.glb" \
		--walk "$B/brave_walk.glb" --run "$B/brave_run.glb" \
		--mixamo $MXF --smpl pray="$B/brave_pray_motion.fbx" spirit="$B/spirit_rise_motion.fbx" drown="$DROWN" $DEATHS $eat $bvh \
		--target "$src" --out "$TMP/$u.glb" --report "$OUT/${u}_report.json"
	# the warrior's weights are his own (tools/blender/build_warrior.sh): nothing to repair
	[ "$u" != warrior ] || { mv "$TMP/$u.glb" "$OUT/$u.glb"; return 0; }
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/fix_unit_hand_weights.py" -- "$TMP/$u.glb" "$@"
	mv "$TMP/${u}_fixed.glb" "$OUT/$u.glb"
}
# ONLY=<unit> runs just that one. The warrior is the rigged model of tools/blender/build_warrior.sh.
A=$V1/animated
one warrior "${WARRIOR:-$V1/warrior_shieldbearer/rigged.glb}"
one preacher "$A/Meshy_AI_Turbaned_Desert_Warrior_20261103_animated_mixamo_All_animation_fixed.glb"
one wildman "$A/Meshy_AI_Caveborn_Titan_20261103_animated_mixamo_All_animation_fixed.glb"
one spy "$A/Meshy_AI_Hooded_Wanderer_Figure_Sheet_20261103_animated_mixamo_All_animation_fixed.glb"
one firewarrior "$A/Meshy_AI_Horned_Warlord_Figure_20261103_rerig.glb"
# The brave (the API rig itself): only the clips his own files do not already hold.
if [ -z "$ONLY" ] || [ "$ONLY" = brave ]; then
	"$BLENDER" -b --factory-startup --python "$REPO/tools/blender/retarget_unit_clips.py" -- \
		--src-rig "$B/brave_rigged.glb" --clips "$B/brave_clips_c_idles.glb" \
		--mixamo $MXF --smpl pray="$B/brave_pray_motion.fbx" spirit="$B/spirit_rise_motion.fbx" \
		carry_run="$CARRY_RUN" carry_stand="$CARRY_STAND" drown="$DROWN" $DEATHS \
		--target "$B/brave_rigged_fixed.glb" --out "$OUT/brave_new.glb" --report "$OUT/brave_new_report.json"
fi
