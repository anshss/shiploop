#!/usr/bin/env bash
# Proves the SessionStart focus digest prints nothing without queue/focus.md, one line for a seeded
# empty record, the header, field lines, leanings and rule for a filled record, and stops at 22
# lines; that a value may sit under its label; that In play numbers gone from the queue read done;
# and that on a message it speaks only when the file changed since the session last saw it.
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
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "22" "an over-cap file stops at 22 lines"
assert_contains "$out" "rewrite this file with their words" "the rule survives the cap"
assert_contains "$out" "cut here" "a cut record says it was cut"

# ── leanings and declined leans ──────────────────────────────────────────────────────────────────
printf 'Set: %s\nArea: b2b\nIn play:\nOut:\nLeanings:\n- [stated 2026-12-23] finding comes first\nDeclined:\n- [2026-12-23] cheap tickets first\n' "$day" > "$T/lean.md"
out="$(bash "$HOOK" "$T/lean.md")"
assert_contains "$out" "- [stated 2026-12-23] finding comes first" "a filled record prints its leanings"
assert_not_contains "$out" "cheap tickets first" "a declined lean is never printed"
assert_contains "$out" "keep Leanings and Declined" "the rule keeps leanings when the focus is replaced"

printf 'Set:\nArea:\nIn play:\nOut:\nLeanings:\n- [stated 2026-12-23] finding comes first\nDeclined:\n- [2026-12-23] cheap tickets first\n' > "$T/leanonly.md"
out="$(bash "$HOOK" "$T/leanonly.md")"
assert_contains "$out" "focus: none recorded" "a record with only leanings still says no focus is recorded"
assert_contains "$out" "finding comes first" "a record with only leanings prints them"
assert_not_contains "$out" "cheap tickets first" "a declined lean stays unprinted with no focus recorded"

{ printf 'Area: a\n'; for i in $(seq 1 40); do printf 'more %s\n' "$i"; done
  printf 'Leanings:\n'; for i in 1 2 3 4 5 6; do printf -- '- [stated 2026-12-0%s] lean %s\n' "$i" "$i"; done; } > "$T/longlean.md"
out="$(bash "$HOOK" "$T/longlean.md")"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "22" "a long record with six leanings stops at 22 lines"
assert_contains "$out" "lean 6" "a long Area does not push the leanings out"

# ── the parser ───────────────────────────────────────────────────────────────────────────────────
printf 'Set:\n2020-01-01\nArea:\nthe signup flow\n  and its emails\nIn play:\nOut:\n' > "$T/under.md"
out="$(bash "$HOOK" "$T/under.md")"
assert_contains "$out" "focus, set 2020-01-01 (" "a date on the line under Set is read"
assert_contains "$out" "Area: the signup flow" "a value on the line under its label is read"
assert_contains "$out" "and its emails" "a continuation line is kept"

mkdir -p "$T/q"
printf '# Tickets\n\n## #12 - open one\n\n**Severity:** Low\n' > "$T/q/tickets.md"
printf 'Area: x\nIn play: #12, #15 and PR #16, 3 in all\n' > "$T/q/focus.md"
assert_contains "$(bash "$HOOK" "$T/q/focus.md")" "In play: #12, #15 (done) and PR #16, 3 in all" "a number gone from the queue is marked done; a PR and a count are not"
printf 'Area: x\nIn play: 12, 15\n' > "$T/q/focus.md"
assert_contains "$(bash "$HOOK" "$T/q/focus.md")" "In play: 12, 15 (done)" "numbers written without # are marked too"

# ── an open session ──────────────────────────────────────────────────────────────────────────────
# A workspace that holds the hook at its installed path, so the payload form finds its own focus file
# from either layout this test runs in.
W="$T/ws"; mkdir -p "$W/queue" "$W/scripts/lib" "$W/scripts/govern/lib"
cp "$HOOK" "$W/scripts/focus-digest.sh"; : > "$W/scripts/lib/workspace.sh"
cp "$DIR/../../lib/session-state.sh" "$W/scripts/lib/"; cp "$DIR/../lib/tickets.sh" "$W/scripts/govern/lib/"
cp "$T/lean.md" "$W/queue/focus.md"
say() { # <event> <session> [extra json fields] -> the hook's output for that payload
  printf '{"hook_event_name":"%s","session_id":"%s","prompt":"hi"%s}' "$1" "$2" "${3:-}" \
    | bash "$W/scripts/focus-digest.sh"
}
assert_contains "$(say SessionStart s1)" "Area: b2b" "a session start prints the record"
assert_eq "$(say UserPromptSubmit s1)" "" "an unchanged file prints nothing on a message"
assert_eq "$(say UserPromptSubmit s2)" "" "a session whose first event is a message only stores the file"
printf 'Set: %s\nArea: billing\nIn play:\nOut:\n' "$day" > "$W/queue/focus.md"
assert_eq "$(say UserPromptSubmit s1 ',"agent_id":"a1"')" "" "a subagent is told nothing"
assert_eq "$(printf '{"hook_event_name":"UserPromptSubmit","session_id":"s1","prompt":"<task-notification>x</task-notification>"}' \
  | bash "$W/scripts/focus-digest.sh")" "" "a background notification prints nothing"
out="$(say UserPromptSubmit s1)"
assert_contains "$out" "Area: billing" "a changed file prints on the next message"
assert_contains "$out" "changed during this session" "the header says it changed"
assert_eq "$(say UserPromptSubmit s1)" "" "a change prints once"
assert_contains "$(say UserPromptSubmit s2)" "Area: billing" "every open session is told"
rm "$W/queue/focus.md"
assert_eq "$(say UserPromptSubmit s1)" "" "a deleted file prints nothing"
printf 'Area: back\n' > "$W/queue/focus.md"
assert_contains "$(say UserPromptSubmit s1)" "Area: back" "a file created during the session prints"

assert_done
