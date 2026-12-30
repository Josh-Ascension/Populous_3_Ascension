#!/usr/bin/env bash
# Native vs GDScript route planner, wall clock, on battle-soak levels
# (native/README.md, docs/battle_soak.md row 9).
#
#   tools/route_native_bench.sh [ticks] [level...]     (defaults: 20000, 14 24)
#
# Runs each level twice AT THE SAME TIME (route_native=auto and =off) with the
# battle soak's flags, so both suffer the same machine load, then reports per
# run: SLOW_TURN count (> 150 ms), the worst turn, total wall s, the planner's
# own wall time and search count, and whether the two runs' sim lines agree.
set -uo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ -z "${GODOT:-}" ] && [ -f "$HOME/.godot_env" ] && source "$HOME/.godot_env"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
TICKS="${1:-20000}"; shift || true
LEVELS=("$@"); [ ${#LEVELS[@]} -eq 0 ] && LEVELS=(14 24)
OUT="${OUT:-$(mktemp -d)}"; mkdir -p "$OUT"
echo "route_native_bench: ticks=$TICKS levels=${LEVELS[*]} out=$OUT"

run() {   # level mode
	local t0=$SECONDS
	perl -e 'alarm shift; exec @ARGV' 7200 "$GODOT" --headless --fixed-fps 60 \
		--path "$PROJ" --log-file "$OUT/L$1.$2.log" -- --campaign --campaign-level "$1" \
		--autoplay-player --no-flyby --no-start-cam --msg-auto-ok --deterministic \
		--census-every 1000 --quit-on-endgame --tick-prof --battle-log --slow-turn-ms 150 \
		--gfx route_native="$2" --quit-tick "$TICKS" >/dev/null 2>&1
	echo "$((SECONDS - t0))" > "$OUT/L$1.$2.wall"
}
for L in "${LEVELS[@]}"; do
	run "$L" auto &
	run "$L" off &
done
wait
printf "%-4s %-5s %8s %10s %8s %10s %8s %s\n" lvl mode slow worst_ms wall_s find_s n last_tick
for L in "${LEVELS[@]}"; do
	for M in auto off; do
		f="$OUT/L$L.$M.log"
		slow=$(grep -c '^SLOW_TURN ' "$f")
		worst=$(grep '^SLOW_TURN ' "$f" | awk '{for(i=1;i<=NF;i++) if($i ~ /^ms=/){sub("ms=","",$i); if($i+0>m) m=$i+0}} END{print m+0}')
		last=$(grep '^ROUTE_NATIVE ' "$f" | tail -1)
		fms=$(echo "$last" | grep -oE 'find_ms=[0-9.]+' | cut -d= -f2)
		n=$(echo "$last" | grep -oE ' n=[0-9]+' | cut -d= -f2)
		tick=$(grep -oE '^TURNS tick=[0-9]+' "$f" | tail -1 | cut -d= -f2)
		printf "%-4s %-5s %8s %10s %8s %10.1f %8s %s\n" "$L" "$M" "$slow" "$worst" \
			"$(cat "$OUT/L$L.$M.wall")" "$(echo "${fms:-0} / 1000" | bc -l)" "${n:-0}" "${tick:-?}"
	done
	# The sim must not care which engine planned: compare the deterministic lines.
	pat='^(CENSUS|PERSON_DEATH|BATTLE_FIGHT_END|COMBAT_DUEL|COMBAT_MELEE|TURNS|ATTACK_TRACE)'
	if diff <(grep -E "$pat" "$OUT/L$L.auto.log") <(grep -E "$pat" "$OUT/L$L.off.log") >/dev/null; then
		echo "L$L: sim lines identical ($(grep -cE "$pat" "$OUT/L$L.off.log") lines)"
	else
		echo "L$L: SIM LINES DIFFER"
	fi
done
