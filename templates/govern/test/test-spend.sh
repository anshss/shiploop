#!/usr/bin/env bash
# govern:spend (govern/spend.sh), read over a fixture project dir, history and spend file:
#   1. the default output has a header per window (7 days, 30 days, older), session sums (hours,
#      tokens, tokens per model, never a dollar figure) from the transcripts and ticket sums from the history,
#      where a row with no PR times adds no CI wait;
#   2. the expensive-ticket list is capped at five, ordered by tokens, and a ticket outside the
#      30 days never appears;
#   3. the two ratios print their numerators and denominators: CI wait share (per ticket and the
#      mean) and retry rate (overall, per repo, per model);
#   4. --ticket-line, --session-line (with and without a delta, with a ticket resolved since the
#      session began) and --ticket print the one fact each;
#   5. an empty history prints only the session figures and no ratio inputs; --json is one object;
#   6. no judgment word appears.
#   8. rows with a mode: direct work reads "time on the session" and adds no worker minutes, a row
#      whose worker is counted on another ticket adds none either, a retry's figures add to the failed
#      attempt's, and CI wait prints without an elapsed time while the share does not.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
SP="$DIR/../spend.sh"
[ -f "$SP" ] || { echo "SKIP: spend.sh not found" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
W="$ROOT/fake"; mkdir -p "$W/scripts/govern/lib" "$W/governor"
mk_ws_stub "$W"
cp "$SP" "$W/scripts/govern/spend.sh"
cp "$DIR/../lib/common.sh" "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$W/scripts/govern/lib/"
for lib in flows pregate landed valjob valpending plan; do [ -f "$DIR/../lib/$lib.sh" ] && cp "$DIR/../lib/$lib.sh" "$W/scripts/govern/lib/"; done
export CLAUDE_CONFIG_DIR="$ROOT/claude"
ENC="$(printf '%s' "$W" | sed 's/[^A-Za-z0-9]/-/g')"
PROJ="$CLAUDE_CONFIG_DIR/projects/$ENC"; mkdir -p "$PROJ"
NOW="$(date +%s)"
DAY=86400
set_mtime() { # <file> <epoch>
  touch -d "@$2" "$1" 2>/dev/null || touch -t "$(date -r "$2" +%Y%m%d%H%M.%S)" "$1"
}
spend() { ( cd "$W" && GOVERN_WS_ROOT="$W" bash "$W/scripts/govern/spend.sh" "$@" 2>&1 ); }

# sessions: A is recent with usage entries an hour apart, B is one usage entry (10 days old)
{
  echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"a1","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":50}}}'
  echo '{"type":"assistant","timestamp":"2026-12-18T11:00:00.000Z","message":{"id":"a2","model":"claude-opus-5-5","usage":{"cache_read_input_tokens":1000,"cache_creation_input_tokens":200}}}'
  echo '{"type":"cost-state","totalCostUSD":2.0,"totalDuration":3600000,"modelUsage":{"claude-opus-5-5":{"inputTokens":900000,"outputTokens":50,"cacheReadInputTokens":1000,"cacheCreationInputTokens":200,"costUSD":2.0}}}'
} > "$PROJ/sessA.jsonl"
echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"x1","model":"m-unpriced","usage":{"input_tokens":10,"output_tokens":20,"cache_read_input_tokens":30,"cache_creation_input_tokens":40}}}' > "$PROJ/sessB.jsonl"
set_mtime "$PROJ/sessA.jsonl" "$NOW"
set_mtime "$PROJ/sessB.jsonl" "$((NOW - 10 * DAY))"

# history
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
row() { # <ticket> <days-ago> <status> <tokens> <elapsedMs|null> <ciwaitMin|null> <repo>
  local ts=$((NOW - $2 * DAY)) c='null' m='null'
  if [ "$6" != "null" ]; then c="\"$(iso "$((ts - $6 * 60))")\""; m="\"$(iso "$ts")\""; fi
  printf '{"ticket":%s,"ts":%s,"status":"%s","tokens":{"total":%s},"elapsedMs":%s,"prCreatedAt":%s,"prMergedAt":%s,"repos":["%s"],"model":"m1"}\n' "$1" "$ts" "$3" "$4" "$5" "$c" "$m" "$7"
}
HIST="$W/governor/ticket-history.jsonl"
{
  row 1 1 resolved 1000 1800000 20 alpha
  row 2 3 resolved 5000 2400000 10 alpha
  row 3 20 resolved 3000 300000 null alpha
  row 4 40 resolved 9999 60000 null alpha
  row 5 2 parked 2000 null null beta
  row 5 1 resolved 8000 600000 null beta
  row 6 2 resolved 4000 null null beta
  row 7 2 resolved 6000 null null beta
  row 8 2 resolved 7000 null null beta
} > "$HIST"
printf '{"ts":%s,"sessionId":"old1","source":"cost-state","costUsd":3.0,"durationMs":7200000,"tokens":{"total":500}}\n' "$((NOW - 45 * DAY - 60))" > "$W/governor/session-spend.jsonl"

out="$(spend)"
assert_contains "$out" "last 7 days" "1. a header for the 7-day window"
assert_contains "$out" "last 30 days" "1. a header for the 30-day window"
assert_contains "$out" "older: 45 days, from session-spend" "1. the older rows say how old they are and where they come from"
assert_contains "$out" "sessions (transcripts): 1, 1h open, 1,350 tokens" "1. the 7-day session sums come from the transcript's usage entries"
assert_contains "$out" "    by model: claude-opus-5-5 1,350" "1. the 7-day window lists tokens per model"
assert_contains "$out" "sessions (transcripts): 2, 1h open, 1,450 tokens" "1. the 30-day sums add the second session"
assert_contains "$out" "    by model: claude-opus-5-5 1,350, m-unpriced 100" "1. the 30-day per-model line is largest first"
assert_contains "$out" "tickets (ticket-history): 7 rows, 33,000 tokens, 80 min worker, 30 min CI wait" "1. the 7-day ticket sums (a row with no PR times adds no CI wait)"
assert_contains "$out" "tickets (ticket-history): 8 rows, 36,000 tokens, 85 min worker, 30 min CI wait" "1. the 30-day ticket sums leave out the 40-day-old row"
assert_contains "$out" "sessions (session-spend): 1, 2h open, 500 tokens" "1. the older session figures, a stored costUsd ignored"
assert_eq "$(printf '%s' "$out" | grep -c '\$')" "0" "1. no dollar figure anywhere in the full output"

top="$(printf '%s\n' "$out" | sed -n '/^most expensive/,/^$/p' | grep -c '^  #')"
assert_eq "$top" "5" "2. exactly five tickets are listed"
assert_eq "$(printf '%s\n' "$out" | sed -n '/^most expensive/,/^$/p' | grep '^  #' | sed -n '1p' | cut -c1-34)" "  #5: 8,000 tokens, 10 min elapsed" "2. the list is ordered by tokens and a ticket's last row stands for it"
assert_eq "$(printf '%s\n' "$out" | sed -n '/^most expensive/,/^$/p' | grep -c '#4:')" "0" "2. a ticket outside the 30 days is never listed"
assert_eq "$(printf '%s\n' "$out" | sed -n '/^most expensive/,/^$/p' | grep -c '#3:')" "0" "2. the sixth ticket by tokens is not listed"

assert_contains "$out" "#2: 10 / 40 min = 25%" "3. CI wait share prints its inputs per ticket"
assert_contains "$out" "mean over 2 tickets: 30 / 70 min = 43%" "3. the mean prints numerator and denominator"
assert_contains "$out" "all: 1.1 (8 attempts / 7 tickets)" "3. retry rate overall with counts"
assert_contains "$out" "repo beta: 1.3 (5 / 4)" "3. retry rate per repo with counts"
assert_contains "$out" "model m1: 1.1 (8 / 7)" "3. retry rate per model with counts"

assert_eq "$(spend --ticket-line 2)" "#2 cost: 5,000 tokens, 40 min worker, 10 min CI wait, 0 retries" "4. the ticket line"
assert_eq "$(spend --ticket-line 5)" "#5 cost: 8,000 tokens, 10 min worker, 1 retries" "4. a ticket with no PR times has no CI clause, and a retry is counted"
assert_eq "$(spend --ticket-line 6)" "" "4. a ticket whose row has no elapsedMs has no line"
assert_eq "$(spend --ticket-line 99)" "" "4. an unknown ticket has no line"
assert_contains "$(spend --ticket 2)" "tokens: 5000" "4. --ticket prints the row's fields"

# session lines
printf '{"ts":%s,"sessionId":"s1","startTs":%s,"source":"usage-summed","durationKind":"span","durationMs":5400000,"tokens":{"total":4000000},"models":{"m-small":{"total":1000000},"m-big":{"total":3000000}},"dTokens":1500,"dDurationMs":600000}\n' "$NOW" "$((NOW - 3600))" >> "$W/governor/session-spend.jsonl"
printf '{"ts":%s,"sessionId":"s2","startTs":%s,"source":"usage-summed","costUsd":null,"costSource":null,"durationMs":null,"tokens":{"total":1234567},"dTokens":null,"dCostUSD":null,"dDurationMs":null}\n' "$NOW" "$((NOW - 3600))" >> "$W/governor/session-spend.jsonl"
printf '{"ts":%s,"sessionId":"s3","startTs":%s,"source":"cost-state","durationKind":"wall","costUsd":2.0,"costSource":"reported","durationMs":5400000,"tokens":{"total":4000000},"models":{"m-a":{"total":1,"costUsd":1.0}},"dTokens":10,"dCostUSD":0.5,"dDurationMs":600000}\n' "$NOW" "$((NOW - 3600))" >> "$W/governor/session-spend.jsonl"
assert_eq "$(spend --session-line s1)" 'This session: 4,000,000 tokens (m-big 3,000,000, m-small 1,000,000), 1.5h open (delta since last stop +1,500 tokens, +10m)' "4. the session line lists two models largest first, with a delta and no ticket resolved since it began"
assert_eq "$(spend --session-line s2)" "This session: 1,234,567 tokens" "4. the first Stop of a session has no delta clause"
assert_eq "$(spend --session-line s3)" 'This session: 4,000,000 tokens, 1.5h open (delta since last stop +10 tokens, +10m)' "4. a row written with a cost prints tokens only, one model prints no parenthetical, and its stored dollar fields are ignored"
row 9 0 resolved 10 60000 null alpha | jq -c --argjson ts "$((NOW - 60))" '.ts = $ts' >> "$HIST"
assert_eq "$(spend --session-line s1)" 'This session: 4,000,000 tokens (m-big 3,000,000, m-small 1,000,000), 1.5h open (delta since last stop +1,500 tokens, +10m); tickets resolved here: 1' "4. a ticket resolved since the session began is counted"
assert_eq "$(spend --session-line nosuch)" "" "4. an unknown session has no line"

assert_eq "$(spend --json | jq -r '.windows | length')" "2" "5. --json is one object with the two windows"
: > "$HIST"; rm -f "$W/governor/session-spend.jsonl"
out="$(spend)"
assert_contains "$out" "sessions (transcripts): 1, 1h open, 1,350 tokens" "5. an empty history still prints the session figures"
assert_contains "$out" "no resolved ticket" "5. an empty history has no retry inputs"
assert_contains "$out" "no ticket with both its PR times and elapsed time" "5. an empty history has no CI wait inputs"
assert_eq "$(printf '%s\n' "$out" | grep -ciE 'too much|over budget|excessive|warning|high spend')" "0" "6. no judgment word is printed"
# ── 8. rows with a mode ──
mrow() { row "$1" 1 "$2" "$3" "$4" "$5" alpha | jq -c --arg m "$6" --argjson so "$7" '.mode = $m | .spendOf = $so | if .tokens.total == null then .tokens = null else . end'; }
{ mrow 20 failed 1000 600000 null worker null
  mrow 20 resolved 500 300000 20 worker null
  mrow 21 resolved null 600000 null worker 20
  mrow 22 resolved null null 30 direct null
  row 23 1 resolved 700 null 40 alpha; } > "$HIST"
out="$(spend)"
assert_contains "$out" "5 rows, 2,200 tokens, 15 min worker, 90 min CI wait, 1 direct (time on the session)" "8. worker minutes leave out direct work and a worker counted elsewhere"
assert_contains "$out" "  #20: 1,500 tokens, 15 min elapsed, 20 min CI wait, 1 retries" "8. a retry adds to the failed attempt"
assert_contains "$out" "  #22: time on the session, 30 min CI wait, 0 retries" "8. a direct row names the session, with its CI wait"
assert_contains "$out" "mean over 1 tickets: 20 / 15 min" "8. the share needs an elapsed time"
assert_eq "$(spend --ticket-line 20)" "#20 cost: 1,500 tokens, 15 min worker, 20 min CI wait, 1 retries" "8. the ticket line adds the attempts"
assert_eq "$(spend --ticket-line 21)" "#21 cost: worker counted on #20, 0 retries" "8. a shared worker is named, not counted again"
assert_eq "$(spend --ticket-line 22)" "#22 cost: time on the session, 30 min CI wait, 0 retries" "8. the direct ticket line"
assert_eq "$(spend --ticket-line 23)" "#23 cost: 700 tokens, 40 min CI wait, 0 retries" "8. CI wait prints without an elapsed time"
assert_contains "$(spend --ticket 21)" "spendOf: 20" "8. --ticket prints spendOf"
# the scaffold lists the npm key (checkable only beside the hub's scaffold.sh)
if [ -f "$DIR/../../../scaffold.sh" ]; then
  assert_contains "$(cat "$DIR/../../../scaffold.sh")" "govern:spend" "7. scaffold.sh lists the govern:spend npm key"
fi
assert_done
