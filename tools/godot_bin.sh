#!/usr/bin/env bash
# Print the Godot this project runs on. Every tools/*.sh asks here when GODOT is
# not set, so the version is named in ONE place. GODOT=<path> still wins.
# Refuses an older engine: 4.6.3 opens the project, so a stale copy would
# otherwise run every check on the wrong engine without a word.
set -euo pipefail
WANT=4.8
tried=""
for g in "/Applications/Godot $WANT.app/Contents/MacOS/Godot" \
		"$(command -v godot || true)" \
		"$HOME/godot/godot" \
		/Applications/Godot.app/Contents/MacOS/Godot; do
	[ -n "$g" ] && [ -x "$g" ] || continue
	v="$("$g" --version 2>/dev/null | tail -1)"
	case "$v" in "$WANT".*) echo "$g"; exit 0 ;; esac
	tried="$tried $g ($v)"
done
echo "Godot $WANT not found (set GODOT=<path>).${tried:+ Found only:$tried}" >&2
exit 1
