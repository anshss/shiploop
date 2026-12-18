#!/usr/bin/env bash
# Guard for templates/hooks/advisor-steer-guard.sh: the per-worker count of messages the advisor
# sends DOWN to each worker it dispatched. Drives the real hook with real PreToolUse payloads, one
# process per tool call, exactly as the runtime does -- the state it counts with lives in TMPDIR, so
# a scratch TMPDIR plus a fresh session id per case is a clean slate with no mocking anywhere.
#
# What is asserted: a dispatch registers the worker's address; messages to it are counted and each
# reports its count as context, never a deny; messages to `main` (a worker reporting up, or the
# advisor answering its own parent) are never counted; a subagent's own calls are never counted.
#
# Self-contained: no assert.sh. Exit 77 = SKIP (missing python3, or the hook not found beside this
# test) -- real preconditions, not doctrine.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$DIR/advisor-steer-guard.sh"
[ -f "$HOOK" ] || { echo "SKIP: advisor-steer-guard.sh not found beside this test"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 77; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"
unset GOVERN_RUN 2>/dev/null || true


# dispatch <session_id> <worker-name> [type] -> hook output (always empty; a dispatch is never denied here)
dispatch() {
  python3 -c '
import json, sys
print(json.dumps({
  "tool_name": "Agent",
  "session_id": sys.argv[1],
  "transcript_path": "/tmp/driver-transcript.jsonl",
  "tool_input": {"subagent_type": sys.argv[3], "name": sys.argv[2], "prompt": "resolve it", "description": "dispatch"},
}))
' "$1" "$2" "${3:-worker}" | bash "$HOOK" 2>/dev/null
}

# steer <session_id> <to> [agent_id] -> hook output (empty = allowed)
steer() {
  python3 -c '
import json, sys
d = {
  "tool_name": "SendMessage",
  "session_id": sys.argv[1],
  "transcript_path": "/tmp/driver-transcript.jsonl",
  "tool_input": {"to": sys.argv[2], "message": "try the other branch"},
}
if len(sys.argv) > 3 and sys.argv[3]:
    d["agent_id"] = sys.argv[3]
print(json.dumps(d))
' "$1" "$2" "${3:-}" | bash "$HOOK" 2>/dev/null
}

reported() { case "$1" in *"Steer "*) return 0 ;; esac; return 1; }
denied() { case "$1" in *'"deny"'*) return 0 ;; esac; return 1; }

echo "the count is reported, never enforced"

dispatch s1 fixer >/dev/null
for i in 1 2 3 4 5; do
  out="$(steer s1 fixer)"
  if denied "$out"; then bad "1. steer #$i was denied: ${out:0:120}"; fi
done
case "$out" in *"Steer 5 to fixer this session."*) ok "1. five steers are all allowed and the fifth reports its count" ;;
  *) bad "1. expected 'Steer 5 to fixer this session.', got: ${out:0:160}" ;; esac

echo "what is NOT a steer"

dispatch s2 fixer >/dev/null
noise=0
for i in 1 2 3; do
  out="$(steer s2 main)"
  reported "$out" && noise=1
done
[ "$noise" = 0 ] && ok "2. messages to \`main\` are never reported" || bad "2. a message to main was reported as a steer"
out="$(steer s2 fixer)"
case "$out" in *"Steer 1 to fixer"*) ok "3. messages to \`main\` did not count: the first real steer is steer 1" ;;
  *) bad "3. the main messages were counted, got: ${out:0:160}" ;; esac

dispatch s3 fixer >/dev/null
child_reported=0
for i in 1 2 3; do
  out="$(steer s3 fixer "a1b2c3d4")"
  reported "$out" && child_reported=1
done
[ "$child_reported" = 0 ] && ok "4. a subagent's own messages (agent_id present) are never counted: a worker asking up is a consult, not a steer" \
  || bad "4. a call carrying agent_id was counted as a steer"

out="$(steer s4 fixer)"
if reported "$out"; then bad "5. a session that never dispatched a worker has no steers"
else ok "5. no dispatch recorded for the session -> nothing is a steer"; fi

echo "the plugin serves the worker as shiploop:<name>: a dispatch of either is a worker"
dispatch sp1 pluginfixer shiploop:worker >/dev/null
out="$(steer sp1 pluginfixer)"
reported "$out" && ok "5b. a message to a shiploop:worker dispatch is counted as a steer" \
  || bad "5b. a shiploop:worker dispatch was not registered as a worker: $out"
dispatch sp2 readonlykid shiploop:investigator >/dev/null
out="$(steer sp2 readonlykid)"
reported "$out" && bad "5c. a message to a shiploop:investigator child must not count: $out" \
  || ok "5c. a message to a shiploop:investigator child is not a steer (negative control)"

echo "the count is per worker: two workers interleaved, each reports its own number"

dispatch s5 fixer >/dev/null
dispatch s5 mopper >/dev/null
out="$(steer s5 fixer)"
case "$out" in *"Steer 1 to fixer"*) ok "7. the first steer to fixer reports fixer's 1" ;;
  *) bad "7. expected 'Steer 1 to fixer', got: ${out:0:160}" ;; esac
out="$(steer s5 mopper)"
case "$out" in *"Steer 1 to mopper"*) ok "7. a steer to a second worker reports the second worker's 1, not 2" ;;
  *) bad "7. expected 'Steer 1 to mopper', got: ${out:0:160}" ;; esac
out="$(steer s5 fixer)"
case "$out" in *"Steer 2 to fixer"*) ok "7. fixer's count continues from fixer's own file" ;;
  *) bad "7. expected 'Steer 2 to fixer', got: ${out:0:160}" ;; esac
out="$(steer s5 mopper)"
case "$out" in *"Steer 2 to mopper"*) ok "7. mopper's count continues from mopper's own file" ;;
  *) bad "7. expected 'Steer 2 to mopper', got: ${out:0:160}" ;; esac

echo "exit code contract: the hook itself always exits 0"
steer s1 fixer >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "6. exits 0" || bad "6. exited $rc, must never be nonzero"

echo
echo "$pass passed, $fail failed"
[ "$fail" = "0" ]
