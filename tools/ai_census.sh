#!/usr/bin/env bash
# What the campaign's computer players actually ask for — see tools/ai_census.gd.
#
#   tools/ai_census.sh [turns] [--blue] [--legacy-attribs] [--json path]
#                                           (default 2000 turns)
#
# --legacy-attribs loads each CPATR's 48 attribute bytes as INT_ATTR_* (the
# reading before B-AIW5; the engine zeroes them and starts only SPELL_DELAY=12).
# --json writes per-script command counts and a behaviour signature (internals
# read, tasks taken, ATTACK outcomes, brain starts, final attributes) for
# diffing two runs.
#
# --blue gives BLUE an estate as well as the AI and its rival. Off by default
# because it moves the sixteen INT_B_BUILDING_* symbols off zero; on, it is the
# only way to answer `NAV_CHECK BLUE`, which is what 9 of the 11 NAV_CHECK
# scripts ask first.
#
# 200 turns is ~30 s for all 58 scripts. It gets SLOWER as the seam answers
# more, which is the right direction — a script that can evaluate its
# conditions takes more branches per turn than one that cannot — but 500 turns
# is a couple of minutes now, so it is not the default.
#
# Headless is fine here: it runs the script VM, draws nothing, and the dummy
# rendering driver CLAUDE.md warns about only matters to screenshots.
set -euo pipefail
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
TURNS=2000
if [ $# -gt 0 ] && [ -z "${1//[0-9]/}" ]; then
	TURNS="$1"
	shift
fi
"$GODOT" --headless --path "$PROJ" --script res://tools/ai_census.gd \
	-- --turns "$TURNS" "$@" 2>&1 | grep -vE '^(Godot Engine|Metal|OpenGL|Vulkan)'
