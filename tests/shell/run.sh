#!/usr/bin/env bash
# run.sh — Run all shell tests, a few suites at a time, and display aggregated
# results. SHELL_TEST_JOBS sets how many run at once (default: one per CPU, at
# most 4); SHELL_TEST_JOBS=1 runs them one after the other.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

TOTAL_PASS=0
TOTAL_FAIL=0
ALL_ERRORS=()
SUITE_RESULTS=()

JOBS="${SHELL_TEST_JOBS:-}"
if [ -z "$JOBS" ]; then
    JOBS=$(nproc 2>/dev/null || echo 1)
    [ "$JOBS" -le 4 ] || JOBS=4
fi
case "$JOBS" in
    *[!0-9]* | 0*)
        echo "run.sh: SHELL_TEST_JOBS must be a positive number, not '$JOBS'" >&2
        exit 2
        ;;
esac

OUT="$(mktemp -d)" && [ -d "$OUT" ] || { echo "run.sh: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "${OUT:?}"' EXIT

# run_suite <file> <name> - run one suite, with its output in $OUT/<name>.log
# and its exit code in $OUT/<name>.rc. Each suite gets XDG directories of its
# own: pwsh keeps its startup profile cache under XDG_CACHE_HOME, and several
# pwsh at once damage a shared one.
run_suite() {
    local xdg="$OUT/$2.xdg" start=$SECONDS rc
    mkdir -p "$xdg/cache" "$xdg/data" "$xdg/config"
    XDG_CACHE_HOME="$xdg/cache" XDG_DATA_HOME="$xdg/data" XDG_CONFIG_HOME="$xdg/config" \
        bash "$1" >"$OUT/$2.log" 2>&1 </dev/null
    rc=$?
    echo "$rc" >"$OUT/$2.rc"
    # Shows which suites are done when the job is stopped before the end.
    echo "  finished: $2 (rc=$rc, $((SECONDS - start)) s)"
}

echo "Running the suites, $JOBS at a time"
running=0
for test_file in "$SCRIPT_DIR"/test_*.sh; do
    [ -f "$test_file" ] || continue
    if [ "$running" -ge "$JOBS" ]; then
        wait -n
        running=$((running - 1))
    fi
    run_suite "$test_file" "$(basename "$test_file" .sh)" &
    running=$((running + 1))
done
wait

# The results, in the order of the names.
for test_file in "$SCRIPT_DIR"/test_*.sh; do
    [ -f "$test_file" ] || continue
    suite_name="$(basename "$test_file" .sh)"
    echo ""
    echo "================================================"
    echo "  Suite: $suite_name"
    echo "================================================"

    output=$(cat "$OUT/$suite_name.log")
    # No exit code: the suite was killed with the shell that ran it.
    rc=$(cat "$OUT/$suite_name.rc" 2>/dev/null) || rc=1
    echo "$output"

    # Extract pass/fail from the summary line ("--- ...: N passed, M failed ---")
    pass=$(echo "$output" | grep -oP '\d+(?= passed)' | tail -1)
    fail=$(echo "$output" | grep -oP '\d+(?= failed)' | tail -1)

    pass=${pass:-0}
    fail=${fail:-0}

    # A suite that aborts under `set -e` prints no summary line, so the greps
    # above yield 0/0. Honor the exit code: a non-zero rc with no reported
    # failures means the suite crashed; count it as a failure instead of OK.
    if [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then
        fail=1
        ALL_ERRORS+=("$suite_name crashed (rc=$rc, no summary line emitted)")
    fi

    TOTAL_PASS=$((TOTAL_PASS + pass))
    TOTAL_FAIL=$((TOTAL_FAIL + fail))

    if [ "$fail" -gt 0 ]; then
        SUITE_RESULTS+=("  FAIL: $suite_name ($pass passed, $fail failed)")
    else
        SUITE_RESULTS+=("  OK:   $suite_name ($pass passed)")
    fi
done

echo ""
echo "================================================"
echo "  TOTAL: $TOTAL_PASS passed, $TOTAL_FAIL failed"
echo "================================================"
for line in "${SUITE_RESULTS[@]}"; do
    echo "$line"
done

if [ "${#ALL_ERRORS[@]}" -gt 0 ]; then
    echo ""
    echo "Crashed suites:"
    for err in "${ALL_ERRORS[@]}"; do
        echo "  $err"
    done
fi

if [ "$TOTAL_FAIL" -gt 0 ]; then
    exit 1
fi

echo ""
echo "All tests passed."
exit 0
