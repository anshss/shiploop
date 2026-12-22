#!/usr/bin/env bash
# Stop hook: append one row per Stop to governor/session-spend.jsonl, the session's running totals
# and what changed since this session's previous Stop.
#
# The transcript is the primary record of what a session spent; this file exists for the two things
# it cannot give: the delta since the last Stop, and rows that outlive a machine that prunes its
# transcripts. The totals come from govern::session_spend_read (message.usage summed per model
# across the session and its subagent transcripts). The row carries:
#   ts, sessionId, source, durationKind, durationMs, startTs, tokens, models, dTokens, dDurationMs
# where the d* fields are the difference from the last row of the same sessionId, null on a
# session's first Stop, when the previous row has another shape (a different source or
# durationKind, as rows written by an earlier version do), or when either side lacks the figure.
#
# The hook prints nothing. Claude Code answers any added context at Stop with a new model turn,
# which re-sends the whole conversation, so a Stop line would cost a full turn on every stop. The
# session's line is `npm run govern:spend -- --session-line`, read when wanted.
# SHIPLOOP_SPEND_AWARENESS=0 writes no row.
#
# Numbers only, never blocks: an absent or malformed transcript, a missing payload field, or
# GOVERN_SESSION_SPEND=0 exits 0 and writes nothing.
set -uo pipefail

[ "${GOVERN_SESSION_SPEND:-1}" = "1" ] || exit 0
[ "${SHIPLOOP_SPEND_AWARENESS:-1}" != "0" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload="$(cat 2>/dev/null || true)"
case "$payload" in *'"hook_event_name"'*) ;; *) exit 0 ;; esac
[ "$(printf '%s' "$payload" | jq -r '.hook_event_name // ""' 2>/dev/null || true)" = "Stop" ] || exit 0
session_id="$(printf '%s' "$payload" | jq -r '.session_id // ""' 2>/dev/null || true)"
transcript_path="$(printf '%s' "$payload" | jq -r '.transcript_path // ""' 2>/dev/null || true)"
case "$session_id" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
[ -s "$transcript_path" ] || exit 0

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
common="$SELF_ROOT/scripts/govern/lib/common.sh"
[ -f "$common" ] || common="$SELF_ROOT/govern/lib/common.sh"
[ -f "$common" ] || exit 0

(
  export GOVERN_WS_ROOT="$HOOK_WS"
  # shellcheck source=/dev/null
  source "$common" 2>/dev/null || exit 0
  set +e
  body="$(govern::session_spend_read "$transcript_path")"
  [[ "$body" == \{* ]] || exit 0
  file="$HOOK_WS/governor/session-spend.jsonl"
  mkdir -p "$(dirname "$file")" 2>/dev/null || exit 0
  prev=""
  [[ -s "$file" ]] && prev="$(jq -c --arg s "$session_id" 'select(.sessionId == $s)' "$file" 2>/dev/null | tail -1)"
  [[ -n "$prev" ]] || prev='null'
  row="$(jq -nc --argjson b "$body" --argjson p "$prev" --arg sid "$session_id" --argjson ts "$(date +%s)" '
    def dlt($a; $b): if ($a | type) == "number" and ($b | type) == "number" then $a - $b else null end;
    (if $p == null or $p.source != $b.source or $p.durationKind != $b.durationKind then null else $p end) as $base
    | {ts: $ts, sessionId: $sid} + $b
    + {dTokens: (if $base == null then null else dlt($b.tokens.total; $base.tokens.total) end),
       dDurationMs: (if $base == null then null else dlt($b.durationMs; $base.durationMs) end)}' 2>/dev/null)"
  [[ "$row" == \{* ]] || exit 0
  printf '%s\n' "$row" >> "$file" 2>/dev/null || exit 0
)
exit 0
