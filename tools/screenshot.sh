#!/usr/bin/env bash
# Render the project and save a screenshot PNG, then quit.
#
#   tools/screenshot.sh out.png [frames] [-- extra game args]
#
# Extra args are forwarded to the game, e.g. camera framing:
#   tools/screenshot.sh /tmp/s.png 45 --cam-dist 28 --cam-yaw 0.64 --cam-pitch 0.06
#
# Renders 1280x720 by default; override with POP_SHOT_RES:
#   POP_SHOT_RES=640x480 tools/screenshot.sh /tmp/s.png 45 --debug-hud
# Anything derived from the render resolution (UI scale, the VCONFIG camera
# mode picked by window height) MUST be verified away from the default —
# verifying only at 720p has hidden real bugs (see CLAUDE.md).
#
# Terrain-shader perf A/B on a shared machine — compare INSIDE one run, since
# another process's GPU load moves separate runs by more than the effect:
#   tools/screenshot.sh /tmp/s.png 60 --ticks 400 --gfx vsync=0 \
#       --ab-shader /abs/path/variant.gdshader     # -> PERF_AB line + s.b.png
# (tools/ScreenshotHarness.gd documents the blocks and the frozen-frame diff.)
#
# Runs WINDOWED on purpose: Godot's --headless mode uses a dummy rendering
# driver and writes a blank image. A window will flash on screen; that's fine.
#
# On macOS the window is launched via `open -g` so it does NOT steal keyboard
# focus from whatever you are typing into. That costs us the process's stdout,
# so Godot is told to write its log to a file instead (--log-file). Set
# POP_SHOT_FOCUS=1 to go back to the plain foreground launch.
#
# A run with --ticks N that "stalls" near tick 124 on level 2001 is NOT a hang:
# the level-1 script raises a modal message box (MSG_OPEN ... lang00=611) and
# the sim is faithfully paused behind it, so tick N is never reached and the
# harness times out into SHOT_NOTE's forced draw. Add --msg-auto-ok to press OK
# as a player would. (Checked 2026-10-22 with --worship: the stall is identical
# without it - the flag was never the cause.)
#
# Fails loudly on GDScript errors — a screenshot of an error screen is worse
# than no screenshot, because it looks like success.
set -euo pipefail

OUT="${1:-/tmp/pop_shot.png}"
FRAMES="${2:-30}"
RES="${POP_SHOT_RES:-1280x720}"
shift $(( $# > 2 ? 2 : $# ))   # remaining args pass through to the game
source "$(dirname "${BASH_SOURCE[0]}")/engine_errors.sh"
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"

case "$OUT" in
	/*) ;;
	*) OUT="$PWD/$OUT" ;;
esac

rm -f "$OUT"
LOG="$(mktemp "${TMPDIR:-/tmp}/popshot.XXXXXX")"
GODOT="$GODOT" "$(dirname "${BASH_SOURCE[0]}")/godot_window.sh" "$LOG" \
	--path "$PROJ" --resolution "$RES" --position 0,0 \
	-- --resolution "$RES" --shot "$OUT" --frames "$FRAMES" "$@"

grep -vE '^\s*$' "$LOG" || true

if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error|Failed to load script|SCREENSHOT_FAILED" "$LOG"; then
	echo "--- SCRIPT OR SHADER ERRORS DETECTED: screenshot is not trustworthy ---" >&2
	rm -f "$LOG"
	exit 2
fi

# A bare engine "ERROR:" line (not SCRIPT ERROR): a failed engine call, e.g. an
# untriangulable polygon. Only the shutdown leak report is allowlisted.
ENGINE_ERRS="$(engine_errors "$LOG")"
if [ -n "$ENGINE_ERRS" ]; then
	echo "--- ENGINE ERRORS DETECTED (FAILED; screenshot is not trustworthy) ---" >&2
	echo "$ENGINE_ERRS" >&2
	rm -f "$LOG"
	exit 2
fi
rm -f "$LOG"

if [ -f "$OUT" ]; then
	echo "OK: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
else
	echo "FAILED: no screenshot written to $OUT" >&2
	exit 1
fi
