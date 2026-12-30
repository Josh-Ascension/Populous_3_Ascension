#!/usr/bin/env bash
# One smooth recording: Godot's own movie writer (--write-movie) at a fixed
# frame rate, so every frame is drawn however busy the machine is, and the two
# halves of a pair stay on the same game turn. Raw 1280x720 AVI, no sound kept.
#
#   tools/showcase/movie.sh OUT.avi EDITION TICKS [game args]
#
# A tick is 50 ms of play. Runs with default settings, in a user folder of its own.
# rec.sh is the other recorder (the game's F10 one, in real time).
set -euo pipefail
OUT="$1"; ED="$2"; TICKS="$3"; shift 3
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
NAME="Populous Movie"
[ ! -e override.cfg ] || { echo "FAILED: override.cfg exists; move it away first"; exit 1; }
LOG="$(mktemp "${TMPDIR:-/tmp}/popmovie.XXXXXX")"
trap 'rm -rf override.cfg "$LOG" "$LOG.png" "$HOME/Library/Application Support/$NAME" "$HOME/.local/share/$NAME"' EXIT
printf '[application]\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="%s"\n' "$NAME" > override.cfg
GODOT="${GODOT:-$(tools/godot_bin.sh)}" \
	tools/godot_window.sh "$LOG" --path "$PWD" --resolution 1280x720 --position 0,0 \
	--write-movie "$OUT" --fixed-fps "${FPS:-30}" -- --resolution 1280x720 \
	--shot "$LOG.png" --frames 20 --sim-ticks "$TICKS" --edition "$ED" --gfx "look=$ED" \
	--rules faithful --deterministic --msg-auto-ok --no-stats-hud --hover-at 1270,5 "$@" || true
grep -E "SCRIPT ERROR|SHADER ERROR|Parse Error" "$LOG" && exit 2
[ -s "$OUT" ] || { tail -5 "$LOG"; echo "FAILED: no movie"; exit 1; }
echo "MOVIE: $OUT $(ffprobe -v error -show_entries format=duration,size -of csv=p=0 "$OUT")"
