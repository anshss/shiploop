#!/usr/bin/env bash
# The Stop hook that records a session's spend (hooks/session-spend.sh):
#   1. a transcript with a cost-state entry yields a row with source cost-state, the reported cost
#      and per-model tokens; the second Stop of the same session carries the deltas, the first none;
#   2. a transcript with only message.usage yields source usage-summed, priced through the active
#      profile, durationKind span, summing the subagent transcripts beside it, with one response
#      written as several lines counted once;
#   3. a malformed or absent transcript, a non-Stop event and GOVERN_SESSION_SPEND=0 write nothing;
#   4. SHIPLOOP_SPEND_AWARENESS=0 stops the runner before the hook starts;
#   5. the plugin wires the Stop entry once, and the workspace gitignore keeps the file out of git.
# Asserts on the hub's templates, so it runs only from a hub checkout (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
HOOK="$HUB/templates/hooks/session-spend.sh"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HOOK" ] || { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

W="$ROOT/fake"; mkdir -p "$W/scripts/govern/lib" "$W/scripts/lib/model-profiles" "$W/governor"
mk_ws_stub "$W"
cp "$HOOK" "$W/scripts/session-spend.sh"
cp "$HUB/templates/govern/lib/common.sh" "$W/scripts/govern/lib/common.sh"
cp "$HUB/templates/govern/lib/lock.sh" "$HUB/templates/govern/lib/facts.sh" "$HUB/templates/govern/lib/tickets.sh" "$W/scripts/govern/lib/"  # common.sh sources them
for lib in flows pregate landed valjob valpending plan; do [ -f "$HUB/templates/govern/lib/$lib.sh" ] && cp "$HUB/templates/govern/lib/$lib.sh" "$W/scripts/govern/lib/"; done
cp "$HUB/templates/lib/model-profiles/"*.conf "$W/scripts/lib/model-profiles/"
ROWS="$W/governor/session-spend.jsonl"

stop_payload() { jq -nc --arg sid "$1" --arg tp "$2" '{hook_event_name:"Stop",session_id:$sid,transcript_path:$tp,stop_hook_active:false}'; }
run() { printf '%s' "$1" | env -u GOVERN_WS_ROOT -u GOVERN_MODEL_PROFILE_DIR "${@:2}" bash "$W/scripts/session-spend.sh"; }
rows() { [ -f "$ROWS" ] && wc -l < "$ROWS" | tr -d ' ' || echo 0; }

# 1. cost-state, two Stops
TP1="$ROOT/proj/s1.jsonl"; mkdir -p "$ROOT/proj"
{
  echo '{"type":"user","timestamp":"2026-12-18T10:00:00.000Z","message":{"role":"user"}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:05.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":5,"output_tokens":5}}}'
  echo '{"type":"cost-state","sessionId":"s1","totalCostUSD":1.5,"totalAPIDuration":4000,"totalDuration":60000,"modelUsage":{"claude-opus-5-5":{"inputTokens":100,"outputTokens":50,"cacheReadInputTokens":1000,"cacheCreationInputTokens":200,"costUSD":1.5}}}'
} > "$TP1"
out1="$(run "$(stop_payload s1 "$TP1")")"
assert_eq "$(rows)" "1" "1. the first Stop appends one row"
assert_eq "$(jq -r '.hookSpecificOutput.hookEventName' <<<"$out1")" "Stop" "1. the Stop prints added context for the Stop event"
assert_eq "$(jq -r '.hookSpecificOutput.additionalContext' <<<"$out1")" 'This session: $1.50, 0h' "1. the first Stop's line has no delta clause"
assert_eq "$(jq -r 'has("decision")' <<<"$out1")" "false" "1. the output never blocks"
r="$(sed -n '1p' "$ROWS")"
assert_eq "$(jq -r '.source' <<<"$r")" "cost-state" "1. source is cost-state"
assert_eq "$(jq -r '.costUsd' <<<"$r")" "1.5" "1. the reported cost is recorded"
assert_eq "$(jq -r '.costSource' <<<"$r")" "reported" "1. costSource is reported"
assert_eq "$(jq -r '.durationMs' <<<"$r")" "60000" "1. the duration is totalDuration"
assert_eq "$(jq -r '.tokens.total' <<<"$r")" "1350" "1. tokens sum the model usage (100+50+1000+200)"
assert_eq "$(jq -r '.models["claude-opus-5-5"].costUsd' <<<"$r")" "1.5" "1. per-model cost is kept"
assert_eq "$(jq -r '[.dTokens, .dCostUSD, .dDurationMs] | map(. == null) | all' <<<"$r")" "true" "1. the first Stop has no deltas"
assert_eq "$(jq -r '.sessionId' <<<"$r")" "s1" "1. the row names the session"
{
  echo '{"type":"cost-state","sessionId":"s1","totalCostUSD":2.25,"totalDuration":150000,"modelUsage":{"claude-opus-5-5":{"inputTokens":300,"outputTokens":150,"cacheReadInputTokens":2000,"cacheCreationInputTokens":250,"costUSD":2.25}}}'
} >> "$TP1"
out2="$(run "$(stop_payload s1 "$TP1")")"
assert_eq "$(jq -r '.hookSpecificOutput.additionalContext' <<<"$out2")" 'This session: $2.25, 0h (delta since last stop +$0.75, +2m)' "1. the second Stop's line carries the delta since the last stop"
r="$(sed -n '2p' "$ROWS")"
assert_eq "$(jq -r '.dCostUSD' <<<"$r")" "0.75" "1. the second Stop carries the cost delta"
assert_eq "$(jq -r '.dTokens' <<<"$r")" "1350" "1. the second Stop carries the token delta (2700 - 1350)"
assert_eq "$(jq -r '.dDurationMs' <<<"$r")" "90000" "1. the second Stop carries the duration delta"
# another session's rows are never the baseline
run "$(stop_payload s9 "$TP1")" >/dev/null
assert_eq "$(sed -n '3p' "$ROWS" | jq -r '.dCostUSD')" "null" "1. a different session starts with no delta"

# 2. usage only: priced through the glm profile, one response on two lines counted once, subagent summed
TP2="$ROOT/proj/s2.jsonl"; mkdir -p "$ROOT/proj/s2/subagents"
{
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"a1","model":"glm-5.3-flash","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:30.000Z","message":{"id":"a1","model":"glm-5.3-flash","usage":{"input_tokens":1000,"output_tokens":200,"cache_read_input_tokens":10000,"cache_creation_input_tokens":500}}}'
  echo '{"type":"user","timestamp":"2026-12-18T10:02:00.000Z","message":{"role":"user"}}'
} > "$TP2"
echo '{"type":"assistant","timestamp":"2026-12-18T10:01:00.000Z","message":{"id":"c1","model":"glm-5.3-flash","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":30,"cache_creation_input_tokens":40}}}' > "$ROOT/proj/s2/subagents/agent-x1.jsonl"
run "$(stop_payload s2 "$TP2")" SHIPLOOP_MODEL_PROFILE=glm >/dev/null
r="$(tail -1 "$ROWS")"
assert_eq "$(jq -r '.source' <<<"$r")" "usage-summed" "2. source is usage-summed"
assert_eq "$(jq -r '.durationKind' <<<"$r")" "span" "2. durationKind is span"
assert_eq "$(jq -r '.durationMs' <<<"$r")" "120000" "2. the span runs first to last entry"
assert_eq "$(jq -r '.tokens.total' <<<"$r")" "11800" "2. tokens sum the session and its subagent (11700 + 100)"
assert_eq "$(jq -r '.costSource' <<<"$r")" "priced" "2. costSource is priced"
assert_eq "$(jq -r '.costUsd * 1000000 | round' <<<"$r")" "643" "2. cost is priced from the profile for session and subagent (input+write at 0.15, read 0.03, out 0.50, per 1M)"
n="$(rows)"
run "$(stop_payload s3 "$TP2")" >/dev/null
assert_eq "$(tail -1 "$ROWS" | jq -r '.costUsd')" "null" "2. with no profile a usage-only session carries no cost"
assert_eq "$(tail -1 "$ROWS" | jq -r '.costSource')" "null" "2. and no costSource"

# 3. nothing written
n="$(rows)"
printf 'not json at all\n{"broken\n' > "$ROOT/proj/bad.jsonl"
run "$(stop_payload s4 "$ROOT/proj/bad.jsonl")"
run "$(stop_payload s4 "$ROOT/proj/absent.jsonl")"
run "$(stop_payload s4 "")"
run "$(jq -nc --arg tp "$TP1" '{hook_event_name:"PostToolUse",session_id:"s5",transcript_path:$tp}')"
run ""
run "$(stop_payload s6 "$TP1")" GOVERN_SESSION_SPEND=0
assert_eq "$(rows)" "$n" "3. malformed, absent, non-Stop, empty and switched-off inputs write no row"

# the spend component off: neither the row nor the line
n="$(rows)"
assert_eq "$(run "$(stop_payload s8 "$TP1")" SHIPLOOP_SPEND_AWARENESS=0)" "" "3. with the spend component off the hook prints no line"
assert_eq "$(rows)" "$n" "3. and appends no row"

# 4. the runner gates the hook on its component
mkdir -p "$ROOT/gate/scripts/lib" "$ROOT/gate/governor"
printf 'META_ROOT="%s"\nREPOS=(alpha)\n' "$ROOT/gate" > "$ROOT/gate/scripts/lib/workspace.sh"
cp "$HUB/templates/lib/hub-resolve.sh" "$ROOT/gate/scripts/lib/hub-resolve.sh"
printf 'export SHIPLOOP_SPEND_AWARENESS=0\n' >> "$ROOT/gate/scripts/lib/workspace.sh"
gate_run() {
  ( cd "$ROOT/gate" && printf '%s' "$(stop_payload s7 "$TP1")" | env -u GOVERN_WS_ROOT SHIPLOOP_PLUGIN_ROOT="$HUB" CLAUDE_PROJECT_DIR="$ROOT/gate" \
      bash "$ROOT/gate/scripts/lib/hub-resolve.sh" --hook hooks/session-spend.sh >/dev/null 2>&1 )
}
gate_run
assert_eq "$([ -f "$ROOT/gate/governor/session-spend.jsonl" ] && echo yes || echo no)" "no" "4. with the component off the runner exits before the hook writes"
sed -i.bak '/SHIPLOOP_SPEND_AWARENESS=0/d' "$ROOT/gate/scripts/lib/workspace.sh"; rm -f "$ROOT/gate/scripts/lib/workspace.sh.bak"
gate_run
assert_eq "$([ -f "$ROOT/gate/governor/session-spend.jsonl" ] && echo yes || echo no)" "yes" "4. with the component on the same call writes the row"

# 5. wiring
assert_eq "$(jq -r '[.hooks.Stop[]?.hooks[].command | select(contains("session-spend.sh"))] | length' "$HUB/hooks/hooks.json")" "1" "5. the plugin wires the Stop entry once"
assert_contains "$(cat "$HUB/templates/gitignore")" "governor/session-spend.jsonl" "5. the workspace gitignore template ignores the rows file"
assert_contains "$(cat "$HUB/templates/lib/profile.sh")" "SHIPLOOP_SPEND_AWARENESS 1 1" "5. the component is on in both profiles"
assert_done
