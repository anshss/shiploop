#!/usr/bin/env bash
# SessionStart and UserPromptSubmit hook: print the operator's recorded focus (queue/focus.md) and
# how to rank by it.
#
# A queue holds more valid work than an operator funds at once. Severity measures how bad a defect
# is, not whether it matters to what the operator is building now, so without a record every open
# ticket reads equally urgent and a session's pick falls back to severity or to what it filed
# itself. Off-focus tickets are real and wait until a session hits what they fix. The operator
# states focus once in this file instead of in every session.
#
# The ranking rule travels in this output, not in a workspace's CLAUDE.md: a hand-written
# CLAUDE.md needs no edit, and the rule lives in one place.
#
# What it prints:
#   - queue/focus.md absent: nothing. Deleting the file is the off state.
#   - Area and In play both empty: one line saying none is recorded, then the leanings if there are any.
#   - filled: a header with the set date and age, the fields, the leanings, the rule; at most
#     22 lines. The age is printed so a stale record is visible; nothing acts on it. An In play
#     number that is no longer in queue/tickets.md is marked done.
#   Declined leans are never printed: they matter only when a lean is about to be proposed, and
#   govern:focus shows them then.
#
# When it prints: at every session start, and on a message only when the file changed since this
# session last saw it, so an open session learns of a focus another one wrote. The file's checksum
# is kept in the session's state dir; a session whose first event is a message only stores it.
# Silent for subagents and for automated notification prompts.
#
# An optional first argument names the file: it is printed as at session start, and stdin is not
# read. Never blocks: always exit 0.
set -uo pipefail

MAX_LINES=22
RULE_LINES=3

FILE="${1:-}"
payload=""
if [ -z "$FILE" ]; then
  [ -t 0 ] || payload="$(cat 2>/dev/null || true)"
fi
get() { printf '%s' "$payload" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'; }

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || exit 0
if [ -z "$FILE" ]; then
  # A workspace copy sits in <root>/scripts/; served from the plugin, the runner names the workspace.
  WS="$SELF_ROOT"
  [ -f "$WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || WS="${GOVERN_WS_ROOT:-$WS}"
  FILE="$WS/queue/focus.md"
fi

# ── has this session seen this version of the file? ──────────────────────────────────────────────
changed=0
if [ -n "$payload" ]; then
  [ -z "$(get agent_id)" ] || exit 0
  case "$(get transcript_path)" in */subagents/*) exit 0 ;; esac
  # A background task finishing is not the operator speaking. Left unstored, so the next real
  # message still reports the change.
  case "$payload" in *'<task-notification>'*|*'SYSTEM NOTIFICATION'*) exit 0 ;; esac
  on_message=0
  [ "$(get hook_event_name)" != "UserPromptSubmit" ] || on_message=1
  session_id="$(get session_id)"
  if [ -n "$session_id" ]; then
    # shellcheck source=../lib/session-state.sh
    source "$SELF_ROOT/scripts/lib/session-state.sh" 2>/dev/null \
      || source "$SELF_ROOT/lib/session-state.sh" 2>/dev/null || true
    declare -f session_state_dir >/dev/null 2>&1 \
      || session_state_dir() { printf '%s' "${TMPDIR:-/tmp}/shiploop-$1"; }
    seen_file="$(session_state_dir "$session_id")/focus-seen"
    now_sum="absent"
    [ ! -f "$FILE" ] || now_sum="$(cksum < "$FILE" 2>/dev/null)"
    seen_sum=""
    [ ! -f "$seen_file" ] || seen_sum="$(cat "$seen_file" 2>/dev/null)"
    if [ "$now_sum" != "$seen_sum" ]; then
      mkdir -p "$(dirname "$seen_file")" 2>/dev/null || true
      # A sum that cannot be stored would read as a change on every message.
      printf '%s\n' "$now_sum" 2>/dev/null > "$seen_file" || [ "$on_message" = 0 ] || exit 0
    fi
    if [ "$on_message" = 1 ]; then
      [ -n "$seen_sum" ] && [ "$now_sum" != "$seen_sum" ] || exit 0
      changed=1
    fi
  elif [ "$on_message" = 1 ]; then
    exit 0
  fi
fi
[ -f "$FILE" ] || exit 0

# ── print it ─────────────────────────────────────────────────────────────────────────────────────
tickets_lib="$SELF_ROOT/scripts/govern/lib/tickets.sh"
[ -f "$tickets_lib" ] || tickets_lib="$SELF_ROOT/govern/lib/tickets.sh"
# shellcheck source=../govern/lib/tickets.sh
source "$tickets_lib" 2>/dev/null || exit 0

area="$(govern::focus_section Area "$FILE")"
inplay="$(govern::focus_in_play "$FILE")"
leanings="$(govern::focus_section Leanings "$FILE")"
if [ -n "$leanings" ]; then leanings="Leanings:
$leanings"; fi

# cap <max> <text>: the text, cut to <max> lines with the cut named on the last one.
cap() {
  [ -n "$2" ] || return 0
  awk -v max="$1" '
    { line[NR] = $0 }
    END {
      if (NR <= max) { for (i = 1; i <= NR; i++) print line[i]; exit }
      for (i = 1; i < max; i++) print line[i]
      print "(cut here: the rest is in queue/focus.md)"
    }' <<< "$2"
  return 0
}
was=""
[ "$changed" = 0 ] || was=" changed during this session,"

if [ -z "$area" ] && [ -z "$inplay" ]; then
  printf '── focus:%s none recorded (queue/focus.md). Rank by severity and say so. When the operator states a priority, write it there in the same turn; when their asks keep landing on one area, or dispatch shows an earlier override pointing the same way, propose it. ──\n' "$was"
  cap $((MAX_LINES - 1)) "$leanings"
  exit 0
fi

set_all="$(govern::focus_section Set "$FILE")"
set_date="${set_all%%$'\n'*}"
age=""
if [[ "$set_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  then_s="$(date -j -f '%Y-%m-%d' "$set_date" +%s 2>/dev/null || date -d "$set_date" +%s 2>/dev/null || true)"
  if [ -n "$then_s" ]; then
    age=" ($(( ( $(date +%s) - then_s ) / 86400 )) days ago)"
  fi
fi
[ -n "$set_date" ] || set_date="date not recorded"

printf '── focus,%s set %s%s: queue/focus.md ──\n' "$was" "$set_date" "$age"
# The date is in the header; a line written under it still belongs to the record.
fields=""
case "$set_all" in *$'\n'*) fields="${set_all#*$'\n'}
" ;; esac
out="$(govern::focus_section Out "$FILE")"
[ -z "$area" ] || fields="${fields}Area: $area
"
[ -z "$inplay" ] || fields="${fields}In play: $inplay
"
[ -z "$out" ] || fields="${fields}Out: $out
"
# Leanings get their lines first, so a long Area never pushes them out, and at most ten: six
# one-line leanings always fit, with room for a wrapped one.
room=$((MAX_LINES - 1 - RULE_LINES))
lean_block="$(cap 10 "$leanings")"
if [ -n "$lean_block" ]; then room=$((room - $(printf '%s\n' "$lean_block" | wc -l))); fi
cap "$room" "${fields%$'\n'}"
[ -z "$lean_block" ] || printf '%s\n' "$lean_block"
printf '%s\n' \
  'Rank what you propose by this: In play first, then work in Area, then severity; Leanings settle close calls. Say "off-focus" in replies only, never in a ticket title. An off-focus finding gets enough investigation to file it (title, Where, one Observed line) and is not pitched; a defect an open ticket already covers is named, not refiled.' \
  'When the operator states a priority, rewrite this file with their words in the same turn and say so: replace Set, Area, In play and Out, keep Leanings and Declined.' \
  'When dispatch shows an override from an earlier day pointing the same way as this one, run `npm run govern:focus`; if no leaning or declined lean covers it, propose it in one line and write it only on a yes.'
exit 0
