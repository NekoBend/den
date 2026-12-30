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

SUITES=()
for test_file in "$SCRIPT_DIR"/test_*.sh; do
    [ -f "$test_file" ] && SUITES+=("$test_file")
done
if [ "${#SUITES[@]}" -eq 0 ]; then
    echo "run.sh: no test_*.sh in $SCRIPT_DIR" >&2
    exit 1
fi

OUT="$(mktemp -d)" && [ -d "$OUT" ] || { echo "run.sh: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "${OUT:?}"' EXIT

# Job control gives each suite a process group of its own, so that a stopped
# run can end the suite with all that it started, and leaves SIGINT and SIGQUIT
# at their defaults in it: bash starts a background command with both ignored
# otherwise, and some suites test how an interrupt is handled.
set -m

# stop_suites <status> - end the suites that still run, then this script.
stop_suites() {
    local pid
    trap '' HUP INT TERM
    for pid in $(jobs -pr); do
        kill -TERM -- "-$pid" 2>/dev/null
    done
    wait
    echo "run.sh: stopped before the end" >&2
    exit "$1"
}
trap 'stop_suites 129' HUP
trap 'stop_suites 130' INT
trap 'stop_suites 143' TERM

# run_suite <file> <name> - run one suite, with its output in $OUT/<name>.log
# and its exit code in $OUT/<name>.rc. Each suite gets XDG directories of its
# own: pwsh keeps its startup profile cache under XDG_CACHE_HOME, and several
# pwsh at once damage a shared one.
run_suite() {
    local xdg="$OUT/$2.xdg" start=$SECONDS rc
    mkdir -p "$xdg/cache" "$xdg/data" "$xdg/config" || return 1
    XDG_CACHE_HOME="$xdg/cache" XDG_DATA_HOME="$xdg/data" XDG_CONFIG_HOME="$xdg/config" \
        bash "$1" >"$OUT/$2.log" 2>&1 </dev/null
    rc=$?
    echo "$rc" >"$OUT/$2.rc"
    # Shows which suites are done when the job is stopped before the end.
    echo "  finished: $2 (rc=$rc, $((SECONDS - start)) s)"
}

echo "Running ${#SUITES[@]} suites, $JOBS at a time"
running=0
for test_file in "${SUITES[@]}"; do
    if [ "$running" -ge "$JOBS" ]; then
        wait -n
        running=$((running - 1))
    fi
    run_suite "$test_file" "$(basename "$test_file" .sh)" &
    running=$((running + 1))
done
wait

# The results, in the order of the names.
for test_file in "${SUITES[@]}"; do
    suite_name="$(basename "$test_file" .sh)"
    echo ""
    echo "================================================"
    echo "  Suite: $suite_name"
    echo "================================================"
    cat "$OUT/$suite_name.log" 2>/dev/null

    # Both counts come from one line, the last that print_summary wrote
    # ("--- <name>: N passed, M failed ---"): labels of failed checks follow
    # it and may hold such words too.
    pass=0 fail=0 problem=""
    summary=$(grep -aE '^--- .*: [0-9]+ passed, [0-9]+ failed ---$' "$OUT/$suite_name.log" 2>/dev/null | tail -n 1)
    if [[ "$summary" =~ :\ ([0-9]+)\ passed,\ ([0-9]+)\ failed\ ---$ ]]; then
        pass=$((10#${BASH_REMATCH[1]})) fail=$((10#${BASH_REMATCH[2]}))
    else
        problem="no summary line"
    fi

    # No failure in the summary is not enough: a suite that was killed, or that
    # ended by an error, counts as failed. The exit code is missing or empty
    # when the shell around the suite was killed too.
    rc=$(cat "$OUT/$suite_name.rc" 2>/dev/null)
    if [[ ! "$rc" =~ ^[0-9]+$ ]]; then
        problem="${problem:+$problem, }no exit code"
    elif [ "$rc" -ne 0 ] && [ "$fail" -eq 0 ]; then
        problem="${problem:+$problem, }rc=$rc"
    fi
    if [ -n "$problem" ]; then
        fail=$((fail + 1))
        ALL_ERRORS+=("$suite_name ($problem)")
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
