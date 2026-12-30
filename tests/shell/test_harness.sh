#!/usr/bin/env bash
# test_harness.sh - Tests for helpers.sh itself: the temp workspace every suite
# works in, and what happens when it cannot be made.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/helpers.sh"

HARNESS_HELPERS="$SCRIPT_DIR/helpers.sh"

echo "================================================"
echo "  Testing the shell test harness (helpers.sh)"
echo "================================================"

# source_helpers_with <setup> - source helpers.sh in a child bash after running
# <setup> there, then reset the fixtures the way every suite does and print
# SUITE CONTINUED. rm and mkdir are functions that print what they were asked
# to run, so a reset of an empty WORK (rm -rf /*) shows up in the output
# instead of running. The child's TMPDIR is under WORK, so the temp directory
# a working mktemp makes there (which the stubbed rm cannot remove) goes when
# this suite's does.
CHILD_TMP="$WORK/child-tmp"
mkdir -p "$CHILD_TMP"
source_helpers_with() {
    TMPDIR="$CHILD_TMP" bash -c '
        rm() { echo "WOULD RUN: rm $*"; }
        mkdir() { echo "WOULD RUN: mkdir $*"; }
        eval "$1"
        source "$2"
        setup_fixtures
        echo "SUITE CONTINUED"
    ' _ "$1" "$HARNESS_HELPERS" 2>&1
}

echo "[harness] mktemp that fails stops the suite before any fixture reset"
actual=$(source_helpers_with "export TMPDIR='$WORK/no-such-dir'")
rc=$?
assert_eq "harness/failed mktemp exits 1" "1" "$rc"
assert_contains "harness/failed mktemp says why" "helpers.sh: mktemp -d failed; stopping the suite" "$actual"
assert_not_contains "harness/failed mktemp runs no rm" "WOULD RUN: rm" "$actual"
assert_not_contains "harness/failed mktemp stops the suite" "SUITE CONTINUED" "$actual"

echo "[harness] mktemp that prints nothing stops the suite too"
actual=$(source_helpers_with "mktemp() { :; }")
rc=$?
assert_eq "harness/empty mktemp exits 1" "1" "$rc"
assert_contains "harness/empty mktemp says why" "helpers.sh: mktemp -d failed; stopping the suite" "$actual"
assert_not_contains "harness/empty mktemp runs no rm" "WOULD RUN: rm" "$actual"
assert_not_contains "harness/empty mktemp stops the suite" "SUITE CONTINUED" "$actual"

echo "[harness] a working mktemp resets the fixtures inside WORK"
actual=$(source_helpers_with ":")
assert_contains "harness/reset runs" "SUITE CONTINUED" "$actual"
assert_match "harness/reset stays in WORK" "^WOULD RUN: rm -rf /.+/\*$" "$(printf '%s\n' "$actual" | grep '^WOULD RUN: rm -rf' | head -n 1)"

# A suite's own reset of WORK carries the same risk as setup_fixtures, so each
# one spells "${WORK:?}": should WORK ever be empty there, it stops instead of
# wiping /.
echo "[harness] every wipe of WORK in the suites stops on an empty WORK"
actual=$(cd "$SCRIPT_DIR" && grep -nE '^[^#]*rm -rf "\$WORK"/\*' -- *.sh)
assert_eq "harness/no unguarded wipe of WORK" "" "$actual"

# The scripts a suite generates from shell/ and then sources live in TESTTMP:
# inside the mktemp directory, where another user cannot put a file first, and
# beside WORK, so a fixture reset does not delete them.
echo "[harness] TESTTMP is private, survives a fixture reset, and goes at exit"
actual=$(TMPDIR="$CHILD_TMP" bash -c '
    source "$1"
    echo "root=$TEST_ROOT"
    echo "mode=$(stat -c %a "$TEST_ROOT")"
    case "$TESTTMP" in "$TEST_ROOT"/*) echo "gen in root" ;; esac
    case "$TESTTMP" in "$WORK"|"$WORK"/*) echo "gen in WORK" ;; esac
    echo generated > "$TESTTMP/gen.sh"
    setup_fixtures
    echo "after reset: $(cat "$TESTTMP/gen.sh" 2>&1)"
' _ "$HARNESS_HELPERS" 2>&1)
child_root=$(printf '%s\n' "$actual" | sed -n 's/^root=//p')
assert_eq "harness/root is a private directory" "mode=700" "$(printf '%s\n' "$actual" | grep '^mode=')"
assert_contains "harness/TESTTMP is in the root" "gen in root" "$actual"
assert_not_contains "harness/TESTTMP is not in WORK" "gen in WORK" "$actual"
assert_contains "harness/TESTTMP survives a fixture reset" "after reset: generated" "$actual"
assert_match "harness/root came from mktemp" "^$CHILD_TMP/tmp\..+" "$child_root"
assert_not_exists "harness/root removed at exit" "${child_root:-$CHILD_TMP/no-root-reported}"

echo "[harness] a generated script that cannot be written stops the suite"
actual=$(TMPDIR="$CHILD_TMP" bash -c '
    source "$1"
    make_noninteractive_source_copy "$1" "$WORK/no-such-dir/copy.sh"
    echo "SUITE CONTINUED"
' _ "$HARNESS_HELPERS" 2>&1)
rc=$?
assert_eq "harness/unwritable copy exits 1" "1" "$rc"
assert_contains "harness/unwritable copy says why" "cannot write" "$actual"
assert_not_contains "harness/unwritable copy stops the suite" "SUITE CONTINUED" "$actual"

# A script a suite generates and keeps for its later tests (a non-interactive
# copy, a combined .ps1, a scan it runs) goes in TESTTMP. In WORK the next
# fixture reset would delete it from under the tests that still use it.
echo "[harness] no suite keeps a generated script in WORK"
actual=$(cd "$SCRIPT_DIR" && grep -nE '^[[:space:]]*[A-Z][A-Z0-9_]*="\$WORK/[^"]*\.(sh|ps1)"' -- test_*.sh)
assert_eq "harness/generated scripts are in TESTTMP" "" "$actual"

echo "[harness] no suite writes a script to a predictable /tmp path"
actual=$(cd "$SCRIPT_DIR" && grep -nE '/tmp/[A-Za-z0-9_.-]*\$\$' -- *.sh)
assert_eq "harness/no /tmp/<name>_\$\$ paths" "" "$actual"

echo "[harness] no suite replaces the EXIT trap that removes the workspace"
actual=$(cd "$SCRIPT_DIR" && grep -nE '^[[:space:]]*trap .*EXIT' -- test_*.sh)
assert_eq "harness/no suite EXIT trap" "" "$actual"

# With the actual piped into grep -q, grep left at the first match and the
# writer died of SIGPIPE once the pipe filled: pipefail made a long actual
# that matches on its first line fail assert_contains and assert_match, and
# pass assert_not_contains. About 1 MB of short lines is far past any pipe
# buffer, and grep needs only the first line to match.
echo "[harness] the assertions see an early match in a long actual"
actual=$(
    PASS=0 FAIL=0
    big="needle
$(yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx | head -n 25000)"
    assert_contains "inner contains" "needle" "$big" >/dev/null
    assert_match "inner match" "^needle" "$big" >/dev/null
    assert_not_contains "inner not_contains" "needle" "$big" >/dev/null
    echo "$PASS passed, $FAIL failed"
)
assert_eq "harness/contains and match pass, not_contains fails" "2 passed, 1 failed" "$actual"

# A real suite, run with a TMPDIR of its own: whatever it made there, and
# whatever its own EXIT trap would have left, shows up as a leftover entry.
echo "[harness] a suite leaves nothing behind in TMPDIR"
LEAK_TMP="$WORK/leak-tmp"
mkdir -p "$LEAK_TMP"
DOTFILES="$DOTFILES" TMPDIR="$LEAK_TMP" bash "$SCRIPT_DIR/test_cheat.sh" >/dev/null 2>&1
assert_success "harness/test_cheat passes" "$?"
assert_eq "harness/test_cheat leaves TMPDIR empty" "" "$(ls -A "$LEAK_TMP")"

# run_pwsh_den loads init.ps1, and its completion.ps1 runs each tool it finds
# on PATH (docker, gh, uv, rustup) to cache its completion. An XDG_STATE_HOME,
# RUSTUP_HOME, CARGO_HOME, GH_CONFIG_DIR or DOCKER_CONFIG that the suite
# inherited (the developer's own) reached those tools, and gh wrote its
# device-id in the developer's XDG_STATE_HOME. A stub gh, first on PATH, writes
# its device-id where gh does.
echo "[harness] run_pwsh_den: den's tools write nothing under an exported XDG_STATE_HOME"
if command -v pwsh >/dev/null 2>&1; then
    INHERITED="$WORK/inherited"
    mkdir -p "$INHERITED/state" "$WORK/stub-gh"
    cat > "$WORK/stub-gh/gh" <<'EOF'
#!/bin/sh
d="${XDG_STATE_HOME:-$HOME/.local/state}/gh"
mkdir -p "$d" && echo stub > "$d/device-id"
EOF
    chmod +x "$WORK/stub-gh/gh"
    actual=$(
        export XDG_STATE_HOME="$INHERITED/state" RUSTUP_HOME="$INHERITED/rustup" CARGO_HOME="$INHERITED/cargo" \
            GH_CONFIG_DIR="$INHERITED/gh" DOCKER_CONFIG="$INHERITED/docker"
        run_pwsh_den "\$env:PATH = '$WORK/stub-gh:/usr/bin:/bin'" "
            foreach (\$n in 'HOME', 'XDG_CONFIG_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME', 'XDG_DATA_HOME',
                    'RUSTUP_HOME', 'CARGO_HOME', 'GH_CONFIG_DIR', 'DOCKER_CONFIG') {
                \$v = [Environment]::GetEnvironmentVariable(\$n)
                if (\$v -and -not (\$v + '/').StartsWith('$TESTTMP/den-home/')) { \"\$n=\$v\" }
            }
        " 2>&1 | tr -d '\r'
    )
    assert_eq "harness/run_pwsh_den: HOME and the tools' directories are in den-home, or unset" "" "$actual"
    assert_eq "harness/run_pwsh_den: the exported XDG_STATE_HOME stays empty" "./state" \
        "$(cd "$INHERITED" && find . -mindepth 1 | sort)"
    assert_exists "harness/run_pwsh_den: gh wrote its device-id in den-home" \
        "$TESTTMP/den-home/.local/state/gh/device-id"
else
    echo "  SKIP: run_pwsh_den: den's tools write nothing under an exported XDG_STATE_HOME (pwsh not found)"
fi

# ===== run.sh =====
# A copy of run.sh runs the test_*.sh beside it: stand-in suites here.
RUNNER_DIR="$WORK/runner dir"
RUNNER_TMP="$WORK/runner tmp"
mkdir -p "$RUNNER_DIR" "$RUNNER_TMP"
cp "$SCRIPT_DIR/run.sh" "$RUNNER_DIR/run.sh"
stand_in_suite() { printf '%s\n' "$2" >"$RUNNER_DIR/test_$1.sh"; }
no_stand_ins() { rm -f "$RUNNER_DIR"/test_*.sh; }
# run_stand_ins <jobs> - sets actual (the output) and rc (the exit code).
run_stand_ins() {
    actual=$(TMPDIR="$RUNNER_TMP" SHELL_TEST_JOBS="$1" bash "$RUNNER_DIR/run.sh" 2>&1)
    rc=$?
}

echo "[harness] run.sh runs suites side by side and reports them in the order of their names"
# Each waits for a file of the other one, so they pass only when both run at once.
stand_in_suite a_first "touch '$WORK/a'; for _ in \$(seq 100); do [ -e '$WORK/b' ] && break; sleep 0.1; done
[ -e '$WORK/b' ] && echo '--- test_a_first: 2 passed, 0 failed ---'"
stand_in_suite b_second "touch '$WORK/b'; for _ in \$(seq 100); do [ -e '$WORK/a' ] && break; sleep 0.1; done
[ -e '$WORK/a' ] && echo '--- test_b_second: 3 passed, 0 failed ---'"
run_stand_ins 2
assert_eq "harness/run.sh succeeds" "0" "$rc"
assert_contains "harness/run.sh adds up the suites" "TOTAL: 5 passed, 0 failed" "$actual"
assert_eq "harness/run.sh keeps the order of the names" "test_a_first test_b_second" \
    "$(sed -n 's/^  Suite: //p' <<<"$actual" | paste -sd ' ')"
assert_eq "harness/run.sh leaves nothing in TMPDIR" "" "$(ls -A "$RUNNER_TMP")"

echo "[harness] run.sh runs no more suites at once than asked"
no_stand_ins
for _s in a b c d e; do
    # Holds a directory while it runs, and writes how many are held.
    stand_in_suite "$_s" "mkdir '$WORK/held.$_s'; sleep 0.3; ls -d '$WORK'/held.* | wc -l >>'$WORK/peak'; sleep 0.3
rmdir '$WORK/held.$_s'; echo '--- test_$_s: 1 passed, 0 failed ---'"
done
for _jobs in 1 2; do
    rm -f "$WORK/peak"
    run_stand_ins "$_jobs"
    assert_contains "harness/run.sh $_jobs at a time: all suites pass" "TOTAL: 5 passed, 0 failed" "$actual"
    assert_eq "harness/run.sh $_jobs at a time: never more, in all five" "5" \
        "$(awk -v max="$_jobs" '$1 >= 1 && $1 <= max' "$WORK/peak" | wc -l | tr -d ' ')"
done

echo "[harness] run.sh fails on every suite that did not end well"
no_stand_ins
stand_in_suite a_fails "echo '--- test_a_fails: 1 passed, 2 failed ---'; exit 1"
stand_in_suite b_crashes "exit 3"
stand_in_suite c_is_killed 'kill -9 "$PPID"; sleep 1'
stand_in_suite d_passes "echo '--- test_d_passes: 08 passed, 0 failed ---'"
stand_in_suite e_says_nothing "exit 0"
stand_in_suite f_fails_and_talks "echo '--- test_x: 7 passed, 0 failed ---'; echo '--- test_f_fails_and_talks: 1 passed, 1 failed ---'
echo '  - said 5 passed, 0 failed'; echo '--- test_x: 7 passed, 0 failed ---'; exit 0"
stand_in_suite g_crashes_late "echo '--- test_g_crashes_late: 1 passed, 0 failed ---'; exit 4"
# The next one empties the file with its exit code, once it is written.
stand_in_suite h_loses_its_code "echo '--- test_h_loses_its_code: 1 passed, 0 failed ---'"
stand_in_suite i_takes_it 'rc="${XDG_CACHE_HOME%/*/*}/test_h_loses_its_code.rc"
for _ in $(seq 200); do [ -s "$rc" ] && break; sleep 0.05; done
: >"$rc"; echo "--- test_i_takes_it: 1 passed, 0 failed ---"'
stand_in_suite j_shows_another "echo '--- test_x: 7 passed, 0 failed ---'; echo '--- test_j_shows_another: part: 7 passed, 0 failed ---'"
stand_in_suite k_sums_up_a_part "echo '--- test_k_sums_up_a_part: 1 passed, 1 failed ---'
echo '--- test_k_sums_up_a_part: part: 7 passed, 0 failed ---'"
stand_in_suite l_sums_up_twice "echo '--- test_l_sums_up_twice: 1 passed, 0 failed ---'
echo '--- test_l_sums_up_twice: 1 passed, 0 failed ---'"
for _jobs in 1 3; do
    run_stand_ins "$_jobs"
    assert_eq "harness/run.sh $_jobs at a time: exits 1" "1" "$rc"
    assert_contains "harness/run.sh $_jobs at a time: failures count" "TOTAL: 16 passed, 11 failed" "$actual"
    assert_eq "harness/run.sh $_jobs at a time: names what crashed" "  test_b_crashes (no summary line, rc=3)
  test_c_is_killed (no summary line, no exit code)
  test_e_says_nothing (no summary line)
  test_g_crashes_late (rc=4)
  test_h_loses_its_code (no exit code)
  test_j_shows_another (no summary line)
  test_l_sums_up_twice (more than one summary line)" "$(sed '1,/^Crashed suites:$/d' <<<"$actual")"
done

echo "[harness] run.sh fails when it finds no suite"
no_stand_ins
run_stand_ins 2
assert_eq "harness/run.sh without a suite exits 1" "1" "$rc"
assert_contains "harness/run.sh without a suite says so" "no test_*.sh in" "$actual"

echo "[harness] run.sh gives each suite XDG directories of its own, and default signals"
for _s in a b; do
    stand_in_suite "$_s" 'for d in "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_CONFIG_HOME"; do [ -d "$d" ] && echo "dir $d"; done
echo "traps [$(trap -p)]"; echo "--- $(basename "$0" .sh): 1 passed, 0 failed ---"'
done
actual=$(trap '' HUP INT QUIT PIPE TERM; TMPDIR="$RUNNER_TMP" SHELL_TEST_JOBS=2 bash "$RUNNER_DIR/run.sh" 2>&1)
assert_contains "harness/run.sh runs both" "TOTAL: 2 passed, 0 failed" "$actual"
assert_eq "harness/run.sh shares no XDG directory" "6" "$(grep '^dir ' <<<"$actual" | sort -u | wc -l | tr -d ' ')"
assert_eq "harness/run.sh starts a suite with no signal ignored" "traps []" "$(grep '^traps ' <<<"$actual" | sort -u)"

echo "[harness] run.sh ends its suites when it is stopped"
no_stand_ins
# timeout puts its command into a process group of its own. The second suite
# ignores SIGTERM and starts one child after the other. All of them hold the
# lock of a file that this suite asks for at the end.
stand_in_suite a_long "exec 9<'$WORK/lock'; flock -s 9; timeout 60 sleep 60 & touch '$WORK/a-started'; wait"
stand_in_suite b_stubborn "exec 9<'$WORK/lock'; flock -s 9; trap '' TERM; touch '$WORK/b-started'; for _ in \$(seq 1000); do sleep 0.05; done; touch '$WORK/b-ran-out'"
stand_in_suite c_waits "touch '$WORK/c-started'"
for _sig in HUP INT TERM; do
    rm -f "$WORK"/[abc]-started "$WORK/b-ran-out"
    : >"$WORK/lock"
    # env: this suite may itself run where these signals are ignored.
    env --default-signal=HUP,INT,TERM TMPDIR="$RUNNER_TMP" SHELL_TEST_JOBS=2 \
        bash "$RUNNER_DIR/run.sh" >/dev/null 2>&1 &
    _runner=$!
    for _ in $(seq 100); do [ -e "$WORK/a-started" ] && [ -e "$WORK/b-started" ] && break; sleep 0.1; done
    assert_exists "harness/run.sh to be stopped by $_sig: the first suite runs" "$WORK/a-started"
    assert_exists "harness/run.sh to be stopped by $_sig: the second suite runs" "$WORK/b-started"
    kill -"$_sig" "$_runner"
    wait "$_runner"
    rc=$?
    case $_sig in HUP) _want=129 ;; INT) _want=130 ;; *) _want=143 ;; esac
    assert_eq "harness/run.sh stopped by $_sig: exit code" "$_want" "$rc"
    assert_not_exists "harness/run.sh stopped by $_sig: did not wait for the end of a suite" "$WORK/b-ran-out"
    flock -n "$WORK/lock" true
    assert_eq "harness/run.sh stopped by $_sig: the suites and all they started ended" "0" "$?"
    assert_not_exists "harness/run.sh stopped by $_sig: starts no further suite" "$WORK/c-started"
    assert_eq "harness/run.sh stopped by $_sig: leaves nothing in TMPDIR" "" "$(ls -A "$RUNNER_TMP")"
done

echo "[harness] run.sh starts no suite that was on its way when it was stopped"
# A setsid that waits until the stop began: run.sh hands on the name of the
# file that says so.
no_stand_ins
stand_in_suite a_late "touch '$WORK/a-started'"
mkdir -p "$WORK/slowbin"
cat >"$WORK/slowbin/setsid" <<EOF
#!/bin/bash
touch '$WORK/on-its-way'
for arg; do
    case "\$arg" in */stopping) for _ in \$(seq 200); do [ -e "\$arg" ] && break; sleep 0.05; done ;; esac
done
exec $(command -v setsid) "\$@"
EOF
chmod +x "$WORK/slowbin/setsid"
rm -f "$WORK/a-started"
PATH="$WORK/slowbin:$PATH" TMPDIR="$RUNNER_TMP" SHELL_TEST_JOBS=1 bash "$RUNNER_DIR/run.sh" >/dev/null 2>&1 &
_runner=$!
for _ in $(seq 100); do [ -e "$WORK/on-its-way" ] && break; sleep 0.1; done
assert_exists "harness/run.sh stopped early: a suite was on its way" "$WORK/on-its-way"
kill -TERM "$_runner"
wait "$_runner"
assert_eq "harness/run.sh stopped early: exit code" "143" "$?"
assert_not_exists "harness/run.sh stopped early: the suite did not start" "$WORK/a-started"

echo "[harness] run.sh ends a suite whose run_suite was killed before it cleans up"
no_stand_ins
stand_in_suite a_orphan "exec 9<'$WORK/lock'; flock -s 9; touch '$WORK/a-started'; kill -9 \"\$PPID\"; sleep 60"
rm -f "$WORK/a-started"
run_stand_ins 1
assert_exists "harness/run.sh with an orphan: it had started" "$WORK/a-started"
flock -n "$WORK/lock" true
assert_eq "harness/run.sh with an orphan: it ended" "0" "$?"
assert_eq "harness/run.sh with an orphan: exits 1" "1" "$rc"
assert_eq "harness/run.sh with an orphan: leaves nothing in TMPDIR" "" "$(ls -A "$RUNNER_TMP")"

echo "[harness] run.sh refuses a SHELL_TEST_JOBS that is no positive number"
for _jobs in 0 two -1; do
    run_stand_ins "$_jobs"
    assert_eq "harness/run.sh refuses $_jobs" "2" "$rc"
done

print_summary "test_harness"
[ "$FAIL" -eq 0 ]
