#!/usr/bin/env bash
# Render the side panel at known states for the footage reader's self-test.
#   POP_SHOT_RES=800x600 tools/panel_sweep.sh <outdir> [n] [seed] [--gauge-states "h,l,f;..."]
# Windowed (headless draws nothing), through godot_window.sh. Holds focus like
# panel_preview.sh: a static scene is starved when unfocused.
set -euo pipefail
export POP_SHOT_FOCUS="${POP_SHOT_FOCUS:-1}"
OUT="$1"; N="${2:-60}"; SEED="${3:-7}"
RES="${POP_SHOT_RES:-800x600}"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
LOG="$(mktemp "${TMPDIR:-/tmp}/popsweep.XXXXXX")"
GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 \
	res://tools/panel_sweep.tscn -- --out "$OUT" --n "$N" --seed "$SEED" "${@:4}"
grep -vE '^\s*$' "$LOG" || true
if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG"; then
	echo "--- SCRIPT ERRORS DETECTED ---" >&2; rm -f "$LOG"; exit 2
fi
rm -f "$LOG"
[ -f "$OUT/states.json" ] || ls "$OUT"/g*.png >/dev/null 2>&1 && echo "OK: $OUT" || { echo "FAILED" >&2; exit 1; }
