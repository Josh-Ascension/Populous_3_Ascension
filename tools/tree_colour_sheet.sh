#!/usr/bin/env bash
# tools/tree_colour_sheet.sh <out.png> <original|meshy> <obj013,obj014,...> [opts]
# Windowed render of tools/tree_colour_sheet.gd (see there). Take the Godot lock
# yourself when other sessions share the machine.
set -euo pipefail
OUT="$1"; MODE="$2"; NAMES="$3"; shift 3
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
RES="${POP_SHOT_RES:-1920x1080}"
source "$(dirname "${BASH_SOURCE[0]}")/engine_errors.sh"
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
rm -f "$OUT"
LOG="$(mktemp "${TMPDIR:-/tmp}/treecol.XXXXXX")"
GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 \
	--script res://tools/tree_colour_sheet.gd -- "$OUT" "$MODE" "$NAMES" "$@"
grep -vE '^\s*$' "$LOG" | tail -5 || true
if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error|Failed to load script|SCREENSHOT_FAILED" "$LOG"; then
	echo "--- ERRORS ---" >&2; grep -E "ERROR|FAILED" "$LOG" | head >&2; rm -f "$LOG"; exit 2
fi
rm -f "$LOG"
[ -f "$OUT" ] && echo "OK: $OUT" || { echo "FAILED: no shot" >&2; exit 1; }
