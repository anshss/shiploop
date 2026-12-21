#!/usr/bin/env bash
# SessionStart hook: print the operator's recorded focus (queue/focus.md) and how to rank by it.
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
# Three outputs:
#   - queue/focus.md absent: nothing. Deleting the file is the off state.
#   - present, Area and In play both empty: one line saying none is recorded.
#   - filled: a header with the set date and age, the four field lines, the two-line rule; at most
#     15 lines. The age is printed so a stale record is visible; nothing acts on it.
#
# Reads queue/focus.md only. An optional first argument names the file (tests). Never blocks:
# always exit 0.
set -uo pipefail

MAX_LINES=15

FILE="${1:-}"
if [ -z "$FILE" ]; then
  SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || exit 0
  # A workspace copy sits in <root>/scripts/; served from the plugin, the runner names the workspace.
  [ -f "$SELF_ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || SELF_ROOT="${GOVERN_WS_ROOT:-$SELF_ROOT}"
  FILE="$SELF_ROOT/queue/focus.md"
fi
[ -f "$FILE" ] || exit 0

# The value of a one-line field: text after "<Name>:", trimmed. Empty when absent or blank.
field() {
  awk -v k="$1:" 'index($0, k) == 1 { v = substr($0, length(k) + 1); gsub(/^[ \t]+|[ \t]+$/, "", v); print v; exit }' "$FILE"
}

area="$(field Area)"
inplay="$(field "In play")"

if [ -z "$area" ] && [ -z "$inplay" ]; then
  printf '── focus: none recorded (queue/focus.md). Rank by severity and say so; when the operator names a focus, or their asks keep landing on one area, write it there or propose it. ──\n'
  exit 0
fi

set_date="$(field Set)"
age=""
if [[ "$set_date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  then_s="$(date -j -f '%Y-%m-%d' "$set_date" +%s 2>/dev/null || date -d "$set_date" +%s 2>/dev/null || true)"
  if [ -n "$then_s" ]; then
    age=" ($(( ( $(date +%s) - then_s ) / 86400 )) days ago)"
  fi
fi
[ -n "$set_date" ] || set_date="date not recorded"

printf '── focus, set %s%s: queue/focus.md ──\n' "$set_date" "$age"
# The field block: from the first field line on, continuation lines included, capped so the rule
# below always fits inside MAX_LINES.
awk -v max=$((MAX_LINES - 3)) '
  /^(Set|Area|In play|Out):/ { on = 1 }
  on && n < max { print; n++ }
' "$FILE"
printf '%s\n' \
  'Rank what you propose by this: In play first, then work in Area, then severity; mark the rest off-focus. An off-focus finding gets enough investigation to file it (title, Where, one Observed line) and is not pitched;' \
  'a defect an open ticket already covers is named, not refiled. When the operator states a new focus, rewrite this file with their words and say so.'
exit 0
