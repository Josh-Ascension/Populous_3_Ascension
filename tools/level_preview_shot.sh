#!/usr/bin/env bash
# Render a level through tools/LevelPreviewBuilder.gd (the editor preview's own
# builder) to a PNG, windowed, without stealing focus.
#
#   tools/level_preview_shot.sh <level> <ascension|faithful> <out.png> [opts]
#   opts: --dist D --yaw DEG --pitch DEG --focus X,Y --frames N --units
#         --no-buildings --no-trees        (POP_SHOT_RES=1280x720 by default)
set -euo pipefail
LEVEL="$1"; LOOK="$2"; OUT="$3"; shift 3
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
RES="${POP_SHOT_RES:-1280x720}"
source "$(dirname "${BASH_SOURCE[0]}")/engine_errors.sh"
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
rm -f "$OUT"
LOG="$(mktemp "${TMPDIR:-/tmp}/lvlprev.XXXXXX")"
GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 \
	--script res://tools/level_preview_shot.gd \
	-- "$LEVEL" "$LOOK" "$OUT" "$@"
grep -vE '^\s*$' "$LOG" || true
if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error|Failed to load script|SCREENSHOT_FAILED" "$LOG"; then
	echo "--- ERRORS DETECTED: screenshot is not trustworthy ---" >&2
	rm -f "$LOG"; exit 2
fi
rm -f "$LOG"
[ -f "$OUT" ] && echo "OK: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)" || { echo "FAILED: no shot" >&2; exit 1; }
