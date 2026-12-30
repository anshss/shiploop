#!/usr/bin/env bash
# govern:focus (govern/focus.sh): what the operator said matters, and what their picks show.
#
#   1. with nothing recorded it says so and exits 0.
#   2. it prints the focus, the leanings and the declined leans, and replacing the focus fields leaves
#      the other two as they were.
#   3. it prints every override of the last 60 days and no older one, with the title of a passed-over
#      ticket while that ticket is open.
#   4. it prints the last ten picks with how many tickets each left, and skips a damaged line.
#   5. --earlier-overrides prints only override rows from before today.
#   6. it writes nothing.
#   7. an unknown argument is refused, and the scaffold lists the npm key.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

FS="$DIR/../focus.sh"
[[ -f "$FS" ]] || { echo "SKIP: focus.sh not found"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor"
printf '# Tickets\n\n## #21 — still open\n\n**Severity:** Low\n' > "$T/queue/tickets.md"
run_fs() { ( cd "$T" && GOVERN_WS_ROOT="$T" bash "$FS" "$@" ) 2>&1; }

out="$(run_fs)"; rc=$?
assert_eq "$rc" "0" "1. nothing recorded is not an error"
assert_contains "$out" "none recorded" "1. it says nothing is recorded"

focus_file() { # <area>
  printf 'Set: 2026-12-23\nArea: %s\nIn play: #20 #21\nOut: polish\nLeanings:\n- [stated 2026-12-23] finding comes first\nDeclined:\n- [2026-12-23] cheap tickets first\n' "$1" > "$T/queue/focus.md"
}
focus_file "signup"
out="$(run_fs)"
assert_contains "$out" "Area: signup" "2. the focus is printed"
assert_contains "$out" "In play: #20 (done) #21" "2. a landed In play number is marked done"
assert_contains "$out" "finding comes first" "2. the leanings are printed"
assert_contains "$out" "cheap tickets first" "2. the declined leans are printed"
focus_file "billing"
out="$(run_fs)"
assert_contains "$out" "Area: billing" "2. a new focus is printed"
assert_contains "$out" "finding comes first" "2. the leanings outlive the old focus"

row() { # <days ago> <n> <basis json> <over json>
  local at=$(( $(date +%s) - $1 * 86400 ))
  jq -cn --argjson at "$at" --argjson n "$2" --argjson b "$3" --argjson o "$4" \
    '{ts: ($at | todateiso8601), tickets: [{n: $n, title: "pick \($n)", severity: "High"}], left: [21, 22], basis: $b, over: $o, why: null}'
}
{
  row 70 1 '"override"' '[2]'
  row 50 3 '"override"' '[21]'
  echo '{"broken'
  for i in 4 5 6 7 8 9 10 11 12; do row 20 "$i" null '[]'; done
  row 5 13 '"suggested"' '[]'
  row 0 14 '"override"' '[22]'
} > "$T/governor/picks.jsonl"
before="$(cksum < "$T/governor/picks.jsonl")$(cksum < "$T/queue/focus.md")$(find "$T/governor" "$T/queue" | sort)"
out="$(run_fs)"
assert_contains "$out" "#3 (High) pick 3 OVER #21 still open" "3. an override prints with the title of the ticket passed over"
assert_contains "$out" "#14 (High) pick 14 OVER #22" "3. today's override is printed"
assert_not_contains "$out" "pick 1 OVER" "3. an override older than 60 days is not"
recent="$(printf '%s\n' "$out" | awk '/^Last ten picks/ { on = 1; next } on && /left open/')"
assert_eq "$(printf '%s\n' "$recent" | wc -l | tr -d ' ')" "10" "4. ten picks are listed, the damaged line skipped"
assert_contains "$recent" "pick 14 [override], 2 left open" "4. a pick shows its basis and what it left"
assert_contains "$recent" "pick 12 [basis not given]" "4. a pick with no basis says so"

out="$(run_fs --earlier-overrides)"
assert_contains "$out" "pick 3 OVER" "5. an earlier day's override is printed"
assert_not_contains "$out" "pick 14" "5. today's is not"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1" "5. nothing else is printed"

assert_eq "$(cksum < "$T/governor/picks.jsonl")$(cksum < "$T/queue/focus.md")$(find "$T/governor" "$T/queue" | sort)" "$before" "6. it writes nothing"

run_fs --nope >/dev/null; rc=$?
assert_eq "$rc" "2" "7. an unknown argument is refused"
if [[ -f "$DIR/../../../scaffold.sh" ]]; then
  assert_contains "$(cat "$DIR/../../../scaffold.sh")" "govern:focus" "7. scaffold.sh lists the govern:focus npm key"
fi

assert_done
