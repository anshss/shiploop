#!/usr/bin/env bash
# router-posture-guard.sh and agent-watchdog-guard.sh leave a workspace-defined agent type alone:
# a type with its own .claude/agents/<type>.md that shiploop does not ship.
#
# Contract:
#   1. A `lens` spawn (workspace file, not shipped) passes the ticket-route deny that a
#      general-purpose spawn with the same prompt hits.
#   2. A `lens` child past the wall-clock cap is not denied; `worker` and `investigator` still are.
#   3. A type with no agent file (general-purpose, or an unknown name) keeps today's treatment.
#   4. A shipped type is never treated as workspace-defined, even though its file exists.
#   5. The shipped-name list inside each guard equals the agent files the hub ships.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 0; }
[ -n "${GOVERN_HOOKS_DIR:-}" ] && [ -f "$GOVERN_HOOKS_DIR/router-posture-guard.sh" ] \
  && [ -f "$GOVERN_HOOKS_DIR/agent-watchdog-guard.sh" ] || \
  { echo "SKIP: guards not resolvable in this layout"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"
WS="$T/ws"
mkdir -p "$WS/scripts" "$WS/.claude/agents" "$WS/queue"
cp "$GOVERN_HOOKS_DIR/router-posture-guard.sh" "$GOVERN_HOOKS_DIR/agent-watchdog-guard.sh" "$WS/scripts/"
printf '## #1 something\n\n**Proposed solution:** x\n' > "$WS/queue/tickets.md"
export GOVERN_WS_ROOT="$WS"
for t in worker worker-retry lookup investigator investigator-retry lens; do
  printf -- '---\nname: %s\n---\nbody\n' "$t" > "$WS/.claude/agents/$t.md"
done
ROUTER="$WS/scripts/router-posture-guard.sh"
WATCH="$WS/scripts/agent-watchdog-guard.sh"

route() { # <subagent_type> -> hook stdout for a ticket-shaped driver Agent call
  python3 -c '
import json, sys
d = {"tool_name": "Agent", "transcript_path": "/tmp/driver.jsonl", "session_id": "ws-exempt",
     "tool_input": {"prompt": "Resolve #1 end to end.", "description": "ticket 1"}}
if sys.argv[1]:
    d["tool_input"]["subagent_type"] = sys.argv[1]
print(json.dumps(d))' "$1" | env -u GOVERN_RUN bash "$ROUTER" 2>&1
}

out="$(route general-purpose)"
assert_contains "$out" '"permissionDecision": "deny"' "1a. general-purpose on a real ticket is still denied"
out="$(route ghost)"
assert_contains "$out" '"permissionDecision": "deny"' "3a. a type with no agent file is still guarded"
out="$(route lens)"
assert_not_contains "$out" 'permissionDecision' "1b. a lens spawn passes the router-posture guard"

wall() { # <agent_type> <agent_id> -> hook stdout for a call 4000s past first sight
  echo $(( $(date +%s) - 4000 )) > "$TMPDIR/metarepo-agent-watchdog-wallclock-$2"
  printf '{"session_id":"s","transcript_path":"%s/none.jsonl","agent_id":"%s","agent_type":"%s","hook_event_name":"PreToolUse","tool_name":"Bash"}' \
    "$T" "$2" "$1" | env -u GOVERN_AGENT_WALLCLOCK bash "$WATCH"
}
out="$(wall lens a-lens)"
assert_eq "$out" "" "2a. a lens child past the wall-clock cap is not denied"
for t in worker investigator general-purpose ghost; do
  out="$(wall "$t" "a-$t")"
  assert_contains "$out" '"permissionDecision":"deny"' "2b/4. $t past the wall-clock cap is still denied"
done

# The shipped-name list in each guard names exactly the agent files the hub ships.
HUB_AGENTS="$DIR/../../.claude/agents"
if [ -d "$HUB_AGENTS" ]; then
  shipped="$(cd "$HUB_AGENTS" && ls *.md | sed 's/\.md$//' | sort | tr '\n' ' ')"
  for g in router-posture-guard.sh agent-watchdog-guard.sh; do
    listed="$(grep -E '^ *(case "\$t" in|case "\$agent_type" in)?[[:space:]]*worker\|worker-retry\|lookup' "$GOVERN_HOOKS_DIR/$g" \
      | head -n 1 | grep -oE 'worker\|[a-z|-]+\)' | tr -d ')' | tr '|' '\n' | sort | tr '\n' ' ')"
    assert_eq "$listed" "$shipped" "5. $g lists exactly the shipped agent files"
  done
fi
