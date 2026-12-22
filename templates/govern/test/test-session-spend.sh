#!/usr/bin/env bash
# The Stop hook that records a session's spend (hooks/session-spend.sh):
#   1. a usage transcript yields a row with source usage-summed, per-model tokens and durationKind
#      span; the second Stop of the same session carries the deltas, the first none; a cost-state
#      entry never wins over the usage entries; a previous row of another shape is never a baseline;
#      the hook prints nothing at Stop (added context there would start a new model turn);
#   2. the sum covers the subagent transcripts beside it, with one response written as several lines
#      counted once, and no profile adds a cost to the row; the session line prints models largest
#      first and never a dollar figure;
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

# 1. two Stops on a usage transcript, a usage entry between them
TP1="$ROOT/proj/s1.jsonl"; mkdir -p "$ROOT/proj"
{
  echo '{"type":"user","timestamp":"2026-12-18T10:00:00.000Z","message":{"role":"user"}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:05.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200}}}'
} > "$TP1"
out1="$(run "$(stop_payload s1 "$TP1")")"
assert_eq "$(rows)" "1" "1. the first Stop appends one row"
assert_eq "$out1" "" "1. the first Stop prints nothing (no added context, no block)"
r="$(sed -n '1p' "$ROWS")"
assert_eq "$(jq -r '.source' <<<"$r")" "usage-summed" "1. source is usage-summed"
assert_eq "$(jq -r '.durationKind' <<<"$r")" "span" "1. durationKind is span"
assert_eq "$(jq -r '.durationMs' <<<"$r")" "5000" "1. the span runs first to last entry"
assert_eq "$(jq -r '.tokens.total' <<<"$r")" "1350" "1. tokens sum the usage (100+50+1000+200)"
assert_eq "$(jq -r '.models["claude-opus-5-5"].total' <<<"$r")" "1350" "1. tokens are kept per model"
assert_eq "$(jq -r '[.dTokens, .dDurationMs] | map(. == null) | all' <<<"$r")" "true" "1. the first Stop has no deltas"
assert_eq "$(jq -r '.sessionId' <<<"$r")" "s1" "1. the row names the session"
echo '{"type":"assistant","timestamp":"2026-12-18T10:01:35.000Z","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":300,"output_tokens":150,"cache_read_input_tokens":1000,"cache_creation_input_tokens":50}}}' >> "$TP1"
out2="$(run "$(stop_payload s1 "$TP1")")"
assert_eq "$out2" "" "1. the second Stop prints nothing either"
r="$(sed -n '2p' "$ROWS")"
assert_eq "$(jq -r '.dTokens' <<<"$r")" "1500" "1. the second Stop carries the token delta (2850 - 1350)"
assert_eq "$(jq -r '.dDurationMs' <<<"$r")" "90000" "1. the second Stop carries the duration delta"
assert_eq "$(jq -s -r 'map(has("costUsd") or has("costSource") or has("dCostUSD")) | any' "$ROWS")" "false" "1. no row carries a cost key"
# another session's rows are never the baseline
run "$(stop_payload s9 "$TP1")" >/dev/null
assert_eq "$(sed -n '3p' "$ROWS" | jq -r '.dTokens')" "null" "1. a different session starts with no delta"

# 1b. a cost-state after the usage entries never wins: tokens come from the usage entries only
TPC="$ROOT/proj/sc.jsonl"
{
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"c1","model":"claude-opus-5-5","usage":{"input_tokens":7,"output_tokens":3}}}'
  echo '{"type":"cost-state","sessionId":"sc","totalCostUSD":9.5,"totalDuration":600000,"modelUsage":{"claude-opus-5-5":{"inputTokens":9000,"outputTokens":50,"cacheReadInputTokens":1000,"cacheCreationInputTokens":200,"costUSD":9.5}}}'
} > "$TPC"
run "$(stop_payload sc "$TPC")" >/dev/null
r="$(tail -1 "$ROWS")"
assert_eq "$(jq -r '.source' <<<"$r")" "usage-summed" "1b. a trailing cost-state does not change the source"
assert_eq "$(jq -r '.tokens.total' <<<"$r")" "10" "1b. tokens come from the usage entries only"

# 1c. a previous row of another shape is never a baseline
printf '{"ts":1,"sessionId":"sx","source":"cost-state","durationKind":"wall","costUsd":54.77,"durationMs":9000000,"tokens":{"total":99}}\n' >> "$ROWS"
run "$(stop_payload sx "$TP1")" >/dev/null
r="$(tail -1 "$ROWS")"
assert_eq "$(jq -r '.tokens.total' <<<"$r")" "2850" "1c. the new row is written"
assert_eq "$(jq -r '[.dTokens, .dDurationMs] | map(. == null) | all' <<<"$r")" "true" "1c. no delta across an old-shape row"

# 2. usage only under the glm profile: one response on two lines counted once, subagent summed, no cost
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
assert_eq "$(jq -r 'has("costUsd")' <<<"$r")" "false" "2. a priced profile adds no cost to the row"
assert_eq "$(jq -r '.models | keys | length' <<<"$r")" "1" "2. the zero-token entry adds no model"

# 2b. the session line prints both models largest first, and never a dollar figure
TPM="$ROOT/proj/sm.jsonl"
{
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"p1","model":"m-small","usage":{"input_tokens":10,"output_tokens":5}}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:01:00.000Z","message":{"id":"p2","model":"m-big","usage":{"input_tokens":300,"output_tokens":100}}}'
} > "$TPM"
run "$(stop_payload sm "$TPM")" >/dev/null
printf '{"ts":2,"sessionId":"sold","startTs":1,"source":"cost-state","durationKind":"wall","costUsd":5.5,"costSource":"reported","durationMs":3600000,"tokens":{"total":9},"models":{"m-a":{"total":5,"costUsd":3},"m-b":{"total":4,"costUsd":2.5}}}\n' >> "$ROWS"
LINE_LIB="$ROOT/line.sh"
cat > "$LINE_LIB" <<EOS
export GOVERN_WS_ROOT="$W"
source "$W/scripts/govern/lib/common.sh"
GOVERNOR_DIR="$W/governor"
govern::spend_session_line "\$1"
EOS
line_new="$(bash "$LINE_LIB" sm)"
line_old="$(bash "$LINE_LIB" sold)"
assert_contains "$line_new" "This session: 415 tokens (m-big 400, m-small 15)" "2b. two models print largest first"
assert_eq "$(printf '%s' "$line_new" | grep -c '\$')" "0" "2b. a new row prints no dollar figure"
assert_contains "$line_old" "This session: 9 tokens (m-a 5, m-b 4)" "2b. an old-shape row prints tokens"
assert_eq "$(printf '%s' "$line_old" | grep -c '\$')" "0" "2b. an old-shape row with costUsd prints no dollar figure"
n="$(rows)"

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

# 1b. a transcript opening with a file-history-snapshot (nested timestamp text, null top-level timestamp)
TP1B="$ROOT/proj/s1b.jsonl"
{
  echo '{"type":"file-history-snapshot","timestamp":null,"snapshot":{"trackedFileBackups":{},"timestamp":"2026-12-18T09:00:00.000Z"}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T10:01:00.000Z","message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
} > "$TP1B"
before="$(rows)"
run "$(stop_payload s1b "$TP1B")" >/dev/null
r="$(sed -n "$(( before + 1 ))p" "$ROWS")"
assert_eq "$(jq -r '.durationMs' <<<"$r")" "60000" "1b. the span runs between the usage entries, not from the snapshot"
assert_eq "$(jq -r '.startTs' <<<"$r")" "$(jq -nr '"2026-12-18T10:00:00Z" | fromdateiso8601')" "1b. startTs is the first usage entry"

# 5. wiring
assert_eq "$(jq -r '[.hooks.Stop[]?.hooks[].command | select(contains("session-spend.sh"))] | length' "$HUB/hooks/hooks.json")" "1" "5. the plugin wires the Stop entry once"
assert_contains "$(cat "$HUB/templates/gitignore")" "governor/session-spend.jsonl" "5. the workspace gitignore template ignores the rows file"
assert_contains "$(cat "$HUB/templates/lib/profile.sh")" "SHIPLOOP_SPEND_AWARENESS 1 1" "5. the component is on in both profiles"
assert_done
