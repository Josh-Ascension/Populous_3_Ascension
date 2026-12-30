#!/usr/bin/env bash
# One showcase recording: the game's own F10 recorder (--record-at), 1280x720.
#
#   tools/showcase/rec.sh OUT.mp4 EDITION RECORD_TICK [game args]
#
# EDITION is faithful | ascension: it sets --edition AND the look. Both halves
# of a pair run the same simulation (--rules faithful unless the caller passes
# --rules), so only the look differs. The recording is the raw full 1280x720
# frame (side panel included); tools/showcase/enc.py crops, labels and joins.
# The clip is found from the log's RECORD_SAVED line (never by listing the
# user's recordings folder, which holds the owner's own F10 captures), copied
# out, and the recorder's frame folder and mp4 are deleted. One Godot at a time.
set -euo pipefail
OUT="$1"; ED="$2"; START="$3"; shift 3
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RULES="--rules faithful"; case " $* " in *" --rules "*) RULES="" ;; esac
LOG="$(mktemp "${TMPDIR:-/tmp}/popshowcase.XXXXXX")"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/../godot_bin.sh")}"
while pgrep -x godot >/dev/null; do sleep 5; done
(GODOT="$GODOT" "$PROJ/tools/godot_window.sh" "$LOG" --path "$PROJ" \
	--resolution 1280x720 --position 0,0 ${ENGINE_ARGS:-} -- --resolution 1280x720 \
	--edition "$ED" --gfx "look=$ED" --gfx sky_wind=0 --deterministic --msg-auto-ok --no-stats-hud \
	--shot "$LOG.png" --frames 20 --ticks $((START + 100000)) --sim-ticks $((START + 100000)) \
	--record-at "$START" --record-seconds "${REC_SECONDS:-10}" $RULES "$@" || true) &
MP4=""
for _ in $(seq 1 1800); do
	sleep 1
	if [ -z "${REC_IGNORE_ERRORS:-}" ] && grep -qE "SCRIPT ERROR|SHADER ERROR|Parse Error" "$LOG"; then
		echo "script/shader errors in $LOG" >&2; break
	fi
	MP4="$(sed -n 's/^RECORD_SAVED .* mp4=\(.*\.mp4\)$/\1/p' "$LOG" | head -1)"
	[ -n "$MP4" ] && break
done
sleep 1
pkill -f -- "$LOG" || true
[ -n "$MP4" ] && [ -f "$MP4" ] || { echo "no recording (see $LOG)" >&2; exit 1; }
cp "$MP4" "$OUT"
rm -rf "${MP4%.mp4}" "$MP4"
grep -E "^RECORD_(START|END) [0-9]+ turn=" "$LOG" | cut -c1-90 || true
rm -f "$LOG" "$LOG.png"
echo "REC: $OUT"
