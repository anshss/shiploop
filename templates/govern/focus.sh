#!/usr/bin/env bash
# govern:focus: what the operator has said they care about, and what their picks show.
#
# Prints the recorded focus, the leanings and the declined leans (queue/focus.md), every dispatch of
# the last 60 days where the operator chose over the advisor's list, and the last ten dispatches with
# how many open tickets each left behind (governor/picks.jsonl, written by govern:dispatch). It is
# what to read before proposing a leaning: only an override supports one, and a lean already
# recorded or declined is not proposed again. Read only: no model call, no network, no lock.
#
# Usage:
#   scripts/govern/focus.sh                        # everything above
#   scripts/govern/focus.sh --earlier-overrides    # only the override rows from before today
#                                                  # (local days), nothing when there are none
#
# Exit codes: 0 always for a valid call; nothing recorded is not an error.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"
set +e

ONLY_EARLIER=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --earlier-overrides) ONLY_EARLIER=1 ;;
    *) printf 'unknown argument: %s (try --help)\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

FOCUS_FILE="$QUEUE_DIR/focus.md"
PICKS_FILE="$GOVERNOR_DIR/picks.jsonl"

# picks <jq program over the array $rows>: the program's lines. A line that is not a row is skipped.
# Rows store numbers for the tickets passed over, so their titles come from the queue while they are
# still open.
picks() {
  [[ -s "$PICKS_FILE" ]] || return 0
  jq -Rrn --arg today "$(date +%Y-%m-%d)" --arg titles "$(govern::ticket_titles "$TICKETS_FILE")" '
    ($titles | split("\n") | map(split("\t") | select(length > 1) | {key: .[0], value: .[1]}) | from_entries) as $open
    | def cut: if length > 70 then .[0:67] + "..." else . end;
      def day: .at | localtime | strftime("%Y-%m-%d");
      def named: "#\(.n)" + (if (.severity // "") != "" then " (\(.severity))" else "" end) + " \(.title // "" | cut)";
      def passed: "#\(.)" + (($open[tostring] // "") | if . == "" then "" else " \(cut)" end);
      def picked: "  \(day)  " + ([.tickets[]? | named] | join(", "));
      def override: picked + " OVER " + ([.over[]? | passed] | join(", "))
        + (if (.why // "") != "" then ": \"\(.why)\"" else "" end);
      [inputs | (try fromjson catch null) | select(type == "object")
        | .at = (try (.ts | fromdateiso8601) catch null) | select(.at != null)] as $rows
    | [$rows[] | select(.basis == "override" and .at >= (now - 60 * 86400))] as $overrides
    | '"$1" "$PICKS_FILE" 2>/dev/null
  return 0
}

command -v jq >/dev/null 2>&1 || { echo "govern:focus needs jq to read the picks" >&2; PICKS_FILE=""; }

if [[ "$ONLY_EARLIER" -eq 1 ]]; then
  picks '$overrides[] | select(day < $today) | override'
  exit 0
fi

section() { # <heading> <text> <text when empty>
  printf '%s\n' "$1"
  if [[ -n "$2" ]]; then printf '%s\n' "$2" | sed 's/^/  /'; else printf '  %s\n' "$3"; fi
  return 0
}

leanings="$(govern::focus_section Leanings "$FOCUS_FILE")"
focus=""
for label in Set Area "In play" Out; do
  if [[ "$label" == "In play" ]]; then value="$(govern::focus_in_play "$FOCUS_FILE")"
  else value="$(govern::focus_section "$label" "$FOCUS_FILE")"; fi
  [[ -z "$value" ]] || focus="${focus:+$focus
}$label: $value"
done
section "Focus (queue/focus.md):" "$focus" "none recorded"
section "Leanings (six at most):" "$leanings" "none recorded"
section "Declined, not to be proposed again:" "$(govern::focus_section Declined "$FOCUS_FILE")" "none"
overrides="$(picks '$overrides[] | override')"
printf 'Chosen over your list, last 60 days:\n%s\n' "${overrides:-  none recorded}"
recent="$(picks '$rows[-10:][] | picked + " [\(.basis // "basis not given")], \(.left // [] | length) left open"')"
printf 'Last ten picks:\n%s\n' "${recent:-  none recorded}"
printf '%s\n' \
  'A leaning is proposed in one line and written only on a yes: `- [inferred YYYY-MM-DD] <the lean> (picked #N over #M)`, or `- [stated YYYY-MM-DD] <their words>` when they said it. A no goes under Declined. With six already there, propose which one to merge or drop.'
exit 0
