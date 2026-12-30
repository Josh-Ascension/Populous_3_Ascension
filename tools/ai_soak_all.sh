#!/usr/bin/env bash
# Computer-player AI regression sweep: one headless, deterministic soak per
# campaign level, one compact log per level, then the summary table.
#
#   tools/ai_soak_all.sh                     # levels 2001..2025, defaults below
#   tools/ai_soak_all.sh 2009 2012           # chosen levels
#   AISOAK_TICKS=8000 AISOAK_OUT=/tmp/x tools/ai_soak_all.sh 2003
#
# Environment:
#   AISOAK_TICKS    --quit-tick (default 20800 = about AI turn 12,500; the same
#                   length docs/engine/decodes/ai_huts_refill.md measures)
#   AISOAK_OUT      output directory (default: a fresh mktemp dir). Gets
#                   L<level>.log (filtered), L<level>.err (script-error
#                   excerpts, if any), times.tsv (level, rc, seconds).
#   AISOAK_TIMEOUT  wall-clock cap per level, seconds (default 2400). A headless
#                   Godot with a parse error, or one parked at an opening
#                   message, never exits; the cap kills it and the summary
#                   marks the level DNF (a partial log is still summarised).
#   AISOAK_JOBS     concurrent levels (default 2; more thrashes the Mac)
#   AISOAK_KEEPRAW  1 keeps the unfiltered L<level>.raw logs
#   GODOT           godot binary
#
# The flags: --no-flyby --no-start-cam --msg-auto-ok are what stop a headless
# run hanging at the opening message; --ai-log prints AI_AUDIT/POP_AUDIT/AI_*
# command lines, --hut-log adds HUT_IO/STANDER/GATHERER, --tick-prof adds
# TICK_PROF (mean ms per sim tick by subsystem, per 100 ticks) and SLOW_AI
# (an AI step over 200 ms). --deterministic lifts the wall-clock route budget.
# Never use a pipe's tail as the verdict: the exit code of each run is in
# times.tsv and the summariser reads the logs themselves.
set -u
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
export AISOAK_TICKS="${AISOAK_TICKS:-20800}"
export AISOAK_TIMEOUT="${AISOAK_TIMEOUT:-2400}"
export AISOAK_KEEPRAW="${AISOAK_KEEPRAW:-0}"
JOBS="${AISOAK_JOBS:-2}"
OUT="${AISOAK_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/aisoak.XXXXXX")}"
export OUT PROJ
mkdir -p "$OUT"
LEVELS=("$@")
if [ ${#LEVELS[@]} -eq 0 ]; then LEVELS=($(seq 2001 2025)); fi
[ -f "$PROJ/project.godot" ] || { echo "no project.godot in $PROJ" >&2; exit 2; }
: > "$OUT/times.tsv"

# Lines that carry no AI information and dominate the raw log.
NOISE='^(FOG_|CHUNK_REBUIL|ORDER|ROUTE_PULL|REINC_|BUILD_STAGE|WOOD_PILE|WOOD_DROPPED|Godot Engine|Metal|OpenGL|Vulkan)'

run_level() {
	local L=$1
	local raw="$OUT/L$L.raw" log="$OUT/L$L.log"
	local t0=$SECONDS
	perl -e 'alarm shift; exec @ARGV' "$AISOAK_TIMEOUT" "$GODOT" --headless --fixed-fps 60 \
		--path "$PROJ" --log-file "$raw" -- --level "$L" --no-flyby --no-start-cam \
		--msg-auto-ok --ai-log --hut-log --deterministic --time-scale 8 --tick-prof \
		--quit-tick "$AISOAK_TICKS" >/dev/null 2>&1
	local rc=$?
	local dt=$((SECONDS - t0))
	if [ -f "$raw" ]; then
		grep -vE "$NOISE" "$raw" > "$log"
		grep -B1 -A6 -E "SCRIPT ERROR|Parse Error|Failed to load script|HARNESS_FAILED" "$raw" | head -200 > "$OUT/L$L.err"
		[ -s "$OUT/L$L.err" ] || rm -f "$OUT/L$L.err"
		[ "$AISOAK_KEEPRAW" = 1 ] || rm -f "$raw"
	fi
	printf '%s\t%s\t%s\n' "$L" "$rc" "$dt" >> "$OUT/times.tsv"
	echo "L$L rc=$rc ${dt}s"
}
export -f run_level
export NOISE

printf '%s\n' "${LEVELS[@]}" | xargs -P "$JOBS" -I{} bash -c 'run_level {}'

echo "logs in $OUT"
SUMMARY="$PROJ/tools/ai_soak_summary.py"
[ -f "$SUMMARY" ] && python3 -I "$SUMMARY" "$OUT" || true
