#!/usr/bin/env bash
# Run Godot with a real window WITHOUT stealing keyboard focus.
#
#   tools/godot_window.sh <logfile> <engine args...> [-- <game args...>]
#
# Godot has to render into an on-screen window — --headless swaps in a dummy
# rendering driver and writes a blank image — but a window that grabs focus
# mid-keystroke is disruptive, and background agents can open several at once.
#
# On macOS we launch through `open -g` (LaunchServices does not bring the app
# to the foreground) with `-n` (a fresh instance, so a running editor is
# neither reused nor disturbed). That costs us the child's stdout and its PID,
# so instead Godot writes its own log via --log-file, and we wait for the
# instance by looking for a Godot process whose argv carries that unique path.
#
# `open` also launches the app with cwd `/`, NOT this shell's cwd — so every
# path argument is made absolute below before the handoff. Before that fix,
# `--path .` silently became `--path /`, Godot found no project there and sat
# in the Project Manager forever (log stops after the two-line GL header),
# and the wait below ate its whole 180s ceiling.
#
# Set POP_SHOT_FOCUS=1 to go back to the plain foreground launch.
set -euo pipefail

LOG="$1"; shift
case "$LOG" in /*) ;; *) LOG="$PWD/$LOG" ;; esac
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"

# Resolve $GODOT to the .app bundle it lives in, if any. tools/godot_bin.sh
# answers with a path inside /Applications/Godot 4.8.app, so this finds it.
# POP_MUTE=1: no sound at all (someone is on a call while this runs).
[ -z "${POP_MUTE:-}" ] || set -- --audio-driver Dummy "$@"

APP=""
if [ -z "${POP_SHOT_FOCUS:-}" ] && [ "$(uname)" = "Darwin" ]; then
	REAL="$(readlink -f "$GODOT" 2>/dev/null || echo "$GODOT")"
	case "$REAL" in
		*.app/Contents/MacOS/*) APP="${REAL%%.app/Contents/MacOS/*}.app" ;;
	esac
	[ -d "$APP" ] || APP=""
fi

if [ -z "$APP" ]; then
	"$GODOT" "$@" >"$LOG" 2>&1 || true
	exit 0
fi

front_pid() { lsappinfo info -only pid "$(lsappinfo front 2>/dev/null)" 2>/dev/null | sed 's/.*=//'; }
front_app() { lsappinfo info -only bundlepath "$(lsappinfo front 2>/dev/null)" 2>/dev/null | sed 's/.*=//; s/^"//; s/"$//'; }

# Whoever is in front RIGHT NOW is who should still be in front afterwards.
# This has to be sampled before the launch: a moment later Godot itself is
# frontmost, and restoring focus "back" to Godot would be worse than useless.
PREV_APP=""
if [ -z "${POP_SHOT_KEEP_FOCUS:-}" ] && command -v lsappinfo >/dev/null 2>&1; then
	PREV_APP="$(front_app)"
	case "$PREV_APP" in */Godot.app) PREV_APP="" ;; esac
fi

# --log-file is an ENGINE argument, so it has to go before the `--` that hands
# the rest to the game. Split the caller's arguments on that separator.
# While splitting, absolutize path-valued arguments against OUR cwd — the
# `open`-launched instance runs from `/`, where a relative path means
# something else or nothing (see header).
ENGINE=(); GAME=(); split=0; expect_path=""
for a in "$@"; do
	if [ "$split" -eq 0 ] && [ "$a" = "--" ]; then split=1; continue; fi
	if [ -n "$expect_path" ]; then
		case "$a" in /*) ;; *) a="$PWD/$a" ;; esac
		expect_path=""
	else
		case "$a" in --path|--log-file|--shot) expect_path=1 ;; esac
	fi
	if [ "$split" -eq 0 ]; then ENGINE+=("$a"); else GAME+=("$a"); fi
done

# A --path with no project lands in the Project Manager, which never exits on
# its own — the hang shows nothing but the two-line GL header in the log.
# Refuse it up front instead.
prev=""
for a in ${ENGINE[@]+"${ENGINE[@]}"}; do
	if [ "$prev" = "--path" ] && [ ! -f "$a/project.godot" ]; then
		echo "godot_window.sh: no project.godot under --path '$a'" >&2
		exit 1
	fi
	prev="$a"
done

if [ "$split" -eq 1 ]; then
	open -g -n -a "$APP" --args "${ENGINE[@]}" --log-file "$LOG" \
		-- ${GAME[@]+"${GAME[@]}"} || true
else
	open -g -n -a "$APP" --args "${ENGINE[@]}" --log-file "$LOG" || true
fi

# `open` returns as soon as the app is launched, so wait on the instance here.
# Match on the process NAME as well as the log path: this script and `open`
# both carry the log path in their own argv, and matching argv alone would
# find them instead and either hang or fall through early.
ours() {
	pgrep -ix godot 2>/dev/null | while read -r p; do
		if ps -o args= -p "$p" 2>/dev/null | grep -qF -- "$LOG"; then echo "$p"; fi
	done
}

# Godot's macOS build calls activateIgnoringOtherApps: on startup, so it drags
# itself to the front whatever we do — `open -g` and the no_focus window flag
# are both overridden by it. Measured: it then holds focus for the whole run,
# which is ten seconds of swallowed keystrokes per screenshot. So take focus
# back instead. This only ever fires when the frontmost app is one of the PIDs
# we launched ourselves, so an editor you are working in is never touched, and
# focus follows you if you switch apps mid-run. POP_SHOT_KEEP_FOCUS=1 turns it
# off. The restore count is capped so that a Godot build which re-activates
# every frame degrades into "you lose focus" rather than a flicker war.
if [ -n "$PREV_APP" ]; then
	(
		prev="$PREV_APP"; restores=0
		while [ "$restores" -lt 5 ]; do
			sleep 0.2
			pid="$(front_pid)"
			[ -n "$pid" ] || continue
			if echo " $(ours | tr '\n' ' ')" | grep -q " $pid "; then
				open -a "$prev" >/dev/null 2>&1 || true
				restores=$((restores + 1))
				sleep 0.6          # let the switch settle before re-checking
			else
				app="$(front_app)"
				case "$app" in
					""|*/Godot.app) ;;   # never aim a restore at Godot itself
					*) prev="$app" ;;
				esac
			fi
		done
	) &
	WATCHER=$!
	trap 'kill "$WATCHER" 2>/dev/null || true' EXIT
fi

for _ in $(seq 1 100); do            # appear — launch takes about a second
	[ -n "$(ours)" ] && break
	sleep 0.2
done
# POP_SHOT_TIMEOUT (seconds) raises the ceiling for long-session perf runs.
for _ in $(seq 1 $(( ${POP_SHOT_TIMEOUT:-180} * 5 ))); do   # ...then finish
	[ -z "$(ours)" ] && break
	sleep 0.2
done
