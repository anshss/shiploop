#!/usr/bin/env bash
# verify-filter.sh: a PASSING command collapses to one line, a FAILING one keeps its output, and the
# wrapped exit code survives verbatim (callers branch on it — this is the load-bearing property).
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
VF="$DIR/../verify-filter.sh"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mk_ws_stub "$TMP"

# ── passing command: exactly one summary line, none of the command's own output ──────────────────
out="$("$VF" -- bash -c 'for i in 1 2 3 4 5; do echo "noisy pass line $i"; done' 2>&1)"; rc=$?
assert_eq "$rc" "0" "passing command exits 0"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1" "passing command collapses to exactly ONE line"
assert_contains "$out" "PASS:" "summary line is marked PASS"
assert_contains "$out" "5 lines suppressed" "summary reports the suppressed line count"
assert_not_contains "$out" "noisy pass line 3" "no passing output leaks into context"

# `--` is optional.
# The echoed token must NOT appear in the argv, or the summary's own command label would match it.
out_nodash="$("$VF" bash -c 'printf "%s\n" "$(echo ZAP)-OUTPUT"' 2>&1)"
assert_contains "$out_nodash" "PASS:" "works without the -- separator"
assert_not_contains "$out_nodash" "ZAP-OUTPUT" "no passing output leaks without --"

# ── failing command: output preserved, exit code preserved EXACTLY ───────────────────────────────
set +e
out2="$("$VF" -- bash -c 'echo "the actual error"; echo "second detail line"; exit 3' 2>&1)"; rc2=$?
set -e
assert_eq "$rc2" "3" "failing command's exit code is reproduced exactly (3, not 1)"
assert_contains "$out2" "the actual error" "failing output is preserved"
assert_contains "$out2" "second detail line" "all failing output is preserved when under the cap"
assert_contains "$out2" "FAIL(3):" "summary line reports the real exit code"
assert_not_contains "$out2" "output truncated" "no truncation marker when under the cap"

# stderr is captured too — a test runner that writes diagnostics to fd 2 must not lose them.
set +e
out3="$("$VF" -- bash -c 'echo "stderr detail" >&2; exit 1' 2>&1)"; rc3=$?
set -e
assert_eq "$rc3" "1" "exit 1 preserved"
assert_contains "$out3" "stderr detail" "stderr of a failing command is preserved"

# ── tail bound on failing output ────────────────────────────────────────────────────────────────
set +e
out4="$(GOVERN_VERIFY_FILTER_MAX_LINES=5 "$VF" -- bash -c \
  'for i in $(seq 1 40); do echo "line $i"; done; exit 2' 2>&1)"; rc4=$?
set -e
assert_eq "$rc4" "2" "exit 2 preserved under truncation"
assert_contains "$out4" "output truncated: showing the LAST 5 of 40 lines" "truncation is clearly marked"
assert_contains "$out4" "line 40" "the TAIL is kept (where the failure actually is)"
assert_not_contains "$out4" "line 20" "the head is dropped"

# ── kill switch: transparent pass-through ───────────────────────────────────────────────────────
out5="$(GOVERN_VERIFY_FILTER=0 "$VF" -- bash -c 'echo verbatim-output' 2>&1)"; rc5=$?
assert_eq "$rc5" "0" "kill switch preserves a passing exit code"
assert_eq "$out5" "verbatim-output" "GOVERN_VERIFY_FILTER=0 is a fully transparent wrapper"

set +e
GOVERN_VERIFY_FILTER=0 "$VF" -- bash -c 'exit 7' >/dev/null 2>&1; rc6=$?
set -e
assert_eq "$rc6" "7" "kill switch preserves a failing exit code"

# ── pipe caution: a PASS from a piped command says it is the last stage's exit code ──────────────
out_pipe="$("$VF" -- bash -c 'false | cat' 2>&1)"; rc_pipe=$?
assert_eq "$rc_pipe" "0" "a piped pass keeps exit 0 (caution never changes the exit code)"
assert_contains "$out_pipe" "PASS:" "piped pass still prints the PASS line"
assert_contains "$out_pipe" "CAUTION:" "piped pass prints the caution"
assert_contains "$out_pipe" "pipefail" "caution names how to check the first stage"
assert_not_contains "$out" "CAUTION:" "an unpiped pass prints no caution"
set +e
out_pipe_fail="$("$VF" -- bash -c 'echo boom | cat; exit 4' 2>&1)"; rc_pipe_fail=$?
set -e
assert_eq "$rc_pipe_fail" "4" "a piped failure keeps its exit code"
assert_not_contains "$out_pipe_fail" "CAUTION:" "a failed piped run prints no caution"

# ── hygiene: no temp files left behind, and zero model invocations in the script ─────────────────
# The capture file is created under TMPDIR, so BOTH the producer run and the scan
# are scoped to this test's own tree: sibling tests invoke the filter concurrently
# in the shared temp dir, and counting it raced them under --jobs (the count moved
# between the two finds through no act of this test).
before="$(find "$TMP" -maxdepth 1 -name 'govern-verify-filter.*' 2>/dev/null | wc -l | tr -d ' ')"
TMPDIR="$TMP" "$VF" -- true >/dev/null 2>&1
after="$(find "$TMP" -maxdepth 1 -name 'govern-verify-filter.*' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$after" "$before" "temp capture file is cleaned up on exit"

# The three new mechanisms are deterministic BY DESIGN — a `claude` invocation here would be a
# recurring bill on the hottest path in the loop. Guard it in the test, not just in review.
assert_eq "$(grep -vE '^[[:space:]]*#' "$VF" | grep -cE '(^|[^a-zA-Z_-])claude([^a-zA-Z_.-]|$)' || true)" "0" \
  "verify-filter.sh invokes claude ZERO times"

# ── a signal: the captured tail is shown and the exit code is 128 plus the signal ────────────────
# A background job starts with SIGINT ignored, and an ignored signal cannot be trapped: INT is only
# asserted where it can be delivered.
sigs="TERM:143 HUP:129"
if [[ -z "$(bash -c 'kill -INT $$; echo ignored' 2>/dev/null)" ]]; then sigs="$sigs INT:130"; fi
for sig in $sigs; do
  name="${sig%:*}"; want="${sig#*:}"
  set +e
  # The command signals its parent (the wrapper) and then ends normally.
  out_sig="$(SIG="$name" "$VF" -- bash -c 'echo "before the kill"; kill -"$SIG" $PPID; exit 0' 2>&1)"; rc_sig=$?
  set -e
  assert_eq "$rc_sig" "$want" "SIG$name to the wrapper exits $want"
  assert_contains "$out_sig" "before the kill" "SIG$name: the captured tail is shown"
  assert_contains "$out_sig" "FAIL($want):" "SIG$name: reported as a failure, never PASS"
done

# ── pipe caution looks at the whole command, not the cut label ──────────────────────────────────
pad="$(printf '%0140d' 0)"
out_long="$("$VF" -- bash -c ": $pad; false | cat" 2>&1)"
assert_contains "$out_long" "CAUTION:" "a pipe past the label cut still prints the caution"

assert_done
