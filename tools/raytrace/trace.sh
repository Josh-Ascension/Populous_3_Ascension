#!/usr/bin/env bash
# OURS, a test (docs/ascension/ray_tracing.md): ray-traced stills or a short film of
# the High quality look, on a Mac with Metal ray tracing (any Apple chip).
#   tools/raytrace/trace.sh <out dir> <level> <focus x,y> <view> <tick> [frames] [degrees a frame] [rays]
# Writes NNNN.png (traced) and NNNN_raster.png (the game's own) for each frame. A
# frame's data is ~100 MB, so each is deleted as soon as it is traced.
set -euo pipefail
OUT="$1"; LEVEL="$2"; FOCUS="$3"; VIEW="$4"; TICK="$5"; N="${6:-1}"; DEG="${7:-0}"; RAYS="${8:-128}"
cd "$(dirname "$0")/../.."
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -O tools/raytrace/trace.swift -o "$TMP/trace"
POP_SHOT_TIMEOUT=1200 POP_SHOT_RES="${POP_SHOT_RES:-1280x720}" tools/screenshot.sh "$TMP/shot.png" 40 --edition ascension \
	--level "$LEVEL" --focus-cell "$FOCUS" --cam-view "$VIEW" --gfx sky_wind=0 --ticks $((TICK + N * 130 + 120)) \
	--no-flyby --no-start-cam --msg-auto-ok --gfx quality=high --gfx wind=off \
	--ray-wait --ray-dump "$TMP/f,$TICK,$N,$DEG" > "$OUT/game.log" 2>&1 &
GAME=$!
for i in $(seq 0 $((N - 1))); do
	F="$TMP/f"; [ "$N" = 1 ] || F="$TMP/f/$(printf %04d "$i")"
	while [ ! -e "$F/done" ]; do
		kill -0 $GAME 2>/dev/null || { echo "the game stopped early: $OUT/game.log"; exit 1; }
		sleep 0.2
	done
	"$TMP/trace" "$F" "$OUT/$(printf %04d "$i").png" "$RAYS" >> "$OUT/trace.log"
	rm -rf "$F"
done
wait $GAME || { echo "game failed: $OUT/game.log"; exit 1; }
tail -1 "$OUT/trace.log"
