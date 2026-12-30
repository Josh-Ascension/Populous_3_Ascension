#!/usr/bin/env bash
# THE BLAST LOOK IS DRAW-ONLY: cast Blast headless under each Settings.blast_vfx
# value and diff the whole-game state dump. A look that changed one field of the
# sim (a shot's turn, the shockwave, scorch, a knock, a light) would show here.
#
#   tools/verify_blast_vfx_sim.sh [level] [blast x,y,tick] [dump_tick]
#   (defaults: 2001, 66,56,100, 220 — launch 109, impact 116, the dust has settled)
#
# Headless on purpose (the nodes are built and advanced, nothing is drawn); the
# sim is held repeatable with --deterministic, as verify_save_roundtrip.sh does.
set -uo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
LEVEL="${1:-2001}"
BLAST="${2:-66,56,100}"
END_T="${3:-220}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
for v in original upscaled particles stylised; do
	perl -e 'alarm shift; exec @ARGV' 300 "$GODOT" --headless --fixed-fps 20 --path "$PROJ" \
		--log-file "$TMP/$v.godot.log" -- --level "$LEVEL" --no-flyby --msg-auto-ok \
		--deterministic --blast "$BLAST" --gfx blast_vfx=$v --dump-at "$END_T" "$TMP/$v.dump" \
		>"$TMP/$v.txt" 2>&1
	if grep -q "SCRIPT ERROR" "$TMP/$v.txt"; then
		echo "RESULT: FAILED - script errors under blast_vfx=$v:" >&2
		grep -A4 "SCRIPT ERROR" "$TMP/$v.txt" | head -20 >&2
		exit 2
	fi
	if ! grep -q "SHOT_IMPACT blast" "$TMP/$v.txt"; then
		echo "RESULT: FAILED - no Blast impact under blast_vfx=$v (the cast never ran)" >&2
		exit 2
	fi
	if [ ! -s "$TMP/$v.dump" ]; then
		echo "RESULT: FAILED - no dump under blast_vfx=$v" >&2
		exit 2
	fi
done
STATUS=0
for v in upscaled particles stylised; do
	N=$(diff "$TMP/original.dump" "$TMP/$v.dump" | grep -c '^[<>]')
	if [ "$N" -ne 0 ]; then
		echo "RESULT: FAILED - $N differing lines, original vs $v; first differences:" >&2
		diff "$TMP/original.dump" "$TMP/$v.dump" | head -20 | cut -c1-200 >&2
		STATUS=1
	fi
done
LINES=$(wc -l <"$TMP/original.dump")
[ "$STATUS" -eq 0 ] && echo "RESULT: passed - $LINES fields identical across all four blast_vfx values after a Blast"
exit $STATUS
