#!/usr/bin/env bash
# Can each campaign level be WON? Drive the HUMAN slot with an original AI
# script (Main.gd --autoplay-player) and run headless until the endgame.
#
#   tools/campaign_autoplay.sh                 # levels 1..25
#   tools/campaign_autoplay.sh 1 5 13          # chosen campaign levels (1..25)
#   AP_TICKS=120000 AP_OUT=/tmp/ap AP_SCRIPT=012 tools/campaign_autoplay.sh 3
#
# Environment:
#   AP_TICKS    --quit-tick cap (default 60000)
#   AP_OUT      output dir (default: fresh mktemp). L<n>.log per level + summary.tsv
#   AP_SCRIPT   --autoplay-script N (default: the level header's computer-player-1 script)
#   AP_CENSUS   census interval in ticks (default 3000)
#   AP_TIMEOUT  wall-clock cap per level in seconds (default 3000)
#   AP_JOBS     concurrent levels (default 3)
#   GODOT       godot binary
# Per level the log keeps AUTOPLAY_*/ENDGAME/CAMPAIGN*/TRIBE_*/errors; summary.tsv
# has: level, rc, wall_s, outcome, tick, script_errors. Never judge from the exit code.
set -u
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
AP_TICKS="${AP_TICKS:-60000}"
AP_CENSUS="${AP_CENSUS:-3000}"
AP_TIMEOUT="${AP_TIMEOUT:-3000}"
JOBS="${AP_JOBS:-3}"
OUT="${AP_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/autoplay.XXXXXX")}"
mkdir -p "$OUT"
LEVELS=("$@")
if [ ${#LEVELS[@]} -eq 0 ]; then LEVELS=($(seq 1 25)); fi
[ -f "$PROJ/project.godot" ] || { echo "no project.godot in $PROJ" >&2; exit 2; }
EXTRA=()
[ -n "${AP_SCRIPT:-}" ] && EXTRA+=(--autoplay-script "$AP_SCRIPT")
: > "$OUT/summary.tsv"

run_level() {
	local L=$1 raw="$OUT/L$1.raw" log="$OUT/L$1.log" t0=$SECONDS
	perl -e 'alarm shift; exec @ARGV' "$AP_TIMEOUT" "$GODOT" --headless --fixed-fps 60 \
		--path "$PROJ" --log-file "$raw" -- --campaign --campaign-level "$L" --autoplay-player \
		${EXTRA[@]+"${EXTRA[@]}"} --no-flyby --no-start-cam --msg-auto-ok --deterministic \
		--census-every "$AP_CENSUS" --quit-on-endgame --quit-tick "$AP_TICKS" >/dev/null 2>&1
	local rc=$?
	grep -E "^(AUTOPLAY|AI_SCRIPTS|ENDGAME|CAMPAIGN|TRIBE_|VICTORY|QUIT|OBJECTIVE|AI_FAULT|SCRIPT ERROR|HARNESS)" "$raw" > "$log" 2>/dev/null
	local outcome="NONE" tick="-" errs
	if grep -q "^ENDGAME WON" "$raw"; then outcome=WON; elif grep -q "^ENDGAME LOST" "$raw"; then outcome=LOST; fi
	tick=$(grep -E "^ENDGAME" "$raw" | sed -E 's/.*turn=([0-9]+).*/\1/' | head -1)
	errs=$(grep -cE "SCRIPT ERROR|Parse Error" "$raw")
	printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$L" "$rc" "$((SECONDS - t0))" "$outcome" "${tick:--}" "$errs" >> "$OUT/summary.tsv"
}
# A job pool, not batches: a slow level must not idle the other cores.
running=0
for L in "${LEVELS[@]}"; do
	while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 2; done
	run_level "$L" &
done
wait
sort -n "$OUT/summary.tsv" -o "$OUT/summary.tsv"
echo "level rc wall_s outcome sim_tick script_errors"; column -t "$OUT/summary.tsv"
echo "logs: $OUT"
