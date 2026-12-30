#!/usr/bin/env bash
# Mechanical winnability of every campaign level: wipe every enemy tribe at a
# fixed tick (--wipe-tribe 1,2,3, the endgame test's own verification hook) and
# check that the engine's win test fires, the campaign marks the level done and
# the next level opens (CAMPAIGN_AFTER). This does NOT show a level is winnable
# by playing; it shows the win condition + campaign advancement path work.
#
#   tools/campaign_wipe_check.sh [levels...]     # campaign levels 1..25
# Env: WC_OUT (default mktemp), WC_TICK (wipe tick, default 500), WC_JOBS (2),
#      WC_EXTRA (extra game args; "--uw-campaign" checks the Undiscovered Worlds
#      campaign, levels 1..12, where the level-19 ally rule does not apply)
set -u
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
OUT="${WC_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/wipecheck.XXXXXX")}"; mkdir -p "$OUT"
JOBS="${WC_JOBS:-2}"
LEVELS=("$@"); [ ${#LEVELS[@]} -eq 0 ] && LEVELS=($(seq 1 25))
: > "$OUT/summary.tsv"
# Level 19 (Unlikely Allies): Yellow is Blue's ally and cpscr031 loses the level
# the moment Yellow is gone, while cpscr041 wins it when RED dies - wipe Red only.
EXTRA=(${WC_EXTRA:-})
UW=0; case " ${WC_EXTRA:-} " in *" --uw-campaign "*) UW=1;; esac
wipes_for() { if [ "$1" = 19 ] && [ "$UW" = 0 ]; then echo "--wipe-tribe 1"; else echo "--wipe-tribe 1 --wipe-tribe 2 --wipe-tribe 3"; fi; }
one() {
	local L=$1 raw="$OUT/L$1.raw"
	perl -e 'alarm shift; exec @ARGV' 600 "$GODOT" --headless --fixed-fps 60 --path "$PROJ" \
		--log-file "$raw" -- --campaign --campaign-level "$L" --no-flyby --no-start-cam \
		--msg-auto-ok --deterministic $(wipes_for "$L") --wipe-keep \
		--quit-on-endgame --quit-tick 3000 ${EXTRA[@]+"${EXTRA[@]}"} >/dev/null 2>&1
	local o="NONE"
	grep -q "^ENDGAME WON" "$raw" && o=WON
	grep -q "^ENDGAME LOST" "$raw" && o=LOST
	printf "%s\t%s\t%s\t%s\n" "$L" "$o" "$(grep -m1 '^CAMPAIGN_OUTCOME' "$raw" | sed 's/CAMPAIGN_OUTCOME //')" \
		"$(grep -m1 '^CAMPAIGN_AFTER' "$raw" | sed 's/CAMPAIGN_AFTER //')" >> "$OUT/summary.tsv"
}
n=0
for L in "${LEVELS[@]}"; do one "$L" & n=$((n+1)); [ $((n % JOBS)) -eq 0 ] && wait; done
wait
sort -n "$OUT/summary.tsv" -o "$OUT/summary.tsv"; cat "$OUT/summary.tsv"; echo "logs: $OUT"
