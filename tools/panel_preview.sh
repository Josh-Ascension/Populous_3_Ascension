#!/usr/bin/env bash
# Screenshot ui/SidePanel.gd (units row) on its own, without Main.tscn.
#
#   tools/panel_preview.sh out.png [frames] [-- extra args]
#
# Same rules as tools/screenshot.sh: windowed (--headless writes a blank
# image), launched through godot_window.sh so it does not steal focus, and it
# fails loudly on a script error. The ScreenshotHarness autoload does the
# capture, which is why a scene other than Main.tscn works at all.
#
# Extra args go to tools/PanelPreview.gd:
set -euo pipefail

# THE PREVIEW SCENES MUST HOLD FOCUS, and this is the only place that says so.
# `godot_window.sh` hands focus straight back to whoever had it, which is right
# for `screenshot.sh`: Main.tscn runs a 20 Hz `_physics_process`, so its main
# loop stays scheduled even when the window is behind. A PREVIEW scene is
# static — nothing asks for a frame — and macOS then schedules the unfocused
# window at about ONE frame per second. Measured on this harness: the same
# 20-frame capture takes 3.3 s focused and 3 m 41 s unfocused, which is past
# godot_window.sh's 180 s ceiling, so the script reports "no screenshot
# written" and looks like a broken tool rather than a slow one. Set
# POP_SHOT_FOCUS=0 to opt out and watch it fail.
export POP_SHOT_FOCUS="${POP_SHOT_FOCUS:-1}"

OUT="${1:-/tmp/pop_panel.png}"
FRAMES="${2:-40}"
RES="${POP_SHOT_RES:-1280x720}"
shift $(( $# > 2 ? 2 : $# ))
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"

case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
rm -f "$OUT"
LOG="$(mktemp "${TMPDIR:-/tmp}/poppanel.XXXXXX")"
GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 \
	res://tools/panel_preview.tscn \
	-- --shot "$OUT" --frames "$FRAMES" "$@"

grep -vE '^\s*$' "$LOG" || true

# `^ERROR:` is in this list and is not in the other previews'. A drawing call
# made outside a draw pass reports exactly that and nothing else — the
# screenshot still saves, and it looks perfect. This harness caught one on its
# first run, so the check earns its place here.
if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script|SCREENSHOT_FAILED|^ERROR:" "$LOG"; then
	echo "--- SCRIPT ERRORS DETECTED: screenshot is not trustworthy ---" >&2
	rm -f "$LOG"; exit 2
fi
rm -f "$LOG"

if [ -f "$OUT" ]; then
	echo "OK: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
else
	echo "FAILED: no screenshot written to $OUT" >&2
	exit 1
fi
