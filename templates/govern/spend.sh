#!/usr/bin/env bash
# govern:spend: what this workspace's sessions and tickets have spent, from the files that already
# hold it. Session figures (hours, tokens, tokens per model) are read from the workspace's own transcripts
# under the Claude project dir for anything within 30 days, so the default answer needs no shiploop
# file; past 30 days they come from governor/session-spend.jsonl. Ticket figures (tokens, worker
# minutes, CI-wait minutes, retries) come from governor/ticket-history.jsonl.
#
# A session's hours run from its first to its last transcript entry, idle time included, summed:
# sessions that ran side by side each count their own hours, so a window's total can exceed its
# length. Tokens are what the transcripts record, per model; no dollar figure is printed.
#
# Output is bounded: two windows of aggregates, the five most expensive tickets by tokens, two
# ratios printed with their inputs. It never prints a per-session row and never says "too much";
# the figures are the reader's to judge. Every aggregate names its window and its source.
#
# Usage:
#   scripts/govern/spend.sh                   # last 7 and last 30 days, then the older rows
#   scripts/govern/spend.sh --ticket <N>      # one ticket's last history row, field by field
#   scripts/govern/spend.sh --json            # the same data as one JSON object
#   scripts/govern/spend.sh --ticket-line <N> # the one line resolve prints for ticket N
#   scripts/govern/spend.sh --session-line [<session-id>]  # the one line Stop prints
#
# A ticket's worker minutes and tokens come from the agents recorded for it. A worker that carried a
# group is counted once, on the first member's row. A ticket the session did itself has no agent: its
# row prints "time on the session" and adds no worker minutes.
#
# CI wait is the time from a ticket's PR being opened to its being merged. Retries are attempts
# beyond the first: the ticket's history rows minus one. Exit 0 always; no data is not an error.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"

command -v jq >/dev/null 2>&1 || { echo "govern:spend needs jq" >&2; exit 0; }

# <days> -> a JSON array, one object per transcript touched within the window:
# {sessionId, mtime, source, durationMs, tokens, models}. Each is read with the
# reader the Stop hook records with, so a session without a spend row still counts.
govern::spend_sessions() { # <days>
  local days="${1:-30}" proj f mt out='[]' body
  proj="$(govern::spend_project_dir)"
  [[ -n "$proj" ]] || { echo '[]'; return 0; }
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    body="$(govern::session_spend_read "$f")"
    [[ "$body" == \{* ]] || continue
    mt="$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)"
    out="$(jq -c --argjson b "$body" --arg id "$(basename "$f" .jsonl)" --argjson mt "${mt:-0}" \
      '. + [{sessionId: $id, mtime: $mt, source: $b.source, durationMs: $b.durationMs,
             tokens: ($b.tokens.total // null), models: ($b.models | with_entries(.value |= .total))}]' <<<"$out")"
  done < <(find "$proj" -maxdepth 1 -name '*.jsonl' -type f -mtime "-$days" 2>/dev/null | sort)
  printf '%s' "$out"
  return 0
}

# -> a JSON array of every row in the ticket history, [] when the file is absent.
govern::spend_history() {
  if [[ -s "${TICKET_HISTORY_FILE:-}" ]]; then
    jq -cs '[ .[] | select(type == "object") ]' "$TICKET_HISTORY_FILE" 2>/dev/null || echo '[]'
  else
    echo '[]'
  fi
  return 0
}

# -> a JSON array: the last session-spend row of each session whose last row is older than 30 days.
govern::spend_older() {
  local f="$GOVERNOR_DIR/session-spend.jsonl"
  if [[ -s "$f" ]]; then
    jq -cs --argjson cut "$(( $(date +%s) - 30 * 86400 ))" \
      '[ .[] | select(type == "object") ] | group_by(.sessionId) | map(last) | map(select(.ts < $cut))' "$f" 2>/dev/null || echo '[]'
  else
    echo '[]'
  fi
  return 0
}

# The whole report as one object.
govern::spend_report() {
  local sessions hist older now
  now="$(date +%s)"
  sessions="$(govern::spend_sessions 30)"
  hist="$(govern::spend_history)"
  older="$(govern::spend_older)"
  jq -nc --argjson now "$now" --argjson s "$sessions" --argjson h "$hist" --argjson o "$older" "$GOVERN_SPEND_JQ"'
    def ep: sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null;
    def ciwait: if (.prCreatedAt | type) == "string" and (.prMergedAt | type) == "string"
                then ((.prMergedAt | ep) as $m | (.prCreatedAt | ep) as $c
                      | if $m != null and $c != null then (($m - $c) * 1000) else null end)
                else null end;
    def sum: map(select(. != null)) | add // 0;
    def sess($days): [ $s[] | select(.mtime >= ($now - $days * 86400)) ]
      | { days: $days, source: "transcripts", sessions: length,
          hours: ((map(.durationMs) | sum) / 3600000), tokens: (map(.tokens) | sum),
          byModel: ([ .[] | (.models // {}) | to_entries[] ] | group_by(.key)
                    | map({key: .[0].key, value: (map(.value) | add)}) | from_entries) };
    def tix($days): [ $h[] | select(.ts >= ($now - $days * 86400)) ]
      | { rows: length, tokens: (map(.tokens.total? // null) | sum),
          workerMin: ((map(select(.mode != "direct" and .spendOf == null) | .elapsedMs) | sum) / 60000),
          direct: (map(select(.mode == "direct")) | length), ciWaitMin: ((map(ciwait) | sum) / 60000) };
    ([ $h[] | select(.ts >= ($now - 30 * 86400)) ] | group_by(.ticket)) as $by
    | ($by | map({ticket: .[0].ticket, last: last, attempts: length, tokens: ticket_tokens, elapsedMs: ticket_elapsed})) as $last
    | ($last | map(select(.last.status == "resolved"))) as $res
    | { generatedAt: $now,
        windows: [ (7, 30) as $d | { window: $d, sessions: sess($d), tickets: tix($d) } ],
        older: (if ($o | length) > 0
                then { source: "session-spend", days: ((($now - ($o | map(.ts) | min)) / 86400) | floor), sessions: ($o | length),
                       hours: (($o | map(.durationMs) | sum) / 3600000),
                       tokens: ($o | map(.tokens.total? // null) | sum) }
                else null end),
        topTickets: ($last | map({ticket, mode: .last.mode, tokens: (.tokens // 0), elapsedMin: (if .elapsedMs == null then null else .elapsedMs / 60000 end),
                                  ciWaitMin: ((.last | ciwait) | if . == null then null else . / 60000 end),
                                  retries: (.attempts - 1),
                                  ciWaitShare: (if (.elapsedMs // 0) > 0 and (.last | ciwait) != null then ((.last | ciwait) / .elapsedMs) else null end)})
                     | sort_by(-.tokens) | .[0:5]),
        ciWaitShare: ([ $last[] | select((.elapsedMs // 0) > 0 and (.last | ciwait) != null) ] as $c
                      | { tickets: ($c | length), ciWaitMin: (($c | map(.last | ciwait) | sum) / 60000),
                          elapsedMin: (($c | map(.elapsedMs) | sum) / 60000),
                          share: (if ($c | map(.elapsedMs) | sum) > 0 then (($c | map(.last | ciwait) | sum) / ($c | map(.elapsedMs) | sum)) else null end) }),
        retryRate: { resolvedTickets: ($res | length), attempts: ($res | map(.attempts) | sum),
                     perRepo: ([ $res[] | . as $t | ($t.last.repos // [])[] | {repo: ., attempts: $t.attempts} ] | group_by(.repo)
                               | map({repo: .[0].repo, tickets: length, attempts: (map(.attempts) | add)})),
                     perModel: ([ $res[] | {model: (.last.model // "unknown"), attempts: .attempts} ] | group_by(.model)
                               | map({model: .[0].model, tickets: length, attempts: (map(.attempts) | add)})) } }'
  return 0
}

# One decimal, thousands separators on integers.
JQ_FMT='def commas: round | tostring | [scan("\\d")] | reverse | [ range(0; length; 3) as $i | (.[$i:$i+3] | reverse | join("")) ] | reverse | join(",");
        def r1: (. * 10 | round / 10);'

govern::spend_print() { # <report-json>
  jq -r "$JQ_FMT"'
    def sline($s): "  sessions (\($s.source)): \($s.sessions), \($s.hours | r1)h open, \($s.tokens | commas) tokens",
                  (if ($s.byModel // {} | length) > 0
                   then "    by model: " + ([ $s.byModel | to_entries[] ] | sort_by(-.value) | map("\(.key) \(.value | commas)") | join(", "))
                   else empty end);
    def tline($t): "  tickets (ticket-history): \($t.rows) rows, \($t.tokens | commas) tokens, \($t.workerMin | r1) min worker, \($t.ciWaitMin | r1) min CI wait"
      + (if $t.direct > 0 then ", \($t.direct) direct (time on the session)" else "" end);
    (.windows[] | "last \(.window) days", sline(.sessions), tline(.tickets)),
    (if .older != null then "older: \(.older.days) days, from \(.older.source)", "  sessions (\(.older.source)): \(.older.sessions), \(.older.hours | r1)h open, \(.older.tokens | commas) tokens" else empty end),
    "",
    "most expensive tickets, last 30 days (by tokens)",
    (if (.topTickets | length) == 0 then "  none" else
      (.topTickets[] | "  #\(.ticket): \(if .mode == "direct" and .tokens == 0 then "" else "\(.tokens | commas) tokens, " end)\(if .elapsedMin != null then "\(.elapsedMin | r1) min elapsed" elif .mode == "direct" then "time on the session" else "n/a min elapsed" end), \(if .ciWaitMin == null then "n/a" else "\(.ciWaitMin | r1)" end) min CI wait, \(.retries) retries") end),
    "",
    "CI wait share (CI wait / elapsed)",
    (.topTickets[] | select(.ciWaitShare != null) | "  #\(.ticket): \(.ciWaitMin | r1) / \(.elapsedMin | r1) min = \((.ciWaitShare * 100) | round)%"),
    (if .ciWaitShare.tickets > 0
     then "  mean over \(.ciWaitShare.tickets) tickets: \(.ciWaitShare.ciWaitMin | r1) / \(.ciWaitShare.elapsedMin | r1) min = \((.ciWaitShare.share * 100) | round)%"
     else "  no ticket with both its PR times and elapsed time" end),
    "",
    "retry rate (attempts per resolved ticket, last 30 days)",
    (if .retryRate.resolvedTickets == 0 then "  no resolved ticket" else
      "  all: \((.retryRate.attempts / .retryRate.resolvedTickets) | r1) (\(.retryRate.attempts) attempts / \(.retryRate.resolvedTickets) tickets)",
      (.retryRate.perRepo[] | "  repo \(.repo): \((.attempts / .tickets) | r1) (\(.attempts) / \(.tickets))"),
      (.retryRate.perModel[] | "  model \(.model): \((.attempts / .tickets) | r1) (\(.attempts) / \(.tickets))") end)' <<<"$1"
  return 0
}

govern::spend_ticket() { # <N>
  local n="${1:-}"
  [[ "$n" =~ ^[0-9]+$ ]] || { echo "usage: spend.sh --ticket <N>" >&2; return 2; }
  govern::spend_history | jq -r --argjson n "$n" "$JQ_FMT"'
    [ .[] | select(.ticket == $n) ] as $r
    | if ($r | length) == 0 then "no history row for #\($n)" else
        ($r | last) as $l
        | "#\($n): \($r | length) attempts, last status \($l.status)",
          (["tokens", "elapsedMs", "turns", "pr", "prCreatedAt", "prMergedAt", "model", "usageSource", "mode", "attempt", "spendOf"][] as $k
           | "  \($k): \(if $k == "tokens" then ($l.tokens.total // null) else $l[$k] end)")
      end'
  return 0
}

case "${1:-}" in
  -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
  --ticket-line) govern::spend_ticket_line "${2:-}"; exit 0 ;;
  --session-line) govern::spend_session_line "${2:-}"; exit 0 ;;
  --ticket) govern::spend_ticket "${2:-}"; exit 0 ;;
  --json) govern::spend_report; exit 0 ;;
  "") govern::spend_print "$(govern::spend_report)"; exit 0 ;;
  *) printf 'unknown argument: %s (try --help)\n' "$1" >&2; exit 2 ;;
esac
