#!/usr/bin/env bash
# Proves the SessionStart focus digest prints nothing without queue/focus.md, one line for a seeded
# empty record, the header, field lines and rule for a filled record, and stops at 15 lines.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

HUB="$(cd "$DIR/../../.." && pwd)"
HOOK=""
for c in "$HUB/templates/hooks/focus-digest.sh" "$DIR/../../focus-digest.sh"; do
  [ -f "$c" ] && { HOOK="$c"; break; }
done
[ -n "$HOOK" ] || { echo "SKIP: focus-digest.sh not present"; exit 77; }
SEED="$HUB/templates/seed/focus.md"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

assert_eq "$(bash "$HOOK" "$T/absent.md" | wc -c | tr -d ' ')" "0" "an absent focus file prints nothing"

if [ -f "$SEED" ]; then
  out="$(bash "$HOOK" "$SEED")"
  assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1" "the seeded file prints exactly one line"
  assert_contains "$out" "focus: none recorded" "the seeded file prints the none-recorded line"
fi

printf 'header\n\nSet:\nArea:\nIn play:\nOut: not this\n' > "$T/empty.md"
out="$(bash "$HOOK" "$T/empty.md")"
assert_contains "$out" "focus: none recorded" "a file with Area and In play empty prints the none-recorded line"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1" "the none-recorded output is one line"

day="$(date -u +%Y-%m-%d)"
printf 'header\n\nSet: %s\nArea: b2b clients\nIn play: 12, 15\nOut: polish\n' "$day" > "$T/filled.md"
out="$(bash "$HOOK" "$T/filled.md")"
assert_contains "$out" "focus, set $day (0 days ago): queue/focus.md" "filled record prints the header with the age"
assert_contains "$out" "Area: b2b clients" "filled record prints the Area line"
assert_contains "$out" "In play: 12, 15" "filled record prints the In play line"
assert_contains "$out" "Out: polish" "filled record prints the Out line"
assert_contains "$out" "In play first, then work in Area, then severity" "filled record prints the rule"
assert_not_contains "$out" "header" "the file's own header text is not printed"

printf 'Set: 2020-01-01\nArea: x\nIn play:\nOut:\n' > "$T/old.md"
assert_contains "$(bash "$HOOK" "$T/old.md")" "focus, set 2020-01-01 (" "an old date prints its age"

{ printf 'Set: %s\nArea: a\n' "$day"; for i in $(seq 1 40); do printf 'continuation %s\n' "$i"; done; printf 'In play: 1\nOut: z\n'; } > "$T/long.md"
out="$(bash "$HOOK" "$T/long.md")"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "15" "an over-cap file stops at 15 lines"
assert_contains "$out" "rewrite this file with their words" "the rule survives the cap"

assert_done
