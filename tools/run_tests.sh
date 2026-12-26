#!/usr/bin/env bash
# Run the test suite. Headless is fine here — no rendering involved.
#
# Three things run side by side: the slowest tests, every other test, and the
# Python checks. POP_TEST_JOBS=1 runs them one after another instead (less
# memory). POP_TEST_ONLY=test_a,test_b runs just those, without the Python.
set -euo pipefail
# shellcheck source=tools/engine_errors.sh
source "$(dirname "${BASH_SOURCE[0]}")/engine_errors.sh"

PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$(command -v godot || echo /Applications/Godot.app/Contents/MacOS/Godot)}"

# The slowest tests: pure arithmetic against the exe's answers, about as long as
# all the others together (SLOW_TEST lines name the candidates). They write no
# files, which is what makes them safe beside the rest.
SLOW="test_engine_oracle,test_nav_check,test_oracle_ai_shaman_available"
SLOW="$SLOW,test_oracle_shaman_death_mana,test_oracle_ai_attack_gather"
SLOW="$SLOW,test_oracle_ai_attack_fight_shot,test_oracle_ai_attack_marker_spell"

# One Godot run of the suite. Returns its verdict: 0, 1 (a check failed), 2
# (script errors) or 4 (engine errors).
godot_tests() {
	local LOG RC ENGINE_ERRS TREE_ERRS
	# GNU mktemp (Linux cloud sessions) wants the X's in the template that BSD
	# `mktemp -t prefix` (macOS) adds for itself; this form works on both.
	LOG="$(mktemp "${TMPDIR:-/tmp}/poptests.XXXXXX")"
	RC=0
	# --log-file keeps Godot's own file logger out of user://logs, where it would
	# rotate away the logs of a real game session played on the same machine.
	"$GODOT" --headless --path "$PROJ" --log-file "$LOG.godot.log" \
		--script res://tests/run_tests.gd >"$LOG" 2>&1 || RC=$?

	grep -vE "^\s*$|^Godot Engine|^ *$" "$LOG" || true

	if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG"; then
		# THE SUMMARY LINE ABOVE IS A LIE WHEN THIS FIRES, and saying so in words
		# that survive a careless grep is the whole point of this message.
		#
		# Godot aborts a function on a runtime script error and carries on, so a
		# test that dies halfway contributes its first few checks and none of the
		# rest — and still prints "N passed, 0 failed". `_run`'s no-checks guard
		# only catches a test that dies on its FIRST line, and the COUNT MOVED
		# detector needs a correct count to move away from, so neither sees a test
		# that was born broken. This grep does see it, and it has done since the
		# day it was written.
		#
		# It went unnoticed for a session anyway, because every invocation looked
		# like `tools/run_tests.sh 2>&1 | grep -E "FAIL|passed,"` — a pipe throws
		# away the exit code, and neither "SCRIPT ERROR" nor a bare marker line
		# matches that pattern. So the message below deliberately contains both
		# FAILED and passed: whatever the caller greps for, this line comes back
		# with it. `test_building_debris` ran 11 of its 248 checks for two days
		# behind exactly that blind spot.
		echo "RESULT: FAILED — script errors above; the 'N passed' summary is NOT trustworthy" >&2
		echo "--- SCRIPT ERRORS ---" >&2
		rm -f "$LOG"; return 2
	fi

	# Bare engine errors ("ERROR: ..." lines, not SCRIPT ERROR): a failed engine
	# call such as an untriangulable polygon or a bad node access. The ones a clean
	# run prints are allowlisted in tools/engine_error_allowlist*.txt; any other
	# fails the run, and a !is_inside_tree() error (a test run before the tree is live)
	# is a failure too: the cap is 0.
	ENGINE_ERRS="$(engine_errors "$LOG" "$(dirname "${BASH_SOURCE[0]}")/engine_error_allowlist_suite.txt")"
	TREE_ERRS="$(grep -c 'ERROR: Condition "!is_inside_tree()" is true' "$LOG" || true)"
	if [ -n "$ENGINE_ERRS" ] || [ "${TREE_ERRS:-0}" -gt "${POP_TREE_ERRS_MAX:-0}" ]; then
		# Same rule as above: this line carries both FAILED and passed so a grep
		# for either brings it back.
		echo "RESULT: FAILED — engine ERROR lines not on the allowlist; the 'N passed' summary is NOT trustworthy" >&2
		echo "--- ENGINE ERRORS ---" >&2
		[ -n "$ENGINE_ERRS" ] && echo "$ENGINE_ERRS" >&2
		[ "${TREE_ERRS:-0}" -gt "${POP_TREE_ERRS_MAX:-0}" ] && echo "!is_inside_tree() errors: $TREE_ERRS (cap ${POP_TREE_ERRS_MAX:-0})" >&2
		rm -f "$LOG"; return 4
	fi
	rm -f "$LOG"
	return "$RC"
}

# Python binary-parser tests (CLAUDE.md rule 6). These are self-contained —
# they embed their own vectors and need nothing from oldgamefiles/.
python_tests() {
	local t bad=0
	for t in "$PROJ"/tools/test_*.py; do
		[ -e "$t" ] || continue
		echo "--- $(basename "$t") ---"
		if ! python3 "$t"; then
			echo "--- PYTHON TEST FAILED: $(basename "$t") ---" >&2
			bad=3
		fi
	done
	return "$bad"
}

if [ -n "${POP_TEST_ONLY:-}" ]; then
	RC=0; godot_tests || RC=$?
	exit "$RC"
fi

OUT="$(mktemp -d "${TMPDIR:-/tmp}/poptests.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; exit 130' INT TERM
# Each part's output goes to its own file, printed whole when all are done.
part() {   # part <name> <command...>
	local name=$1 rc=0; shift
	"$@" >"$OUT/$name" 2>&1 || rc=$?
	echo "$rc" >"$OUT/$name.rc"
}
if [ "${POP_TEST_JOBS:-3}" = 1 ]; then
	part rest godot_tests
	part python python_tests
	PARTS="rest python"
else
	POP_TEST_ONLY="$SLOW" part slow godot_tests &
	POP_TEST_SKIP="$SLOW" part rest godot_tests &
	part python python_tests &
	wait
	PARTS="slow rest python"
fi
RC=0; SUMMARY=""
for p in $PARTS; do
	cat "$OUT/$p"
	r="$(cat "$OUT/$p.rc" 2>/dev/null || echo 5)"      # no verdict: it was killed
	[ "$r" = 0 ] || { RC=$r; echo "RESULT: FAILED — the $p part exited $r" >&2; }
done
for p in slow rest; do
	[ -f "$OUT/$p" ] && SUMMARY="$SUMMARY$(grep -E '^[0-9]+ passed, [0-9]+ failed' "$OUT/$p" | tail -1)
"
done
echo "$SUMMARY" | awk '/passed/{p+=$1; f+=$3; s+=$5} END{printf "ALL GAME TESTS: %d passed, %d failed, %d skipped\n", p, f, s}'
exit "$RC"
