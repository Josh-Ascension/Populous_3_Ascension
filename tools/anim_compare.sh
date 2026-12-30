#!/usr/bin/env bash
# Original sprite animation above, Ascension 3D clip below, as JPG strips.
#   tools/anim_compare.sh <jpg_dir> [case-id-prefix ...]
# Cases: tools/anim_compare_cases.json. Windowed (tools/godot_window.sh); in a
# Linux container run it under Xvfb with GODOT set as CLAUDE.md describes.
set -euo pipefail
OUT="$1"; shift
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ="$(dirname "$HERE")"
TILES="$(mktemp -d)"
LOG="$TILES/log.txt"
GODOT="${GODOT:-$("$HERE/godot_bin.sh")}" \
	"$HERE/godot_window.sh" "$LOG" --path "$PROJ" --resolution 740x330 --position 0,0 \
	--script res://tools/anim_compare_sheet.gd -- "$TILES" "$@" || true
grep -E "ERROR|WARNING|ANIM_COMPARE" "$LOG" || true
if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error" "$LOG"; then
	echo "FAILED: script errors, strips not trustworthy" >&2
	exit 2
fi
python3 "$HERE/anim_compare_layout.py" "$TILES" "$OUT"
rm -rf "$TILES"
