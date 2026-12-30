#!/usr/bin/env bash
# The GDScript suite in SHARDS, one Godot process each:
#
#   tools/run_tests_shards.sh [N] [k ...]  # default 4 shards; k = run only those (1-based)
#
# For machines whose memory cannot hold the whole suite in one process. Run on
# a 15 GB cloud container (2026-11-14), tools/run_tests.sh's single process grew
# to 14 GB RSS in the deferred (live-tree) tests and the kernel killed it — and
# run_tests.sh then went on to the Python tests, so the only summary line left
# in the log was the PYTHON one ("6484 passed"). Each shard here is the same
# Godot command with POP_TEST_ONLY naming a contiguous block of the `_run(...)`
# list in tests/run_tests.gd, and each gets the same verdicts as run_tests.sh:
# SCRIPT ERROR / Parse Error, engine ERROR lines off the allowlist, a missing
# summary line (a killed or crashed process), and failed checks. The totals are
# summed. A filtered run never writes the per-test counts file, so the COUNT
# MOVED drift report is not available here — run the plain suite for that.
# The Python tests then run exactly as in run_tests.sh.
set -uo pipefail
# shellcheck source=tools/engine_errors.sh
source "$(dirname "${BASH_SOURCE[0]}")/engine_errors.sh"
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-$("$(dirname "${BASH_SOURCE[0]}")/godot_bin.sh")}"
N="${1:-4}"
shift || true
WANT=" $* "

mapfile -t NAMES < <(grep -oE '^\s*_run\("[a-zA-Z0-9_]+"\)' "$PROJ/tests/run_tests.gd" \
	| sed -E 's/.*_run\("([^"]+)"\).*/\1/' | awk '!seen[$0]++')
TOTAL=${#NAMES[@]}
PER=$(( (TOTAL + N - 1) / N ))
P=0; F=0; S=0; BAD=0
for (( k = 0; k < N; k++ )); do
	if [ "$WANT" != "  " ] && [[ "$WANT" != *" $((k + 1)) "* ]]; then continue; fi
	ONLY="$(IFS=,; echo "${NAMES[*]:$((k * PER)):$PER}")"
	[ -z "$ONLY" ] && continue
	LOG="$(mktemp "${TMPDIR:-/tmp}/poptests_shard.XXXXXX")"
	POP_TEST_ONLY="$ONLY" "$GODOT" --headless --path "$PROJ" --log-file "$LOG.godot.log" \
		--script res://tests/run_tests.gd >"$LOG" 2>&1
	RC=$?
	SUM="$(grep -E '^[0-9]+ passed, [0-9]+ failed, [0-9]+ skipped' "$LOG" | tail -1)"
	echo "=== shard $((k + 1))/$N (tests $((k * PER + 1))..$(( (k + 1) * PER < TOTAL ? (k + 1) * PER : TOTAL )) of $TOTAL) rc=$RC: ${SUM:-NO SUMMARY}"
	grep -E '^\s*FAIL' "$LOG" || true
	if grep -qE "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG"; then
		echo "RESULT: FAILED — shard $((k + 1)) has script errors; its 'N passed' is NOT trustworthy" >&2
		grep -E -A3 "SCRIPT ERROR|Parse Error|Failed to load script" "$LOG" | head -40 >&2
		BAD=1
	fi
	ENGINE_ERRS="$(engine_errors "$LOG" "$PROJ/tools/engine_error_allowlist_suite.txt")"
	if [ -n "$ENGINE_ERRS" ]; then
		echo "RESULT: FAILED — shard $((k + 1)) has engine ERROR lines off the allowlist; passed count NOT trustworthy" >&2
		echo "$ENGINE_ERRS" | head -20 >&2
		BAD=1
	fi
	if [ -z "$SUM" ]; then
		echo "RESULT: FAILED — shard $((k + 1)) printed no summary (killed? out of memory?); passed count NOT trustworthy" >&2
		tail -5 "$LOG" >&2
		BAD=1
	else
		read -r p _ f _ s _ <<<"$SUM"
		P=$((P + p)); F=$((F + f)); S=$((S + s))
	fi
	rm -f "$LOG" "$LOG.godot.log"
done
echo
echo "$P passed, $F failed, $S skipped (GDScript suite, $N shards, $TOTAL tests)"
[ "$F" -gt 0 ] && BAD=1

for t in "$PROJ"/tools/test_*.py; do
	[ -e "$t" ] || continue
	echo "--- $(basename "$t") ---"
	if ! python3 "$t"; then
		echo "--- PYTHON TEST FAILED: $(basename "$t") ---" >&2
		BAD=3
	fi
done
exit $BAD
