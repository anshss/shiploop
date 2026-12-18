#!/usr/bin/env bash
# The suite runner (tools/run-suite.sh) must reproduce the shard job's semantics
# with ONE definition of the run order, and its guards must actually fire:
#   1. order = the hint's live entries (slowest first, stale skipped) + every
#      remaining test file alphabetically in the tail;
#   2. the coverage assertion FAILS if the built order ever drops or duplicates
#      a test file (a shard split would silently lose coverage while CI stayed
#      green): negative controls are a dropped line and a duplicated line;
#   3. --shard round-robin partitions union to the full order, each file exactly
#      once;
#   4. --jobs N reports the SAME pass/fail/skip set as the sequential run on a
#      fixture suite with a deliberately broken test, and exits nonzero naming
#      the failure;
#   5. with --hub-context given, a skip NOT covered by the list is a hard
#      failure (a skip that runs in no job is silently dead coverage);
#   6. the order check runs the selection REVERSED and fails naming any test
#      whose verdict differs between the two passes; default ON for a full run,
#      OFF for a shard run, an explicit --order-check 0|1 always wins.
#
# Runs with -e OFF throughout (the runner's failure paths are exercised as
# return codes, and assert.sh records failures without aborting).
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
set +e
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
RUNNER="$HUB/tools/run-suite.sh"
if [ ! -f "$RUNNER" ]; then
  echo "SKIP: hub runner not found at $RUNNER"
  exit 77
fi
bash -n "$RUNNER" || { echo "FAIL: run-suite.sh does not parse"; exit 1; }

# Load the runner's functions WITHOUT executing it (its main entry only fires
# when the file is run directly).
# shellcheck disable=SC1090
source "$RUNNER"

T="$(mktemp -d)"
# Reap a detached sleeper a fixture case left orphaned in its own process group:
# the guard must not count it, so no sweep kills it on our behalf.
trap 'if [ -f "$T/detach.pid" ]; then kill "$(cat "$T/detach.pid")" 2>/dev/null || true; fi; rm -rf "$T"' EXIT
FX="$T/suite"
LOGS="$T/logs"
mkdir -p "$FX"

printf '#!/usr/bin/env bash\nexit 0\n'                         > "$FX/test-aa-pass.sh"
printf '#!/usr/bin/env bash\necho broken on purpose\nexit 3\n' > "$FX/test-bb-broken.sh"
printf '#!/usr/bin/env bash\nexit 77\n'                        > "$FX/test-cc-skips.sh"
printf '#!/usr/bin/env bash\nsleep 0.3\nexit 0\n'              > "$FX/test-dd-slow-pass.sh"

printf '%s\n' \
  '# comment line' \
  'test-bb-broken' \
  'test-zz-gone' \
  > "$T/hint.txt"

# ── 1. order: live hint entries first, stale skipped, tail alphabetically ────
build_order "$FX" "$T/hint.txt" "$T/order.txt"
assert_eq "$(cat "$T/order.txt")" \
          "$(printf 'test-bb-broken\ntest-aa-pass\ntest-cc-skips\ntest-dd-slow-pass')" \
          "order = hint entries then alphabetical tail"
if grep -q 'test-zz-gone' "$T/order.txt"; then
  echo "FAIL: stale hint entry leaked into order"
  exit 1
fi
echo "ok - stale hint entry skipped"

# ── 2. coverage assertion: fires on a dropped file, and on a duplicate ──────
assert_coverage "$FX" "$T/order.txt" >/dev/null 2>&1
if [ $? -ne 0 ]; then
  echo "FAIL: coverage assertion rejected the correct order"
  exit 1
fi
echo "ok - coverage assertion accepts the built order"

head -3 "$T/order.txt" > "$T/order-dropped.txt"   # test-dd-slow-pass removed
assert_coverage "$FX" "$T/order-dropped.txt" >/dev/null 2>&1
if [ $? -eq 0 ]; then
  echo "FAIL: coverage assertion did NOT fire on a dropped test file"
  exit 1
fi
echo "ok - coverage assertion fires on a dropped test file (negative control)"

{ cat "$T/order.txt"; echo 'test-aa-pass'; } > "$T/order-dup.txt"
assert_coverage "$FX" "$T/order-dup.txt" >/dev/null 2>&1
if [ $? -eq 0 ]; then
  echo "FAIL: coverage assertion did NOT fire on a duplicated test file"
  exit 1
fi
echo "ok - coverage assertion fires on a duplicated test file (negative control)"

# ── 3. shard partitions: union = full order, each exactly once ───────────────
: > "$T/union.txt"
for i in 1 2 3; do
  select_shard "$T/order.txt" "$i" 3 "$T/shard-$i.txt"
  cat "$T/shard-$i.txt" >> "$T/union.txt"
done
assert_eq "$(sort "$T/union.txt")" "$(sort "$T/order.txt")" "shard 1..3 of 3 union == order"
if [ "$(sort -u "$T/union.txt" | wc -l | tr -d ' ')" != "4" ]; then
  echo "FAIL: shard partitions overlap or drop coverage"
  exit 1
fi
echo "ok - 3 shard partitions cover all files exactly once"

# ── 4. sequential vs --jobs: same pass/fail set, nonzero exit naming the fail ─
run_suite_case() { # <extra flags...> <out_file>; returns the runner's exit code
  local rc=0 extra_out="$1"
  shift
  main --suite-dir "$FX" --hint "$T/hint.txt" --log-dir "$LOGS" "$@" > "$extra_out" 2>&1 || rc=$?
  return "$rc"
}

set +e
run_suite_case "$T/seq.out" --jobs 1
rc_seq=$?
set -e
set +e
if [ "$rc_seq" -ne 1 ]; then
  echo "FAIL: sequential run exit=$rc_seq, want 1"
  exit 1
fi
grep -q '^FAIL - test-bb-broken$' "$T/seq.out" \
  || { echo "FAIL: sequential output does not name the broken test"; cat "$T/seq.out"; exit 1; }
grep -q '^ok   - test-aa-pass$' "$T/seq.out" \
  || { echo "FAIL: sequential output missing pass line"; exit 1; }
grep -q '^skip - test-cc-skips' "$T/seq.out" \
  || { echo "FAIL: sequential output missing skip line"; exit 1; }
grep -q -- '^--- test-bb-broken log (last 40 lines) ---$' "$T/seq.out" \
  || { echo "FAIL: sequential output carries no log tail header for the broken test"; cat "$T/seq.out"; exit 1; }
grep -q 'broken on purpose' "$T/seq.out" \
  || { echo "FAIL: failing test's assertion line is not in the runner's stdout"; cat "$T/seq.out"; exit 1; }
if grep -q -- '^--- test-aa-pass log' "$T/seq.out"; then
  echo "FAIL: a passing test got a log tail"; exit 1
fi
echo "ok - failing test's log tail is printed, passing test stays silent"
echo "ok - sequential run: exit 1, names the broken test, pass+skip lines present"

run_suite_case "$T/par.out" --jobs 2
rc_par=$?
if [ "$rc_par" -ne "$rc_seq" ]; then
  echo "FAIL: --jobs 2 exit=$rc_par, sequential was $rc_seq"
  exit 1
fi
set -e
set +e
# Same pass/fail/skip SET as sequential, independent of line order.
assert_eq "$(grep -E '^(ok|FAIL|skip) - ' "$T/par.out" | sort)" \
          "$(grep -E '^(ok|FAIL|skip) - ' "$T/seq.out" | sort)" \
          "--jobs 2 reports the same pass/fail/skip set as sequential"
if [ "$(cat "$LOGS/test-bb-broken.rc")" != "3" ]; then
  echo "FAIL: --jobs mode lost the broken test's exit code"
  exit 1
fi
if ! grep -q 'broken on purpose' "$LOGS/test-bb-broken.log"; then
  echo "FAIL: per-test log not captured in --jobs mode"
  exit 1
fi
echo "ok - --jobs 2: same pass/fail set as sequential, per-test logs and exit codes captured"

# ── 5. skip accounting: an uncovered skip is a hard failure only when asked ──
printf 'test-cc-skips\n' > "$T/ctx-listed.txt"
printf 'nothing-here\n'  > "$T/ctx-empty.txt"
run_suite_case "$T/ctx-listed.out" --hub-context "$T/ctx-listed.txt"
grep -q 'covered by the hub-context list' "$T/ctx-listed.out" \
  || { echo "FAIL: listed skip not recognized as covered"; exit 1; }
run_suite_case "$T/ctx-empty.out" --hub-context "$T/ctx-empty.txt"
rc_uncovered=$?
set -e
set +e
if [ "$rc_uncovered" -eq 0 ]; then
  echo "FAIL: uncovered skip did not fail the run"
  exit 1
fi
grep -q 'runs in NO job' "$T/ctx-empty.out" \
  || { echo "FAIL: uncovered skip not reported"; exit 1; }
echo "ok - --hub-context: uncovered skip fails the run, listed skip passes"

# ── 6. order check: a verdict that flips with run order is named and fails ───
# Fixture pair that is order-dependent BY CONSTRUCTION: the planter writes a
# marker file at a fixed path, the detector consumes it and fails when it is
# present. Canonical order (planter, detector): detector fails. Reversed:
# detector passes. The verdicts differ, so the order check must fail the run
# naming the detector.
FXO="$T/suite-order"
mkdir -p "$FXO"
printf '#!/usr/bin/env bash\nprintf x > "$ORDERCHECK_MARKER_DIR/marker"\necho planted\nexit 0\n' > "$FXO/test-ka-planter.sh"
cat > "$FXO/test-kz-detect.sh" <<'EOF'
#!/usr/bin/env bash
if [ -f "$ORDERCHECK_MARKER_DIR/marker" ]; then
  rm -f "$ORDERCHECK_MARKER_DIR/marker"
  echo "marker present"
  exit 1
fi
echo "clean"
exit 0
EOF
chmod +x "$FXO"/test-*.sh
ORDERCHECK_MARKER_DIR="$T/marker-dir"
mkdir -p "$ORDERCHECK_MARKER_DIR"
export ORDERCHECK_MARKER_DIR

rm -f "$ORDERCHECK_MARKER_DIR/marker"
rc_ord=0
main --suite-dir "$FXO" --order-check 1 --log-dir "$T/logs-ord" > "$T/order.out" 2>&1 || rc_ord=$?
if [ "$rc_ord" -eq 0 ]; then
  echo "FAIL: order check passed a suite whose verdict flips with order"; cat "$T/order.out"; exit 1
fi
grep -q '^::error::order-dependent test: test-kz-detect' "$T/order.out" \
  || { echo "FAIL: order check did not name the order-dependent test"; cat "$T/order.out"; exit 1; }
grep -q '^order-check reversed pass:' "$T/order.out" \
  || { echo "FAIL: order check did not report the reversed pass"; cat "$T/order.out"; exit 1; }
echo "ok - order check fails the run naming the order-dependent test"

rm -f "$ORDERCHECK_MARKER_DIR/marker"
rc_noord=0
main --suite-dir "$FXO" --order-check 0 --log-dir "$T/logs-noord" > "$T/order-off.out" 2>&1 || rc_noord=$?
if grep -q '^order-check reversed pass:' "$T/order-off.out"; then
  echo "FAIL: --order-check 0 still ran the reversed pass"; exit 1
fi
if [ "$rc_noord" -ne 1 ]; then
  echo "FAIL: --order-check 0 lost the canonical failure (exit=$rc_noord)"; exit 1
fi
echo "ok - --order-check 0 runs the canonical pass only"

rm -f "$ORDERCHECK_MARKER_DIR/marker"
rc_shard=0
main --suite-dir "$FXO" --shard 1/1 --log-dir "$T/logs-shard" > "$T/order-shard.out" 2>&1 || rc_shard=$?
if grep -q '^order-check reversed pass:' "$T/order-shard.out"; then
  echo "FAIL: a shard run defaulted the order check ON"; exit 1
fi
echo "ok - shard runs default the order check OFF"

# Green control: verdicts identical in both orders pass the check and the run.
FXG="$T/suite-order-green"
mkdir -p "$FXG"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FXG/test-ka-ok.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FXG/test-kz-ok.sh"
rc_green=0
main --suite-dir "$FXG" --order-check 1 --log-dir "$T/logs-green" > "$T/order-green.out" 2>&1 || rc_green=$?
if [ "$rc_green" -ne 0 ]; then
  echo "FAIL: order check reddened an order-independent suite (exit=$rc_green)"; cat "$T/order-green.out"; exit 1
fi
grep -q '^ok - order check: every verdict identical in both orders$' "$T/order-green.out" \
  || { echo "FAIL: green order check did not report the invariant"; cat "$T/order-green.out"; exit 1; }
echo "ok - order check passes an order-independent suite"

unset ORDERCHECK_MARKER_DIR

# ── 7. GOVERN_LABS_FILE subset mode ──────────────────────────────────────────
# post-merge-check.sh hands its CMD a labs file: the run covers ONLY the listed
# test files (over-selection is the caller's contract), a literal FULL line
# forces the whole set, and an empty or all-unknown list falls back to the full
# suite (failing toward MORE validation). Unset behaves as before.
printf 'test-aa-pass\ntest-dd-slow-pass\n' > "$T/labs-two.txt"
printf 'FULL\n'                             > "$T/labs-full.txt"
printf ''                                   > "$T/labs-empty.txt"
printf 'test-zz-gone\ntest-yy-also-gone\n'  > "$T/labs-unknown.txt"

run_labs_case() { # <labs_file> <log_dir> <out_file> <extra flags...>; -> runner exit code
  local lf="$1" ld="$2" out="$3" rc=0
  shift 3
  GOVERN_LABS_FILE="$lf" main --suite-dir "$FX" --hint "$T/hint.txt" --log-dir "$ld" \
    "$@" > "$out" 2>&1 || rc=$?
  return "$rc"
}

set +e
run_labs_case "$T/labs-two.txt" "$LOGS-labs-two" "$T/labs-two.out" --order-check 0; rc_labs=$?
set -e
if [ "$rc_labs" -ne 0 ]; then
  echo "FAIL: two-test labs subset exit=$rc_labs, want 0"; cat "$T/labs-two.out"; exit 1
fi
assert_eq "$(grep -cE '^(ok   - |FAIL - |skip - )' "$T/labs-two.out")" "2" "labs subset runs ONLY the listed files (count)"
grep -q '^ok   - test-aa-pass$' "$T/labs-two.out" \
  || { echo "FAIL: labs subset lost the listed passing test"; cat "$T/labs-two.out"; exit 1; }
[ -f "$LOGS-labs-two/test-dd-slow-pass.rc" ] || { echo "FAIL: labs subset did not run the second listed test"; exit 1; }
[ -f "$LOGS-labs-two/test-bb-broken.rc" ] \
  && { echo "FAIL: labs subset ran an UNLISTED test (test-bb-broken)"; exit 1; }
[ -f "$LOGS-labs-two/test-cc-skips.rc" ] \
  && { echo "FAIL: labs subset ran an UNLISTED test (test-cc-skips)"; exit 1; }
grep -q '^labs subset: 2 test(s)' "$T/labs-two.out" \
  || { echo "FAIL: labs subset did not report its size"; cat "$T/labs-two.out"; exit 1; }
grep -q 'order covers all' "$T/labs-two.out" \
  && { echo "FAIL: labs subset ran the full-run coverage assertion"; exit 1; }
echo "ok - labs subset: exactly the listed files, subset-sized report, no full-coverage assertion"

set +e
run_labs_case "$T/labs-full.txt" "$LOGS-labs-full" "$T/labs-full.out" --order-check 0; rc_full=$?
run_labs_case "$T/labs-empty.txt" "$LOGS-labs-empty" "$T/labs-empty.out" --order-check 0; rc_empty=$?
run_labs_case "$T/labs-unknown.txt" "$LOGS-labs-unknown" "$T/labs-unknown.out" --order-check 0; rc_unknown=$?
set -e
if [ "$rc_full" -ne 1 ] || [ "$rc_empty" -ne 1 ] || [ "$rc_unknown" -ne 1 ]; then
  echo "FAIL: FULL/empty/unknown labs runs exit=$rc_full/$rc_empty/$rc_unknown, want 1/1/1 (bb is broken)"
  exit 1
fi
grep -q '^labs file: FULL line, running the whole suite' "$T/labs-full.out" \
  || { echo "FAIL: FULL line not reported"; cat "$T/labs-full.out"; exit 1; }
assert_eq "$(grep -cE '^(ok   - |FAIL - |skip - )' "$T/labs-empty.out")" "4" "an EMPTY labs file falls back to the full suite"
grep -q '^labs file: no test named test-zz-gone' "$T/labs-unknown.out" \
  || { echo "FAIL: unknown labs names not skipped with a note"; cat "$T/labs-unknown.out"; exit 1; }
assert_eq "$(grep -cE '^(ok   - |FAIL - |skip - )' "$T/labs-unknown.out")" "4" "an all-unknown labs file falls back to the full suite"
echo "ok - labs file FULL/empty/unknown all select the whole suite"

# Shard semantics survive a subset: the split applies to the listed names, in
# the listed order, with the order check defaulted OFF like any shard run.
printf 'test-aa-pass\ntest-bb-broken\ntest-dd-slow-pass\n' > "$T/labs-three.txt"
set +e
run_labs_case "$T/labs-three.txt" "$LOGS-labs-shard" "$T/labs-shard.out" --shard 2/2; rc_shard=$?
set -e
if [ "$rc_shard" -ne 1 ]; then
  echo "FAIL: labs+shard run exit=$rc_shard, want 1"; cat "$T/labs-shard.out"; exit 1
fi
grep -q '^shard 2/2: 1 test(s)' "$T/labs-shard.out" \
  || { echo "FAIL: shard split of a labs subset reported the wrong size"; cat "$T/labs-shard.out"; exit 1; }
grep -q '^ok   - test-bb-broken$' "$T/labs-shard.out" \
  && { echo "FAIL: broken test unexpectedly passed in labs+shard run"; exit 1; }
grep -q '^order-check reversed pass:' "$T/labs-shard.out" \
  && { echo "FAIL: labs shard run defaulted the order check ON"; exit 1; }
echo "ok - labs subset + --shard: partition of the listed names, order check defaulted OFF"

# The no-orphans guard still fires on a subset: a listed test that leaks a
# background fixture fails the SUBSET run, named.
FXL="$T/suite-leak"
mkdir -p "$FXL"
printf '#!/usr/bin/env bash\nsleep 300 &\necho leaked\nexit 0\n' > "$FXL/test-la-leak.sh"
printf 'test-la-leak\n' > "$T/labs-leak.txt"
set +e
GOVERN_LABS_FILE="$T/labs-leak.txt" main --suite-dir "$FXL" --log-dir "$T/logs-leak" \
  > "$T/labs-leak.out" 2>&1 || rc_leak=$?
set -e
if [ "$rc_leak" -eq 0 ]; then
  echo "FAIL: no-orphans guard did not fail a labs subset with a leaked fixture"; cat "$T/labs-leak.out"; exit 1
fi
grep -q '^::error::test-la-leak leaked background fixture' "$T/labs-leak.out" \
  || { echo "FAIL: orphan leak not named in the labs subset summary"; cat "$T/labs-leak.out"; exit 1; }
[ -f "$T/logs-leak/test-la-leak.orphans" ] \
  || { echo "FAIL: no .orphans record beside the rc file"; exit 1; }
grep -q '^::error::test-la-leak leaked .*sleep 300' "$T/labs-leak.out" \
  || { echo "FAIL: orphan error line does not carry the leaked command line"; cat "$T/labs-leak.out"; exit 1; }
grep -Eq '[0-9]+ +1 +sleep 300' "$T/logs-leak/test-la-leak.orphans" \
  || { echo "FAIL: .orphans record lacks pid, ppid and command"; cat "$T/logs-leak/test-la-leak.orphans"; exit 1; }
echo "ok - no-orphans guard fires on a labs subset, named and recorded"

# A transient orphan someone else reaps inside the sweep's settle window is
# never recorded. The fixture below orphans its sleeper at birth (its parent
# exits right after the spawn, so the sleeper is parented to init from the
# start) and a concurrent reaper kills it within the guard's settle re-check:
# the shape of a nested suite's own leak fixture, which shares this runner's
# process group and is reaped by the nested guard a moment after orphaning.
# Recording without the settle would name a bystander test for a process that
# never leaks at rest. The run must pass with no .orphans record.
FXR="$T/suite-transient"
mkdir -p "$FXR"
TSPID="$T/transient.pid"
export TSPID
cat > "$FXR/test-lt-transient.sh" <<EOF
#!/usr/bin/env bash
sleep 300 &
printf '%s\n' \$! > "$TSPID"
exit 0
EOF
# The reaper polls for the recorded pid and kills it within a few milliseconds,
# well inside the guard's settle delay; bounded so it cannot outlive this test.
(
  i=0
  while [ ! -s "$TSPID" ] && [ "$i" -lt 500 ]; do sleep 0.01; i=$((i+1)); done
  kill "$(cat "$TSPID" 2>/dev/null)" 2>/dev/null || true
) &
KILLER=$!
printf 'test-lt-transient\n' > "$T/labs-transient.txt"
set +e
# One pass (--order-check 0): the reaper reaps the single fixture sleeper, and
# a second pass would spawn another one after the reaper has exited.
GOVERN_LABS_FILE="$T/labs-transient.txt" main --suite-dir "$FXR" --log-dir "$T/logs-transient" --order-check 0 > "$T/labs-transient.out" 2>&1
rc_trans=$?
set -e
kill "$KILLER" 2>/dev/null || true
wait "$KILLER" 2>/dev/null || true
if [ "$rc_trans" -ne 0 ]; then
  echo "FAIL: guard failed a run whose only orphan is reaped inside the settle window"
  cat "$T/labs-transient.out"
  exit 1
fi
[ -z "$(command grep -l . "$T/logs-transient"/*.orphans 2>/dev/null)" ] \
  || { echo "FAIL: .orphans record written for a transient self-reaped orphan"; cat "$T/logs-transient"/*.orphans; exit 1; }
trans_sp="$(cat "$TSPID" 2>/dev/null || true)"
dead=no
i=0
while [ "$i" -lt 50 ]; do
  kill -0 "$trans_sp" 2>/dev/null || { dead=yes; break; }
  sleep 0.1; i=$((i+1))
done
kill "$trans_sp" 2>/dev/null || true
if [ "$dead" != "yes" ]; then
  echo "FAIL: transient sleeper survived its reaper"
  exit 1
fi
unset TSPID
echo "ok - guard does not record a transient orphan reaped inside the settle window"

# A NESTED run's leak fixture belongs to the nested guard, not this sweep. A
# fixture suite exercising the runner calls main from inside one of this run's
# tests, sharing this runner's process group, so the nested suite's leak
# fixture orphans into THIS runner's group for the moment before the nested
# guard reaps it. The nested main registers its pid in the stamp dir and a
# sweep with a foreign live stamp counts and kills nothing. Fixture below: a
# test that registers an alive pid (the sleeper itself) and orphans the
# sleeper; the run must pass with no .orphans record and the sleeper untouched.
# The control run with no foreign stamp must still record and fail.
FXS="$T/suite-stamped"
STAMPS="$T/run-stamps"
SPID="$T/stamped.pid"
mkdir -p "$FXS" "$STAMPS"
cat > "$FXS/test-lu-stamped.sh" <<EOF
#!/usr/bin/env bash
sleep 300 &
sp=\$!
printf '%s\n' "\$sp" > "$SPID"
if [ -n "\${GOVERN_SUITE_RUN_STAMPS:-}" ]; then
  printf '%s\n' "\$sp" > "\$GOVERN_SUITE_RUN_STAMPS/nested.\$sp" 2>/dev/null || true
fi
exit 0
EOF
printf 'test-lu-stamped\n' > "$T/labs-stamped.txt"
set +e
GOVERN_SUITE_RUN_STAMPS="$STAMPS" GOVERN_LABS_FILE="$T/labs-stamped.txt" \
  main --suite-dir "$FXS" --log-dir "$T/logs-stamped" --order-check 0 > "$T/labs-stamped.out" 2>&1
rc_stamped=$?
set -e
if [ "$rc_stamped" -ne 0 ]; then
  echo "FAIL: guard did not defer to a registered nested run"
  cat "$T/labs-stamped.out"
  exit 1
fi
[ -z "$(command grep -l . "$T/logs-stamped"/*.orphans 2>/dev/null)" ] \
  || { echo "FAIL: .orphans record written despite a foreign live stamp"; cat "$T/logs-stamped"/*.orphans; exit 1; }
stamped_sp="$(cat "$SPID" 2>/dev/null || true)"
kill -0 "$stamped_sp" 2>/dev/null \
  || { echo "FAIL: guard killed a nested run's fixture despite the stamp"; exit 1; }
# Control: same orphan shape, a fixture that registers nothing — the guard
# must still catch and name the leak.
cat > "$FXS/test-lu-stamped.sh" <<EOF
#!/usr/bin/env bash
sleep 300 &
printf '%s\n' \$! > "$SPID"
exit 0
EOF
rm -f "$SPID"
set +e
GOVERN_LABS_FILE="$T/labs-stamped.txt" \
  main --suite-dir "$FXS" --log-dir "$T/logs-stamped-ctl" --order-check 0 > "$T/labs-stamped-ctl.out" 2>&1
rc_stamped_ctl=$?
set -e
if [ "$rc_stamped_ctl" -eq 0 ]; then
  echo "FAIL: guard missed an orphaned fixture when no foreign stamp exists"
  cat "$T/labs-stamped-ctl.out"
  exit 1
fi
grep -q '^::error::test-lu-stamped leaked background fixture' "$T/labs-stamped-ctl.out" \
  || { echo "FAIL: stamped-fixture control run produced no leak record"; cat "$T/labs-stamped-ctl.out"; exit 1; }
# Cleanup: the deferring run left its sleeper alive on purpose.
kill "$stamped_sp" 2>/dev/null || true
rm -rf "$STAMPS"
echo "ok - guard defers to a nested run's stamp and still catches the unstamped leak"

# Negative: an ORPHANED long sleep in a DIFFERENT process group (the shape of a
# sibling suite session's transient fixture) is never counted or killed by this
# run's guard. The pgid scope is what keeps a concurrent second suite from being
# blamed on whoever finishes last: job control gives the sleeper its own group,
# the fixture orphan leaves it parented to init, and a following clean test's
# sweep is where an unscoped guard would misattribute it. The outer trap reaps
# the sleeper.
FXD="$T/suite-detach"
mkdir -p "$FXD"
cat > "$FXD/test-lz-detach.sh" <<'EOF'
#!/usr/bin/env bash
set -m
sleep 300 &
sp=$!
printf '%s\n' "$sp" > "$DETPID"
exit 0
EOF
printf '#!/usr/bin/env bash\necho clean\nexit 0\n' > "$FXD/test-lzz-clean.sh"
printf 'test-lz-detach\ntest-lzz-clean\n' > "$T/labs-detach.txt"
set +e
DETPID="$T/detach.pid" GOVERN_LABS_FILE="$T/labs-detach.txt" \
  main --suite-dir "$FXD" --log-dir "$T/logs-detach" > "$T/labs-detach.out" 2>&1 || rc_det=$?
set -e
if [ "${rc_det:-0}" -ne 0 ]; then
  echo "FAIL: guard blamed a detached different-pgid orphan on this run"; cat "$T/labs-detach.out"; exit 1
fi
[ -z "$(command grep -l . "$T/logs-detach"/*.orphans 2>/dev/null)" ] \
  || { echo "FAIL: .orphans record written for a different-pgid orphan"; cat "$T/logs-detach"/*.orphans; exit 1; }
DET_SP="$(cat "$T/detach.pid")"
kill -0 "$DET_SP" 2>/dev/null \
  || { echo "FAIL: guard killed a detached different-pgid orphan"; exit 1; }
kill "$DET_SP" 2>/dev/null
echo "ok - guard ignores an orphaned sleeper in another process group"

unset GOVERN_LABS_FILE

# ── 8. CI workflow wiring (inspected, not run) ───────────────────────────────
CI_YML="$HUB/.github/workflows/ci.yml"
if [ -f "$CI_YML" ]; then
  assert_contains "$(cat "$CI_YML")" 'cancel-in-progress: true' \
    "ci.yml cancels superseded runs in a group"
  assert_contains "$(cat "$CI_YML")" 'group: ci-${{ github.event.pull_request.number || github.run_id }}' \
    "ci.yml groups a PR by number and gives every other run its own group"
  assert_contains "$(cat "$CI_YML")" 'name: suite-logs-shard-${{ matrix.shard }}' \
    "ci.yml uploads suite logs per shard"
  assert_contains "$(cat "$CI_YML")" '--log-dir "$RUNNER_TEMP/suite-logs"' \
    "ci.yml points the runner at the uploaded logs dir"
fi

assert_done
