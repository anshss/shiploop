#!/usr/bin/env bash
# agent-watchdog-guard.sh: the PreToolUse hook porting the headless launcher's wall-clock watchdog
# to the interactive lane, alongside agent-progress-guard.sh (early-abort + idle supervision).
# There is deliberately no per-agent token-volume cap; the hook's own header says why.
#
# Covered here:
#   1. DRIVER call (no agent_id) → silent no-op, never touched. The hard constraint: an
#      advisor/driver session's OWN tool calls must never be denied by this hook.
#   2. Subagent, FRESH wall-clock (first call, no prior state) → not blocked.
#   3. Subagent, STALE wall-clock (state file pre-seeded past the cap) → blocked, reason names
#      both the elapsed time and the remedy: the agent cannot be resumed (its clock never
#      resets), the advisor re-dispatches. It no longer tells THIS agent to raise the knob.
#   3b. A SECOND call past the cap with the same agent_id (the resume case) is denied again.
#   4. Wall-clock kill switch (GOVERN_AGENT_WALLCLOCK=0) on the SAME stale state → not blocked.
#   7. Under the cap → not blocked (a healthy child is never touched).
#   8. Missing transcript_path/session_id → silent no-op, no crash. Absence of data is never
#      evidence of doom.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

# Two layouts: scripts/agent-watchdog-guard.sh in a scaffolded workspace,
# templates/hooks/agent-watchdog-guard.sh in the hub repo.
GUARD="$GOVERN_HOOKS_DIR/agent-watchdog-guard.sh"
[ -f "$GUARD" ] || { echo "SKIP: agent-watchdog-guard.sh not found under $GOVERN_HOOKS_DIR"; exit 77; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP/tmp"; mkdir -p "$TMPDIR"   # isolate the wall-clock state files from the real /tmp
mk_ws_stub "$TMP/ws"   # exports GOVERN_WS_ROOT so the guard's common.sh source resolves hermetically

# payload <agent_id|""> <transcript_path> <session_id>
payload() {
  local agent_id="$1" transcript="$2" session_id="$3"
  if [ -n "$agent_id" ]; then
    printf '{"session_id":"%s","transcript_path":"%s","agent_id":"%s","agent_type":"worker","hook_event_name":"PreToolUse","tool_name":"Bash"}' \
      "$session_id" "$transcript" "$agent_id"
  else
    printf '{"session_id":"%s","transcript_path":"%s","hook_event_name":"PreToolUse","tool_name":"Bash"}' \
      "$session_id" "$transcript"
  fi
}

PROJ="$TMP/proj"; mkdir -p "$PROJ"

# ── 1. DRIVER call — no agent_id at all ─────────────────────────────────────────────────────────
out1="$(payload "" "$PROJ/s1.jsonl" s1 | env bash "$GUARD")"
assert_eq "$out1" "" "no agent_id (the driver's own call) → never touched, no output"

# ── 2. Subagent, fresh wall-clock — first call ever seen for this agent_id ─────────────────────
out2="$(payload wc-fresh "$PROJ/s2.jsonl" s2 | env bash "$GUARD")"
assert_eq "$out2" "" "a subagent's FIRST tool call is never past the wall-clock cap"

# ── 3. Subagent, stale wall-clock — state file pre-seeded 4000s in the past (cap 3600s) ─────────
echo $(( $(date +%s) - 4000 )) > "$TMPDIR/metarepo-agent-watchdog-wallclock-wc-stale"
out3="$(payload wc-stale "$PROJ/s3.jsonl" s3 | env bash "$GUARD")"
assert_contains "$out3" '"permissionDecision":"deny"' "past the wall-clock cap → the next tool call is denied"
assert_contains "$out3" "GOVERN_AGENT_WALLCLOCK" "the deny reason names the knob, raised for the re-dispatch"
assert_contains "$out3" "cannot be resumed" "the deny says the agent itself cannot be resumed"
assert_contains "$out3" "re-dispatch" "the deny names the remedy: the advisor re-dispatches the ticket"
assert_not_contains "$out3" "Raise GOVERN_AGENT_WALLCLOCK" \
  "the deny no longer offers raising the cap as a remedy for THIS agent"
assert_contains "$out3" "wc-stale" "the deny reason identifies WHICH child tripped it"

# ── 3b. The resume case: a second call past the cap with the same agent_id is denied again ─────
out3b="$(payload wc-stale "$PROJ/s3.jsonl" s3 | env bash "$GUARD")"
assert_contains "$out3b" '"permissionDecision":"deny"' \
  "a second call past the cap with the same agent_id is denied again (the clock never resets)"

# ── 4. Same stale state, kill switch GOVERN_AGENT_WALLCLOCK=0 ──────────────────────────────────
out4="$(payload wc-stale "$PROJ/s3.jsonl" s3 | env GOVERN_AGENT_WALLCLOCK=0 bash "$GUARD")"
assert_eq "$out4" "" "GOVERN_AGENT_WALLCLOCK=0 → not blocked even on the SAME stale state"

# ── 7. Under the cap: a healthy child is never touched ───────────────────────────────────────
out7="$(payload wc-under "$PROJ/s7.jsonl" s7 | env bash "$GUARD")"
assert_eq "$out7" "" "fresh wall-clock → no output"

# ── 8. Minimal payload carrying no transcript_path/session_id ─────────────────────────────────
out8="$(printf '{"agent_id":"wc-nopath","agent_type":"worker","hook_event_name":"PreToolUse","tool_name":"Bash"}' \
  | env bash "$GUARD")"
assert_eq "$out8" "" "no transcript_path/session_id on stdin → silent no-op, never a crash"

# ── 9. Past the cap, landing still passes; everything else is denied ─────────────────────────
call() { # <tool> <tool_input-json>
  printf '{"agent_id":"wc-stale","agent_type":"worker","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s}' "$1" "$2" \
    | env bash "$GUARD"
}
assert_eq "$(call Bash '{"command":"cd /w && npm run govern:ship -- --add \"shiploop/a b\" 207"}')" "" \
  "past the cap: npm run govern:ship passes"
assert_eq "$(call Bash '{"command":"bash scripts/govern/ship.sh 207"}')" "" "past the cap: scripts/govern/ship.sh passes"
assert_eq "$(call Write '{"file_path":"/w/governor/reports/207.json","content":"{}"}')" "" \
  "past the cap: a Write under governor/reports/ passes"
assert_contains "$(call Bash '{"command":"npm test"}')" '"permissionDecision":"deny"' "past the cap: any other Bash is denied"
assert_contains "$(call Write '{"file_path":"/w/src/a.ts","content":"x"}')" '"permissionDecision":"deny"' \
  "past the cap: a Write elsewhere is denied"
assert_contains "$(call Write '{"file_path":"/w/governor/reports/../../src/a.ts","content":"x"}')" '"permissionDecision":"deny"' \
  "past the cap: a path that climbs out of governor/reports/ is denied"
assert_contains "$(call Read '{"file_path":"/w/governor/reports/207.json"}')" '"permissionDecision":"deny"' \
  "past the cap: only writes count as landing, a Read is denied"
assert_eq "$(printf '{"agent_id":"wc-under","agent_type":"worker","tool_name":"Bash","tool_input":{"command":"npm test"}}' | env bash "$GUARD")" "" \
  "under the cap: an ordinary call passes (negative control for the allowance)"

assert_done
