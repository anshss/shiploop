#!/usr/bin/env bash
# router-posture-guard.sh: GOVERN_HARNESS_AGENT_TYPES lets a workspace's own saved subagent types
# through the ticket-route checks exactly where lookup/investigator pass, and changes nothing else.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 0; }
[ -n "${GOVERN_HOOKS_DIR:-}" ] && [ -f "$GOVERN_HOOKS_DIR/router-posture-guard.sh" ] || \
  { echo "SKIP: router-posture-guard.sh not resolvable in this layout"; exit 0; }
GUARD="$GOVERN_HOOKS_DIR/router-posture-guard.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/hooks" "$T/queue" "$T/scripts/govern/lib"
cp "$GOVERN_HOOKS_DIR/router-posture-guard.sh" "$T/hooks/router-posture-guard.sh"
GUARD="$T/hooks/router-posture-guard.sh"
SUITE_GOVERN_DIR="$(cd "$GOVERN_HOOKS_DIR/../govern" 2>/dev/null && pwd)"
[ -n "$SUITE_GOVERN_DIR" ] || SUITE_GOVERN_DIR="$(cd "$GOVERN_HOOKS_DIR/govern" 2>/dev/null && pwd)"
cp "$SUITE_GOVERN_DIR/ticket-proposal.sh" "$T/scripts/govern/ticket-proposal.sh"
cp "$SUITE_GOVERN_DIR/lib/common.sh" "$T/scripts/govern/lib/common.sh"
cp "$SUITE_GOVERN_DIR/lib/lock.sh" "$SUITE_GOVERN_DIR/lib/facts.sh" "$SUITE_GOVERN_DIR/lib/tickets.sh" "$T/scripts/govern/lib/"  # common.sh sources them
cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #60 — a real proposal

**Severity:** Low

Observed: something small in one file.
Done when: PR opens.

**Proposed solution:** Change the retry ladder to stop at three attempts instead of five.

**Precision:** scoped
TIX
PL="$T/payload.json"

# A ticket-shaped prompt from the driver: a general-purpose child gets the ticket advisory.
payload() { # <subagent_type>
  python3 -c '
import json, sys
print(json.dumps({
  "tool_name": "Agent",
  "transcript_path": "/tmp/fake-transcript.jsonl",
  "session_id": "harness-types",
  "tool_input": {"prompt": "Resolve #60 end to end.", "description": "delegated task", "subagent_type": sys.argv[1]},
}))
' "$1" > "$PL"
}

run() { # <knob value> <subagent_type>
  payload "$2"
  env -u GOVERN_RUN GOVERN_HARNESS_AGENT_TYPES="$1" bash "$GUARD" < "$PL" 2>&1
}

base_lens="$(run "" lens)"
assert_contains "$base_lens" 'ticket #60' "1. knob unset: a ticket-shaped lens spawn gets the ticket advisory"
assert_not_contains "$base_lens" 'permissionDecision' "1. ...and is never denied"

out="$(run "lens" lens)"
assert_eq "$out" "" "2. knob=lens: a lens spawn passes silently"

out="$(run "foo, lens" lens)"
assert_eq "$out" "" "3. knob=foo, lens: a listed type passes (spaces ignored)"

for t in general-purpose worker; do
  assert_eq "$(run "lens" "$t")" "$(run "" "$t")" "4. knob=lens: a $t spawn behaves exactly as with the knob unset"
done
assert_contains "$(run "lens" general-purpose)" 'ticket #60' "5. knob=lens: a general-purpose spawn still gets the advisory"

assert_eq "$(run "lens" investigator)" "" "6. knob=lens: investigator still passes"
assert_contains "$(run "lens" lens-extra)" 'ticket #60' "7. knob=lens: a prefix-sharing type is not matched"

assert_done
