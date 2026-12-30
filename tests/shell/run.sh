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

# suite_pids - print the processes in the sessions of the suites, without
# zombies: those have ended, and only wait to be reaped.
suite_pids() {
    local sids stat line pid state
    sids=" $(cat "$OUT"/*.sid 2>/dev/null | tr '\n' ' ')"
    for stat in /proc/[0-9]*/stat; do
        read -r line 2>/dev/null <"$stat" || continue
        pid=${line%% *}
        # The name in parentheses may hold spaces: state, ppid, pgrp and the
        # session follow the last one.
        read -r state _ _ line _ <<<"${line##*) }"
        [[ "$state" != Z && "$sids" == *" $line "* ]] && echo "$pid"
    done
}

# end_suites - end what still runs in the sessions of the suites, also in process
# groups of its own (timeout makes one): SIGTERM, and SIGKILL for what is left
# after two seconds or started since. What left its session, such as a tmux
# server, stays.
end_suites() {
    local pids try empty=0
    for try in {1..50}; do
        pids=$(suite_pids)
        if [ -z "$pids" ]; then
            # Twice: one look can miss a child whose parent just ended.
            empty=$((empty + 1))
            [ "$empty" -lt 2 ] || break
            sleep 0.05
            continue
        fi
        empty=0
        if [ "$try" -gt 10 ]; then
            kill -KILL $pids 2>/dev/null
        elif [ "$try" -le 2 ]; then
            kill -TERM $pids 2>/dev/null
            kill -CONT $pids 2>/dev/null
        fi
        sleep 0.2
    done
}

# stop_suites <status> - end this script before its time.
stop_suites() {
    trap '' HUP INT TERM
    : >"$OUT/stopping" # a suite about to start ends at this file, see run_suite
    end_suites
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
# pwsh at once damage a shared one. It runs in a session of its own (its number
# in $OUT/<name>.sid): suite_pids finds its processes by it, and an interactive
# shell in a suite cannot stop at the terminal of this script. No signal is left
# ignored from outside: bash starts a background command with SIGINT and SIGQUIT
# ignored, and some suites test how an interrupt is handled.
run_suite() {
    local xdg="$OUT/$2.xdg" start=$SECONDS rc
    mkdir -p "$xdg/cache" "$xdg/data" "$xdg/config" || return 1
    XDG_CACHE_HOME="$xdg/cache" XDG_DATA_HOME="$xdg/data" XDG_CONFIG_HOME="$xdg/config" \
        setsid env --default-signal bash -c '
            echo "$$" >"$1" || exit 1
            [ ! -e "$2" ] && exec bash "$3"
        ' _ "$OUT/$2.sid" "$OUT/stopping" "$1" >"$OUT/$2.log" 2>&1 </dev/null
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
# A suite whose run_suite was killed may still write to its files.
end_suites

# The results, in the order of the names.
for test_file in "${SUITES[@]}"; do
    suite_name="$(basename "$test_file" .sh)"
    echo ""
    echo "================================================"
    echo "  Suite: $suite_name"
    echo "================================================"
    cat "$OUT/$suite_name.log" 2>/dev/null

    # Both counts come from the line that print_summary wrote for this suite
    # ("--- <name>: N passed, M failed ---"): labels of failed checks follow it
    # and may hold such words, and a suite may print the output of another one.
    # Two such lines would leave open which one counts.
    pass=0 fail=0 problem="no summary line"
    while IFS= read -r line; do
        [[ "${line#"--- $suite_name: "}" =~ ^([0-9]+)\ passed,\ ([0-9]+)\ failed\ ---$ ]] || continue
        [ "$problem" = "no summary line" ] && problem="" || problem="more than one summary line"
        pass=$((pass + 10#${BASH_REMATCH[1]})) fail=$((fail + 10#${BASH_REMATCH[2]}))
    done < <(grep -aE '^--- .* ---$' "$OUT/$suite_name.log" 2>/dev/null)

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
