#!/usr/bin/env bash
# A SAVED GAME MUST CARRY THE WHOLE GAME: save, load, and the next N turns are
# the unsaved run's, field for field (docs/formats/save-game.md §7).
#
#   tools/verify_save_roundtrip.sh [level] [save_tick] [turns]
#   (defaults: 2006, 2400, 400 — a 4-tribe level, mid-game, AI building)
#
# Run A plays `level` headless, saves into slot 1 at `save_tick` through the
# same path the pause menu's Save takes (SaveGame.save_slot), and dumps every
# field of the game at save_tick + turns. Run B starts the same level, loads
# slot 1 at tick 2 through the pause menu's own Load (SaveGame.menu_action: the
# game paused, the loading screen's drawn frames, a scene reload, the level
# rebuilt from its files, the snapshot poured over it), and dumps at the same
# tick. The two dumps must be identical except for
# SaveGame.DUMP_IGNORE (wall-clock timers, profilers, render caches).
#
# Both runs use the harness's --deterministic mode (implied by the save flags):
# Godot's --fixed-fps 20, the route planner's wall-clock budget lifted, the
# effect voices on a virtual clock and the sound bank's variant RNG seeded.
# Without it a run does not repeat ITSELF — see the "deterministic" notes in
# sim/SaveGame.gd and audio/SfxPlayer.gd. Headless only; nothing is drawn.
#
# CAMPAIGN MODE (CAMPAIGN=uw:K or CAMPAIGN=base:K, `level` then ignored): run A
# starts campaign level K the way the title does (--uw-campaign for the
# Undiscovered Worlds set) and saves; run B starts the same campaign's opening
# level with NO level hint at all and loads the slot, so the load alone must
# bring back the campaign set, its level, its exe rules and its progress
# (docs/formats/save-game.md, "Undiscovered Worlds saves"). Both runs keep the
# campaign files under the scratch --save-dir. KEEP=<dir> keeps logs and dumps.
# CROSS=1 (campaign mode only): run B starts in the OTHER campaign and loads
# A's file by path (--load-file-at, the menu's begin_load from a named file),
# so the load must switch campaign set, exe rules and progress file.
set -uo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
LEVEL="${1:-2006}"
SAVE_T="${2:-2400}"
TURNS="${3:-400}"
END_T=$((SAVE_T + TURNS))
# KEEP=<dir> keeps both runs' logs and dumps there (for tracing a divergence).
if [ -n "${KEEP:-}" ]; then
	TMP="$KEEP"; rm -rf "$TMP"; mkdir -p "$TMP"
else
	TMP="$(mktemp -d)"
	trap 'rm -rf "$TMP"' EXIT
fi
COMMON=(--no-flyby --msg-auto-ok --save-dir "$TMP/save")
A_START=(--level "$LEVEL")
B_START=(--level "$LEVEL")
if [ -n "${CAMPAIGN:-}" ]; then
	CSET="${CAMPAIGN%%:*}"; CLEVEL="${CAMPAIGN#*:}"
	if [ "$CSET" = "uw" ]; then
		A_START=(--uw-campaign --new-campaign --campaign-level "$CLEVEL")
		# B opens the same campaign FRESH (level 1, no progress file) — the
		# slot list is per campaign, so that is where a player can load it —
		# and the flag is ignored through the load's reload (Main: loading_save),
		# so the slot alone must bring back level K, its rules and progress.
		B_START=(--uw-campaign)
	else
		A_START=(--campaign --new-campaign --campaign-level "$CLEVEL")
		B_START=(--campaign)
	fi
	if [ -n "${CROSS:-}" ]; then
		if [ "$CSET" = "uw" ]; then B_START=(--campaign); PFX=MDSGAM
		else B_START=(--uw-campaign); PFX=SAVGAM; fi
	fi
	LEVEL="campaign $CAMPAIGN${CROSS:+ (cross load)}"
fi
# Extra harness flags: EXTRA for both runs (e.g. "--rules ascension"), A_EXTRA
# for the saving run only — a scheduled action before the save (a cast) must
# not fire again in the loading run, whose clock jumps past it on the load:
#   EXTRA="--rules ascension" A_EXTRA="--cast-custom blizzard,66,50,2300,direct" \
#     tools/verify_save_roundtrip.sh 2006 2400 400
read -ra EXTRA_ARGS <<<"${EXTRA:-}"
read -ra A_EXTRA_ARGS <<<"${A_EXTRA:-}"
read -ra B_EXTRA_ARGS <<<"${B_EXTRA:-}"   # B only, e.g. the other --edition
COMMON+=(${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})   # (bash 3.2: an empty array is "unbound" under set -u)

# WINDOWED=1 renders both runs (under xvfb-run where there is one) instead of
# --headless: the draw-only state a headless run never builds (the Ascension
# 3D people, SpiritVfx's adopted souls) then reaches the dump as well.
LAUNCH=("$GODOT" --headless)
if [ -n "${WINDOWED:-}" ]; then
	LAUNCH=("$GODOT" --resolution 640x480)
	if command -v xvfb-run >/dev/null; then
		LAUNCH=(xvfb-run -a -s "-screen 0 1280x720x24" "${LAUNCH[@]}")
	fi
fi

run() {  # name, args...
	local name="$1"; shift
	"${LAUNCH[@]}" --fixed-fps 20 --path "$PROJ" --log-file "$TMP/$name.godot.log" \
		-- "$@" >"$TMP/$name.txt" 2>&1
	if grep -q "SCRIPT ERROR" "$TMP/$name.txt"; then
		echo "RESULT: FAILED — script errors in run $name:" >&2
		grep -A4 "SCRIPT ERROR" "$TMP/$name.txt" | head -20 >&2
		exit 2
	fi
}

echo "save/load round trip: level $LEVEL, save at $SAVE_T, compare at $END_T"
run A "${COMMON[@]}" "${A_START[@]}" ${A_EXTRA_ARGS[@]+"${A_EXTRA_ARGS[@]}"} --save-slot-at "$SAVE_T" 1 --dump-at "$END_T" "$TMP/A.dump"
grep "SAVE_WRITE\|SAVE_SLOT" "$TMP/A.txt" | cut -c1-200
# B must not inherit progress A wrote: the slot alone brings it back.
rm -f "$TMP/save/campaign.cfg" "$TMP/save/campaign_uw.cfg"
B_LOAD=(--menu-load-slot-at 2 1)
[ -n "${CROSS:-}" ] && B_LOAD=(--load-file-at 2 "$TMP/save/${PFX}01.sav")
run B "${COMMON[@]}" "${B_START[@]}" "${B_LOAD[@]}" ${B_EXTRA_ARGS[@]+"${B_EXTRA_ARGS[@]}"} --dump-at "$END_T" "$TMP/B.dump"
grep "SAVE_LOAD records" "$TMP/B.txt" | cut -c1-200
grep -h "^CAMPAIGN \|^LEVEL_SET \|^EXE_RULES" "$TMP/A.txt" "$TMP/B.txt" | cut -c1-200
if [ ! -s "$TMP/A.dump" ] || [ ! -s "$TMP/B.dump" ]; then
	echo "RESULT: FAILED — a run produced no dump (A: $(wc -l <"$TMP/A.dump" 2>/dev/null), B: $(wc -l <"$TMP/B.dump" 2>/dev/null))" >&2
	exit 2
fi
N=$(diff "$TMP/A.dump" "$TMP/B.dump" | grep -c '^[<>]')
LINES=$(wc -l <"$TMP/A.dump")
if [ "$N" -ne 0 ]; then
	echo "RESULT: FAILED — $N differing lines of $LINES after $TURNS turns; first differences:" >&2
	diff "$TMP/A.dump" "$TMP/B.dump" | head -30 | cut -c1-220 >&2
	exit 1
fi
echo "RESULT: passed — $LINES fields identical $TURNS turns after the load"
