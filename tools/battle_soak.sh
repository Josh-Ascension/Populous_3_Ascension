#!/usr/bin/env bash
# BATTLE SOAK: computer vs computer, headless, across the campaign, with every
# combat detector on; ends in a ranked report of battle anomalies, each with a
# command that replays it. See docs/battle_soak.md.
#
#   tools/battle_soak.sh                       # levels 1..25 (levl2001..2025)
#   tools/battle_soak.sh 7 16 23               # chosen campaign levels
#   BS_TICKS=30000 BS_OUT=/tmp/soak tools/battle_soak.sh
#   tools/battle_soak_report.py DIR            # re-rank an existing run
#
# The human slot is driven by an original AI script (--autoplay-player, as
# tools/campaign_autoplay.sh), so every tribe on the map is a computer player.
#
# Environment:
#   BS_TICKS    --quit-tick cap per level (default 20000: past the scripts'
#               first raids at ~6,000 ticks and into the main fights; see
#               docs/campaign_completability.md section 3)
#   BS_OUT      output dir (default: fresh mktemp). L<n>.raw.gz per level,
#               summary.tsv, report.md, report.json
#   BS_TIMEOUT  wall-clock cap per level in seconds (default 2400)
#   BS_JOBS     concurrent levels (default: nproc)
#   BS_SLOW_MS  SLOW_TURN threshold in ms (default 150; one game turn is 83 ms
#               at the original's 12 turns/s - 150 is ~2 turns, so a line means
#               a visible hitch even on a fast machine)
#   BS_EXTRA    extra game args, e.g. "--person-seed 7"
#   GODOT       godot binary (tools/cloud_setup.sh writes ~/.godot_env)
# Never judge from the exit code: the report reads the logs.
set -u
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -z "${GODOT:-}" ] && [ -f "$HOME/.godot_env" ] && source "$HOME/.godot_env"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
BS_TICKS="${BS_TICKS:-20000}"
BS_TIMEOUT="${BS_TIMEOUT:-2400}"
BS_SLOW_MS="${BS_SLOW_MS:-150}"
JOBS="${BS_JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
OUT="${BS_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/battlesoak.XXXXXX")}"
mkdir -p "$OUT"
LEVELS=("$@")
if [ ${#LEVELS[@]} -eq 0 ]; then LEVELS=($(seq 1 25)); fi
[ -f "$PROJ/project.godot" ] || { echo "no project.godot in $PROJ" >&2; exit 2; }
# shellcheck disable=SC2206
EXTRA=(${BS_EXTRA:-})
: > "$OUT/summary.tsv"
echo "battle_soak: ${#LEVELS[@]} levels, $BS_TICKS ticks, $JOBS jobs, out=$OUT"
T_ALL=$SECONDS

# The run flags, in one place: the report prints them back in every repro line.
game_args() {
	echo --campaign --campaign-level "$1" --autoplay-player --no-flyby --no-start-cam \
		--msg-auto-ok --deterministic --census-every 1000 --quit-on-endgame \
		--attack-trace --tick-prof --fight-audit --battle-log --slow-turn-ms "$BS_SLOW_MS"
}

run_level() {
	local L=$1 raw="$OUT/L$1.raw" t0=$SECONDS
	# shellcheck disable=SC2046
	perl -e 'alarm shift; exec @ARGV' "$BS_TIMEOUT" "$GODOT" --headless --fixed-fps 60 \
		--path "$PROJ" --log-file "$raw" -- $(game_args "$L") --quit-tick "$BS_TICKS" \
		${EXTRA[@]+"${EXTRA[@]}"} >/dev/null 2>&1
	local rc=$?
	local last
	last=$(grep -oE "^TURNS tick=[0-9]+" "$raw" | tail -1 | sed 's/.*=//')
	printf "%s\t%s\t%s\t%s\n" "$L" "$rc" "$((SECONDS - t0))" "${last:-0}" >> "$OUT/summary.tsv"
	gzip -f "$raw"
	echo "  level $L: rc=$rc wall=$((SECONDS - t0))s last_tick=${last:-?}"
}
# A job pool, not batches: a slow level must not idle the other cores. Start
# the biggest levels first so they do not finish last on their own.
ORDERED=()
for L in 24 12 14 19 11 20 6 9 13 18 17 1 4; do
	for M in "${LEVELS[@]}"; do [ "$M" = "$L" ] && ORDERED+=("$L"); done
done
for M in "${LEVELS[@]}"; do
	case " ${ORDERED[*]} " in *" $M "*) ;; *) ORDERED+=("$M") ;; esac
done
for L in "${ORDERED[@]}"; do
	while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do sleep 2; done
	run_level "$L" &
done
wait
sort -n "$OUT/summary.tsv" -o "$OUT/summary.tsv"
echo "battle_soak: all levels done in $((SECONDS - T_ALL))s"
echo "$((SECONDS - T_ALL))" > "$OUT/wall_total_s"
printf "%s\n" "BS_TICKS=$BS_TICKS BS_SLOW_MS=$BS_SLOW_MS JOBS=$JOBS EXTRA=${BS_EXTRA:-}" > "$OUT/config"
game_args N > "$OUT/game_args"
python3 "$PROJ/tools/battle_soak_report.py" "$OUT"
