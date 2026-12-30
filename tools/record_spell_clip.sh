#!/usr/bin/env bash
# Record one spell-gallery clip (docs/ascension/spell_gallery/clips/<name>.mp4)
# with the game's own F10 recorder (ui/RecordingWriter.gd), windowed.
#
#   tools/record_spell_clip.sh out.mp4 START_TICK [-- game args]
#
#   POP_CLIP_RES   window size (default 1280x720)
#   POP_CLIP_CROP  ffmpeg crop applied after (default: the 3D view only, i.e.
#                  without the 200 px side panel at 1280x720: 1080:720:200:0)
#   POP_CLIP_SCALE output size (default 810:540, the gallery's usual 3:2 clip)
#   POP_CLIP_SECS  keep this many seconds of the 10 s recording (default 7)
#
# Runs in the screenshot harness's state (level 2001 start, flyby off, no edge
# scroll); the shot itself is discarded. The recording starts at sim tick START_TICK (`--record-at`), so put the cast
# a little before it; the game is killed once the mp4 lands. Example (Land
# Bridge, caster's ramp cast at tick 30, record from tick 28):
#   tools/record_spell_clip.sh clip.mp4 28 -- --spell landbridge,60,40,30 --no-stats-hud
set -euo pipefail
OUT="$1"; START="$2"; shift 2
[ "${1:-}" = "--" ] && shift
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES="${POP_CLIP_RES:-1280x720}"
CROP="${POP_CLIP_CROP:-1080:720:200:0}"
SCALE="${POP_CLIP_SCALE:-810:540}"
SECS="${POP_CLIP_SECS:-7}"
LOG="$(mktemp "${TMPDIR:-/tmp}/popclip.XXXXXX")"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
(GODOT="$GODOT" "$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" \
	--resolution "$RES" --position 0,0 -- --resolution "$RES" --no-stats-hud \
	--shot "$LOG.png" --frames 20 --ticks "${POP_CLIP_TICKS:-$((START + 3000))}" --sim-ticks "${POP_CLIP_TICKS:-$((START + 3000))}" \
	--record-at "$START" "$@" || true) &
MP4=""
for _ in $(seq 1 600); do
	sleep 1
	if grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error" "$LOG"; then
		echo "script/shader errors in $LOG" >&2; pkill -f -- "$LOG" || true; exit 2
	fi
	MP4="$(sed -n 's/^RECORD_SAVED .* mp4=\(.*\.mp4\)$/\1/p' "$LOG" | head -1)"
	[ -n "$MP4" ] && break
done
sleep 1
pkill -f -- "$LOG" || true
[ -n "$MP4" ] && [ -f "$MP4" ] || { echo "no recording (see $LOG)" >&2; exit 1; }
ffmpeg -v error -y -i "$MP4" -t "$SECS" -vf "crop=$CROP,scale=$SCALE:flags=lanczos" \
	-an -c:v libx264 -pix_fmt yuv420p -crf 20 "$OUT"
echo "CLIP: $OUT ($(ffprobe -v error -show_entries stream=nb_frames -of csv=p=0 "$OUT") frames)"
# The recorder leaves its PNG frames (~50 MB a clip) and the raw mp4 in the
# game's user://recordings; the clip is all we keep, so drop both.
rm -rf "${MP4%.mp4}" "$MP4"
rm -f "$LOG"
