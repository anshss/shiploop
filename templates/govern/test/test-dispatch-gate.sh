#!/usr/bin/env bash
# The dispatch preparer in router-posture-guard.sh: an Agent(subagent_type: "worker") call with no
# fresh packet gets one cut by the hook (pre-dispatch gates, then dispatch-packet.sh) and is allowed;
# a skip/refuse verdict never denies: the spawn proceeds and the verdict lines ride in additionalContext
# beside the packet path (never the ticket blocks again); the model the call passed is recorded in a
# newly cut packet's Model line, never denied.
#
# The hook, the real dispatch.sh (for --print-blocks) and the real common.sh run in a fake scaffolded
# root; pre-dispatch-check.sh and dispatch-packet.sh are stubs so the test controls the verdict and
# can see exactly when a packet was cut.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HOOK="${GOVERN_HOOKS_DIR:-}/router-posture-guard.sh"
[[ -f "$HOOK" && -f "$DIR/../dispatch.sh" ]] || { echo "SKIP: router-posture-guard.sh or dispatch.sh not found"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"
unset GOVERN_RUN GOVERN_TICKET_ROUTE_GUARD GOVERN_DISPATCH_FRESH_HOURS 2>/dev/null || true
export GOVERN_DISPATCH_GATE=1   # assert.sh pins it off suite-wide; this is the test that opts in
export GOVERN_PROPOSAL_GATE=0   # the proposal gate has its own test
export GOVERN_WORKER_FANOUT_NUDGE=0   # the fan-out advisory shares the output object; not under test here

FAKE="$T/fakews"
mk_ws_stub "$FAKE"
mkdir -p "$FAKE/scripts/govern/lib" "$FAKE/queue" "$T/wt"
cp "$HOOK" "$FAKE/scripts/router-posture-guard.sh"
cp "$DIR/../lib/common.sh" "$FAKE/scripts/govern/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$FAKE/scripts/govern/lib/"  # common.sh sources them
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$FAKE/scripts/govern/lib/"
cp "$DIR/../dispatch.sh" "$FAKE/scripts/govern/dispatch.sh"
cat > "$FAKE/queue/tickets.md" <<'TIX'
# Tickets

## #7 tighten the retry ladder

**Done when:** the ladder stops at three.

**Proposed solution:** cap it at three.

**Precision:** stated

---

## #8 log every retry

**Done when:** a log line appears per retry.

**Proposed solution:** add one log line per retry.

**Precision:** stated
TIX
cat > "$FAKE/scripts/govern/pre-dispatch-check.sh" <<EOF2
#!/usr/bin/env bash
echo "\${GOVERN_PDC_NO_RECORD:-}" > "$FAKE/norecord"
if [ -f "$FAKE/verdict" ]; then cat "$FAKE/verdict"; exit 0; fi
case "\$1" in *,*) printf '#7: proceed\n#8: proceed\nplan: %s\n' "\$1" ;; *) echo proceed ;; esac
EOF2
cat > "$FAKE/scripts/govern/dispatch-packet.sh" <<EOF2
#!/usr/bin/env bash
csv="\$1"; model="\$3"; primary="\${csv%%,*}"
mkdir -p "$T/wt/t\$primary"
p="$T/wt/t\$primary/.dispatch-packet.md"
refs="\$(printf '%s' "\$csv" | sed 's/\([0-9][0-9]*\)/#\1/g; s/,/, /g')"
{ printf '<!-- GOVERN:PACKET-CREATED %s -->\n# Dispatch packet for %s\n\nWorktree: x\nModel: %s\n' "\$(date +%s)" "\$refs" "\$model"; for n in \$(printf '%s' "\$csv" | tr ',' ' '); do printf '\n## Ticket #%s\n' "\$n"; done; } > "\$p"
echo "\$csv \$model" >> "$FAKE/cuts.log"
echo "\$p"; echo "Resolve \$refs. Read your packet at \$p first and follow it."
EOF2

mk_packet() { # <file> <heading-refs> <model-line> <created-epoch>
  local n
  mkdir -p "$(dirname "$1")"
  { printf '<!-- GOVERN:PACKET-CREATED %s -->\n# Dispatch packet for %s\n\nWorktree: x\nModel: %s\n' "$4" "$2" "$3"
    for n in $(printf '%s' "$2" | tr -dc '0-9 ,' | tr ',' ' '); do printf '\n## Ticket #%s\n' "$n"; done; } > "$1"
}
NOW="$(date +%s)"
cuts() { [[ -f "$FAKE/cuts.log" ]] && wc -l < "$FAKE/cuts.log" | tr -d ' ' || echo 0; }

spawn() { # <prompt> [model] [type] -> whatever the hook printed (empty = plain allow)
  python3 -c '
import json, sys
ti = {"subagent_type": (sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else "worker"), "description": "dispatch", "prompt": sys.argv[1]}
if len(sys.argv) > 2 and sys.argv[2]:
    ti["model"] = sys.argv[2]
print(json.dumps({"tool_name": "Agent", "session_id": "gate-test", "transcript_path": "/tmp/driver.jsonl", "tool_input": ti}))
' "$1" "${2:-}" "${3:-}" | bash "$FAKE/scripts/router-posture-guard.sh" 2>/dev/null
}
decision() { jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"$1" 2>/dev/null || echo "?"; }
ctx() { jq -r '.hookSpecificOutput.additionalContext // ""' <<<"$1" 2>/dev/null; }
PK7="$T/wt/t7/.dispatch-packet.md"

# 1. no packet named: one is cut, the spawn is allowed, additionalContext carries both blocks + path
out="$(spawn "Resolve #7. Do the work in t7 now.")"
assert_eq "$(decision "$out")" "allow" "1. a spawn with no packet is allowed"
assert_eq "$(cuts)" "1" "1. the hook cut one packet"
assert_not_contains "$(ctx "$out")" "cap it at three." "1. additionalContext does not repeat the ticket blocks"
assert_contains "$(ctx "$out")" "$PK7" "1. additionalContext names the packet path"
assert_contains "$(cat "$PK7")" "Model: sonnet" "1. no model param is recorded as sonnet"

# 2. a fresh packet naming N is reused, not re-cut; its Model line follows the call
mk_packet "$PK7" "#7" "sonnet" "$NOW"
before="$(cuts)"
out="$(spawn "Resolve #7. Read your packet at $PK7 first and follow it." opus)"
assert_eq "$(decision "$out")" "allow" "2. a fresh packet with a different model is allowed, never denied on model"
assert_eq "$(cuts)" "$before" "2. a fresh packet is not re-cut (negative control for 3)"
assert_not_contains "$(cat "$PK7")" "Model: opus" "2. a reused packet is left untouched"

# 3. a stale packet is re-cut
mk_packet "$PK7" "#7" "sonnet" "$(( NOW - 7 * 3600 ))"
before="$(cuts)"
out="$(spawn "Resolve #7. Read your packet at $PK7 first and follow it.")"
assert_eq "$(decision "$out")" "allow" "3. a stale packet does not deny"
assert_eq "$(cuts)" "$((before + 1))" "3. a stale packet (7h, limit 6h) is re-cut"
before="$(cuts)"
mk_packet "$PK7" "#7" "sonnet" "$(( NOW - 7 * 3600 ))"
spawn "Resolve #7. Read your packet at $PK7 first and follow it." >/dev/null
GOVERN_DISPATCH_FRESH_HOURS=8 spawn "Resolve #7. Read your packet at $PK7 first and follow it." >/dev/null
assert_eq "$(cuts)" "$((before + 1))" "3. under GOVERN_DISPATCH_FRESH_HOURS=8 the same packet is reused"

# 4. a packet that does not list every ticket is re-cut as a group
mk_packet "$PK7" "#7" "sonnet" "$NOW"
before="$(cuts)"
out="$(spawn "Resolve #7, #8. Read your packet at $PK7 first and follow it.")"
assert_eq "$(cuts)" "$((before + 1))" "4. a packet missing #8 is re-cut"
assert_contains "$(ctx "$out")" "#7, #8" "4. the group's tickets are named"

# 5. a model passed with no packet is recorded in the cut packet
rm -f "$PK7"
spawn "Resolve #7. Do the work." opus >/dev/null
assert_contains "$(cat "$PK7")" "Model: opus" "5. the cut packet records the call's model"
rm -f "$PK7"
spawn "Resolve #7. Do the work." claude-haiku-5-5 >/dev/null
assert_contains "$(cat "$PK7")" "Model: haiku" "5. a full model id is recorded as its alias"

# 6. a gate verdict never denies: the packet is cut and the verdict rides in the context
printf 'refuse: no proposed solution - the driver must specify before dispatch\n' > "$FAKE/verdict"
rm -f "$PK7"; before="$(cuts)"
out="$(spawn "Resolve #7. Do the work.")"
assert_eq "$(decision "$out")" "allow" "6. a refuse verdict does not deny the spawn"
assert_contains "$(ctx "$out")" "no proposed solution" "6. the verdict line is in additionalContext"
assert_eq "$(cuts)" "$((before + 1))" "6. the packet is cut regardless"
rm -f "$FAKE/verdict"
out="$(spawn "Resolve #7. Do the work.")"
assert_not_contains "$(ctx "$out")" "Pre-dispatch gates" "6. a proceed verdict adds no gate lines (negative control)"

# 6b. the hook only reports: the gates it runs record no state (no counter bump, no escalation)
assert_eq "$(cat "$FAKE/norecord")" "1" "6b. the hook runs pre-dispatch-check.sh with GOVERN_PDC_NO_RECORD=1"

# 7. kill switch: no packet cut, no context
rm -f "$PK7"; before="$(cuts)"
out="$(GOVERN_DISPATCH_GATE=0 spawn "Resolve #7. Do the work.")"
assert_eq "$out" "" "7. GOVERN_DISPATCH_GATE=0 is a no-op: plain allow"
assert_eq "$(cuts)" "$before" "7. nothing is cut with the switch off"

# 8. no model on the call: the packet records the model the spawned type's own definition names
mkdir -p "$FAKE/.claude/agents"
printf -- '---\nname: worker\nmodel: sonnet\n---\nbody model: opus\n' > "$FAKE/.claude/agents/worker.md"
printf -- '---\nname: worker-retry\nmodel: opus\n---\n' > "$FAKE/.claude/agents/worker-retry.md"
rm -f "$PK7"
out="$(spawn "Resolve #7. Do the work." "" worker-retry)"
assert_contains "$(cat "$PK7")" "Model: opus" "8. a bare worker-retry spawn records opus, the model its definition runs"
rm -f "$PK7"
out="$(spawn "Resolve #7. Do the work." "" worker)"
assert_contains "$(cat "$PK7")" "Model: sonnet" "8. a bare worker spawn records sonnet"
rm -f "$PK7"
out="$(spawn "Resolve #7. Do the work." sonnet worker-retry)"
assert_contains "$(cat "$PK7")" "Model: sonnet" "8. worker-retry with an explicit model records the call's model"
rm -f "$PK7"
rm -f "$FAKE/.claude/agents/worker-retry.md"
out="$(spawn "Resolve #7. Do the work." "" worker-retry)"
assert_contains "$(cat "$PK7")" "Model: sonnet" "8. a type whose definition file is absent falls back to sonnet"

# 8b. a plugin-served type (shiploop:<name>) is a worker too, and its model comes from the plugin's
#     agent file, read through the resolver (lib/hub-resolve.sh): the workspace's override of that
#     file when one exists, else the plugin's template. The workspace's bare copy plays no part.
mkdir -p "$FAKE/scripts/lib" "$T/plugin/templates/lib" "$T/plugin/templates/.claude/agents"
cp "$DIR/../../lib/hub-resolve.sh" "$FAKE/scripts/lib/hub-resolve.sh" 2>/dev/null \
  || cp "$DIR/../../scripts/lib/hub-resolve.sh" "$FAKE/scripts/lib/hub-resolve.sh"
cp "$FAKE/scripts/lib/hub-resolve.sh" "$T/plugin/templates/lib/hub-resolve.sh"
printf -- '---\nname: worker-retry\nmodel: opus\n---\n' > "$T/plugin/templates/.claude/agents/worker-retry.md"
rm -f "$PK7"
out="$(SHIPLOOP_PLUGIN_ROOT="$T/plugin" spawn "Resolve #7. Do the work." "" shiploop:worker-retry)"
assert_contains "$(cat "$PK7" 2>/dev/null)" "Model: opus" "8b. a shiploop:worker-retry spawn cuts a packet recording the plugin definition's model"
mkdir -p "$FAKE/.shiploop/overrides/.claude/agents"
printf -- '---\nname: worker-retry\nmodel: haiku\n---\n' > "$FAKE/.shiploop/overrides/.claude/agents/worker-retry.md"
rm -f "$PK7"
out="$(SHIPLOOP_PLUGIN_ROOT="$T/plugin" spawn "Resolve #7. Do the work." "" shiploop:worker-retry)"
assert_contains "$(cat "$PK7" 2>/dev/null)" "Model: haiku" "8b. the workspace's override of the plugin agent file takes precedence"
rm -rf "$FAKE/.shiploop"

# 9. print_blocks reads the proposal through the gate's own extractor (govern::ticket_proposal):
#    a labelled real proposal beats the filing-time placeholder beside it, a placeholder-only
#    ticket reads as none found, and two real proposals read as ambiguous instead of first-wins.
cat >> "$FAKE/queue/tickets.md" <<'TIX'

## #9 exact label proposal

**Done when:** the exact label reads back.

**Proposed solution:** keep the exact label form.

**Precision:** stated

---

## #10 labelled proposal beside the placeholder

**Done when:** the labelled form reads back.

**Proposed solution (verified on the fixture):** take the labelled form.

**Proposed solution:** _(advisor: fill in before dispatch, placeholder)_

**Precision:** stated

---

## #11 placeholder only

**Done when:** none-found is printed.

**Proposed solution:** _(advisor: fill in before dispatch, placeholder)_

**Precision:** stated

---

## #12 two real proposals

**Done when:** ambiguous is printed.

**Proposed solution:** the first real proposal.

**Proposed solution:** the second real proposal.

---
TIX
out="$(bash "$FAKE/scripts/govern/dispatch.sh" --print-blocks 9,10,11,12 2>/dev/null)"
assert_contains "$out" "keep the exact label form." "9a. an exact-label proposal is printed"
assert_contains "$out" "take the labelled form." "9b. a labelled real proposal beats the placeholder beside it"
assert_contains "$out" "(none found)" "9c. a placeholder-only ticket prints none found"
assert_contains "$out" "(ambiguous: more than one real Proposed solution" "9d. two real proposals print the gate's ambiguous verdict"

# 10. a live worker on the ticket is named, also when a fresh packet skips the gates; never a block.
#     The liveness fact is a stub here: this asserts the call and what the hook does with its answer.
cp "$FAKE/scripts/govern/lib/facts.sh" "$T/facts.real"
cat >> "$FAKE/scripts/govern/lib/facts.sh" <<EOF2
govern::ticket_worker_live() { echo "\$*" >> "$FAKE/live.calls"; [ "\$1" = 7 ] || return 1; echo "3 /wt/some dir/t7"; }
EOF2
mk_packet "$PK7" "#7" "sonnet" "$(date +%s)"
before="$(cuts)"
out="$(spawn "Resolve #7. Read your packet at $PK7 first and follow it.")"
assert_eq "$(decision "$out")" "allow" "10. a live worker does not block the spawn"
assert_eq "$(cuts)" "$before" "10. the fresh packet is still reused"
assert_contains "$(ctx "$out")" "A worker on #7 is already live: active 3 min ago in /wt/some dir/t7." "10. the live worker is named beside a fresh packet"
assert_contains "$(ctx "$out")" "Packet for #7" "10. with the packet path"
assert_eq "$(cat "$FAKE/live.calls")" "7" "10. asked once, with the ticket number alone"
out="$(spawn "Resolve #8. Do the work.")"
assert_not_contains "$(ctx "$out")" "already live" "10. no line for a ticket with no live worker"
cp "$T/facts.real" "$FAKE/scripts/govern/lib/facts.sh"
printf '\nunset -f govern::ticket_worker_live 2>/dev/null || true\n' >> "$FAKE/scripts/govern/lib/facts.sh"
out="$(spawn "Resolve #7. Read your packet at $PK7 first and follow it.")"
assert_contains "$(ctx "$out")" "Packet for #7" "10. without that function the spawn is prepared as usual"
assert_not_contains "$(ctx "$out")" "already live" "10. and says nothing about live workers"

# 11. no packet came out: the context says so
printf '#!/usr/bin/env bash\nexit 1\n' > "$FAKE/scripts/govern/dispatch-packet.sh"
rm -f "$PK7"
out="$(spawn "Resolve #7. Do the work.")"
assert_eq "$(decision "$out")" "allow" "11. a failed cut does not block the spawn"
assert_contains "$(ctx "$out")" "No packet was cut for #7" "11. the context says there is no packet"
assert_contains "$(ctx "$out")" "npm run govern:dispatch -- 7" "11. and how to cut one"

assert_done
