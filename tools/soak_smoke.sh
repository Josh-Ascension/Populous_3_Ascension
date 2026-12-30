#!/usr/bin/env bash
# Whole-game soak smoke: run busy levels headless with the AI active and FAIL
# on any runtime script error. tools/run_tests.sh cannot do this - Main is not
# instantiable in the suite - so the integration errors that only a live game
# hits (a dictionary missing a key on a code path no unit test drives) are
# caught here.
#
#   tools/soak_smoke.sh                 # levels 2002 2017 2025, 1500 ticks
#   tools/soak_smoke.sh 2010 2018       # chosen levels
#   SOAK_TICKS=3000 tools/soak_smoke.sh 2025
#   SOAK_DEMOS="1 2" tools/soak_smoke.sh   # also play rolling-demo replays
#
# Wall-clock cap per run (SOAK_TIMEOUT, default 900 s): a headless Godot with a
# parse error never exits, so each run is killed by ITS OWN pid only.
# Exit: 0 clean, 1 script errors found, 2 a run hung or died without finishing.
set -u
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
TICKS="${SOAK_TICKS:-1500}"
TIMEOUT="${SOAK_TIMEOUT:-900}"
LEVELS=("$@")
[ ${#LEVELS[@]} -eq 0 ] && LEVELS=(2002 2017 2025)
OUT="${SOAK_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/popsoak.XXXXXX")}"
rc=0

run_one() { # tag, args...
	local tag=$1; shift
	local log="$OUT/soak_$tag.log"
	"$GODOT" --headless --fixed-fps 60 --path "$PROJ" --log-file "$log" -- \
		"$@" --no-flyby --no-start-cam --msg-auto-ok --quit-tick "$TICKS" >/dev/null 2>&1 &
	local pid=$!
	local i=0
	while kill -0 "$pid" 2>/dev/null && [ "$i" -lt "$TIMEOUT" ]; do sleep 1; i=$((i + 1)); done
	if kill -0 "$pid" 2>/dev/null; then
		kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
		echo "SOAK $tag: TIMEOUT after ${TIMEOUT}s"; rc=2; return
	fi
	wait "$pid" 2>/dev/null
	local errs
	errs=$(grep -cE "SCRIPT ERROR|Parse Error|Failed to load script" "$log" || true)
	if [ "$errs" -gt 0 ]; then
		echo "SOAK $tag: $errs script error line(s) - first stacks:"
		grep -A4 -E "SCRIPT ERROR" "$log" | head -30
		[ "$rc" -eq 0 ] && rc=1
	elif ! grep -q "QUIT_TICK" "$log"; then
		echo "SOAK $tag: never reached the quit tick (see $log)"; rc=2
	else
		echo "SOAK $tag: clean ($TICKS ticks)"
	fi
}

for L in "${LEVELS[@]}"; do run_one "$L" --level "$L"; done
# STAGED scenarios: a plain level run never reaches the code paths below
# (Worship.gd:598 threw 877 'px' errors per run on level 23 for weeks, because
# no level run puts a Blast into a praying crowd). Level 2003's head is at
# (60,64): 12 braves are sent to pray at tick 40 and are all praying by 540, a
# Blast (omni shaman, range lifted) lands on the head at 540. Off with
# SOAK_STAGED=0.
if [ "${SOAK_STAGED:-1}" != "0" ] && [ ${#LEVELS[@]} -ge 0 ]; then
	TICKS_SAVE=$TICKS; [ "$TICKS" -lt 1100 ] && TICKS=1100
	run_one worship-blast --level 2003 --shaman-omni --worship 60,64,40 --blast 60,64,540
	TICKS=$TICKS_SAVE
fi
for D in ${SOAK_DEMOS:-}; do run_one "demo$D" --campaign --rolling-demo "$D"; done
echo "SOAK logs: $OUT"
exit "$rc"
