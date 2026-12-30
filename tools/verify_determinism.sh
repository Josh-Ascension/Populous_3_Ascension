#!/usr/bin/env bash
# A RUN MUST REPEAT ITSELF: play one level twice in the harness's reproducible
# mode and the full-state dumps must be identical, field for field.
#
#   tools/verify_determinism.sh [level] [ticks] [mode]
#   (defaults: 2012, 3000, soak)
#
# mode "soak"  — the soak flags (tools/ai_soak_all.sh): --fixed-fps 60
#                --time-scale 8, several turns per drawn frame.
# mode "round" — tools/verify_save_roundtrip.sh's: --fixed-fps 20, one turn
#                per frame.
#
# mode "demoN" — a rolling-demo replay (docs/formats/rolling-demo.md): play demo
#                N headless twice, the second under CPU load so frame timing
#                differs, and every ROLLING_DEMO line (the per-order RNG / pop /
#                pool check words) must match. Needs the demo's level as LEVEL
#                (demo 4 = 2010; 1-3 = 2004, 5 = 2013, 6 = 2023). TICKS is the
#                --quit-tick (default 3000 plays demo 4 to its end).
#
# This is the precondition of every save round trip and every "populations at
# AI turn 7000 against the base commit" soak comparison: if a wall clock, an
# unseeded RNG or a per-process value (an instance id) reaches the sim, two runs
# of ONE commit drift apart and every comparison built on them is noise
# (CLAUDE.md, the save round-trip entry). Both dumps go through
# SaveGame.DUMP_IGNORE, the same filter the round trip uses. On a difference
# the first differing fields are printed; to find the first divergent TURN,
# re-run both sides with --dump-ticks <ladder> <dir> and bisect.
# One headless Godot at a time (the two runs are sequential), under nice.
#
# CHIMNEY-PLUME TIMING IS NOT COMPARED (SMOKE_TIMING below). A hut's plume
# (render/BuildingSmoke.gd, `._smokes[i]` / `._template_puffs[i]`) seeds its
# private puff RNG from `hash(model + building instance id)` - a per-process
# value - and steps its frame on drawn frames, so its `_frame`, `_turn_t`,
# `_dormant`, `_life`, `_rng` and `_seed_f` need not repeat across two
# processes. None of them reaches the sim: they are read only inside
# BuildingSmoke itself (its draw and its own `_turn`) and by SaveGame, which
# carries them exactly through a save (so verify_save_roundtrip.sh still
# compares them). The plume's only sim-facing reads are `subtype()` (`_sub`,
# set from the hut's occupant count) and `delete_effect()`, both in
# Main._ai_delete_smoke for the script command DELETE_SMOKE_STUFF, whose return
# GameAISim discards; `_sub`, `_occupants` and `deleted` stay compared. It draws
# on no shared RNG, plays no sound and writes no sim field (traced 2026-11-26).
set -uo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
LEVEL="${1:-2012}"
TICKS="${2:-3000}"
MODE="${3:-soak}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
if [[ "$MODE" == demo* ]]; then
	N="${MODE#demo}"
	echo "determinism: rolling demo $N, level $LEVEL, quit-tick $TICKS (run B under load)"
	for name in A B; do
		BURN=()
		if [ "$name" = B ]; then
			for i in 1 2 3 4 5 6 7 8; do
				perl -e 'alarm 1700; 1 while 1' & BURN+=($!); disown
			done
		fi
		nice -n 10 perl -e 'alarm shift; exec @ARGV' 1800 "$GODOT" --headless --path "$PROJ" \
			--log-file "$TMP/$name.godot.log" -- --edition faithful --level "$LEVEL" \
			--rolling-demo "$N" --msg-auto-ok --deterministic --time-scale 8 \
			--quit-tick "$TICKS" >"$TMP/$name.txt" 2>&1
		for b in ${BURN[@]+"${BURN[@]}"}; do kill "$b" 2>/dev/null; done
		if grep -q "SCRIPT ERROR" "$TMP/$name.txt" "$TMP/$name.godot.log" 2>/dev/null; then
			echo "RESULT: FAILED — script errors in run $name" >&2; exit 2
		fi
		grep -h "ROLLING_DEMO" "$TMP/$name.txt" >"$TMP/$name.demo"
	done
	LINES=$(wc -l <"$TMP/A.demo")
	if [ "$LINES" -lt 5 ]; then
		echo "RESULT: FAILED — demo $N printed only $LINES ROLLING_DEMO lines" >&2; exit 2
	fi
	if ! diff "$TMP/A.demo" "$TMP/B.demo" >"$TMP/demo.diff"; then
		echo "RESULT: FAILED — demo $N differs between runs; first differences:" >&2
		head -20 "$TMP/demo.diff" | cut -c1-200 >&2
		exit 1
	fi
	echo "RESULT: passed — $LINES ROLLING_DEMO lines identical across runs (demo $N)"
	exit 0
fi
if [ "$MODE" = round ]; then
	FPS=(--fixed-fps 20); SCALE=()
else
	FPS=(--fixed-fps 60); SCALE=(--time-scale 8)
fi

# --dump-at is checked once per drawn FRAME, before that frame's turns
# (SaveGame.physics_hook at the top of Main._sim_frame), and a soak frame runs
# up to --time-scale (8) turns, so the dump fires on the first frame boundary
# at or past TICKS. The dump quits by itself; --quit-tick is only a backstop
# and must clear a whole frame's turns, or a frame that steps from below TICKS
# past it quits with no dump (level 2025 at TICKS + 2, 2026-11-26).
run() {  # name
	local name="$1"
	nice -n 10 perl -e 'alarm shift; exec @ARGV' 1800 "$GODOT" --headless "${FPS[@]}" \
		--path "$PROJ" --log-file "$TMP/$name.godot.log" -- --level "$LEVEL" --no-flyby \
		--no-start-cam --msg-auto-ok --deterministic ${SCALE[@]+"${SCALE[@]}"} \
		--dump-at "$TICKS" "$TMP/$name.dump" --quit-tick "$((TICKS + 64))" >"$TMP/$name.txt" 2>&1 \
		|| echo "run $name: godot exit $? (a crash after the dump is harmless; one before it is not)" \
			>>"$TMP/exits.txt"
	if grep -q "SCRIPT ERROR" "$TMP/$name.txt" "$TMP/$name.godot.log" 2>/dev/null; then
		echo "RESULT: FAILED — script errors in run $name:" >&2
		grep -h -A4 "SCRIPT ERROR" "$TMP/$name.txt" "$TMP/$name.godot.log" | head -20 >&2
		exit 2
	fi
}

echo "determinism: level $LEVEL, $TICKS ticks, mode $MODE"
run A
run B
if [ ! -s "$TMP/A.dump" ] || [ ! -s "$TMP/B.dump" ]; then
	echo "RESULT: FAILED — a run produced no dump" >&2
	cat "$TMP/exits.txt" 2>/dev/null >&2
	for n in A B; do
		[ -s "$TMP/$n.dump" ] && continue
		echo "--- run $n: last lines (last tick reached: $(grep -o 'tick=[0-9]*' "$TMP/$n.txt" | tail -1)) ---" >&2
		tail -15 "$TMP/$n.txt" >&2
	done
	exit 2
fi
SMOKE_TIMING='^\._(smokes|template_puffs)\[[0-9]+\]\._(frame|turn_t|dormant|life|rng|seed_f) = '
for n in A B; do grep -v -E "$SMOKE_TIMING" "$TMP/$n.dump" >"$TMP/$n.cmp"; done
SKIPPED=$(( $(wc -l <"$TMP/A.dump") - $(wc -l <"$TMP/A.cmp") ))
N=$(diff "$TMP/A.cmp" "$TMP/B.cmp" | grep -c '^[<>]')
LINES=$(wc -l <"$TMP/A.cmp")
if [ "$N" -ne 0 ]; then
	echo "RESULT: FAILED — $N differing lines of $LINES at tick $TICKS; first differences:" >&2
	diff "$TMP/A.cmp" "$TMP/B.cmp" | head -30 | cut -c1-220 >&2
	exit 1
fi
echo "RESULT: passed — $LINES fields identical at tick $TICKS ($SKIPPED plume-timing fields not compared; sha $(shasum "$TMP/A.cmp" | cut -c1-12))"
