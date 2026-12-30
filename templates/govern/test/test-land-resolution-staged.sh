#!/usr/bin/env bash
# land-resolution.sh commits ONLY the paths it staged: the resolve commit used to be a bare
# `git commit` (no pathspec), which publishes the WHOLE index — an operator's unrelated staged
# work rode in under "resolve #N". The queue foreign-changes guard upstream cannot catch this: it
# inspects tickets.md's own state, and unrelated STAGED files leave tickets.md clean while
# poisoning the index.
# Negative control: the resolve still commits the queue file (and seq), and an empty staging set
# never commits (an empty pathspec would fall back to the whole index).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
BK="$DIR/../land-resolution.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t && git checkout -q -b main )

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #60 — some ticket

**Severity:** Medium

Done when: it is done.

---
TIX
printf 'operator work\n' > "$T/notes-operator.txt"
git -C "$T" add -A
git -C "$T" commit -qm init
SNAPSHOT="$(git -C "$T" rev-parse HEAD)"

# The operator stages an unrelated refactor deletion (tickets.md stays clean).
printf 'delete me later\n' > "$T/staged-refactor.txt"
git -C "$T" add "$T/staged-refactor.txt"

report='{"status":"resolved","pr":{"repo":"alpha","number":7},"newTickets":[],"lessonPatch":null}'
out="$( cd "$T" && printf '%s' "$report" | GOVERN_NO_PUSH=1 bash "$BK" 60 2>&1 )"
code=$?
assert_eq "$code" "0" "the resolve lands (control)"

# The resolve commit carries tickets.md but NOT the operator's staged file.
last_msg="$(git -C "$T" log -1 --name-only --format=%s)"
assert_contains "$last_msg" "resolve #60" "the resolve commit exists"
assert_contains "$last_msg" "queue/tickets.md" "the resolve commit carries the queue file"
if printf '%s' "$last_msg" | grep -q "staged-refactor.txt"; then
  echo "FAIL - the operator's staged file rode in under the resolve commit"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - the operator's staged file is NOT in the resolve commit"
fi

# And it survives the landing: still staged, never committed away or discarded.
status="$(git -C "$T" status --porcelain)"
assert_contains "$status" "A  staged-refactor.txt" "the operator's staged work is still staged after the resolve"

# ── a landing against a real origin ──────────────────────────────────────────────────────────────
P="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T" "$P"' EXIT
R="$P/ws"; mk_ws_stub "$R"; mkdir -p "$R/queue" "$R/governor"
git init -q --bare "$P/origin.git"
git -C "$R" init -q; git -C "$R" symbolic-ref HEAD refs/heads/main
git -C "$R" config user.email t@t; git -C "$R" config user.name t
mkdir -p "$R/.git/hooks"; git -C "$R" config core.hooksPath "$R/.git/hooks"
{ printf '# Tickets\n'
  for n in 1 2 3 4 5 6; do
    printf '\n## #%s — ticket %s\n\n**Severity:** Medium\n**Where:** alpha/x%s.sh\n**Done when:** the first thing holds; the second thing holds.\n**Pre-approvals:** none\n\n---\n' "$n" "$n" "$n"
  done; } > "$R/queue/tickets.md"
printf '6\n' > "$R/governor/.ticket-seq"
git -C "$R" add -A; git -C "$R" commit -qm init
git -C "$R" remote add origin "$P/origin.git"; git -C "$R" push -q origin main
Q="$R/queue/tickets.md"
land() { OUT="$(printf '%s' "$REPORT" | GOVERN_WS_ROOT="$R" GOVERN_NO_PUSH=0 bash "$BK" "$@" 2>&1)"; RC=$?; }
origin_main() { git -C "$P/origin.git" rev-parse main; }
block() { awk -v n="$1" '/^## #/ { g = ($2 == "#" n) } g { print }' "$Q"; }
URL="https://github.com/acme/alpha/pull/7"
rep() { jq -cn --arg u "$URL" --argjson x "$1" '{status:"resolved",prs:[{repo:"alpha",number:7,url:$u}],newTickets:[]} + $x'; }

# A branch: refused before any edit.
git -C "$R" checkout -q -b feature; om="$(origin_main)"; q="$(cat "$Q")"
REPORT="$(rep '{}')"; land 1
assert_eq "$RC" "18" "on a branch: exit 18"
assert_not_contains "$OUT" "bookkept" "on a branch: no success line"
assert_eq "$(cat "$Q")" "$q" "on a branch: the queue is untouched"
assert_eq "$(origin_main)" "$om" "on a branch: origin/main did not move"
git -C "$R" checkout -q main

# A commit git refuses.
printf '#!/bin/sh\necho "HOOK SAYS NO" >&2\nexit 1\n' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
land 1
assert_eq "$RC" "19" "a failing pre-commit hook: exit 19"
assert_contains "$OUT" "HOOK SAYS NO" "...with git's message"
assert_contains "$OUT" "NOT booked: the edit is in $Q" "...naming the file to fix or restore"
assert_not_contains "$OUT" "bookkept" "...and no success line"
rm "$R/.git/hooks/pre-commit"
git -C "$R" restore --staged --worktree -- queue/tickets.md

# newTickets are checked before the block goes.
q="$(cat "$Q")"; h="$(git -C "$R" rev-parse HEAD)"
for bad in '[{"severity":"Low","body":"no title"}]' '["fine", 7]' '[{"title":["x"]}]' '[" "]' '{"title":"not a list"}'; do
  REPORT="$(rep "{\"newTickets\":$bad}")"; land 1
  assert_eq "$RC" "9" "newTickets $bad: exit 9"
  assert_eq "$(cat "$Q")" "$q" "...and the queue is untouched"
done
assert_eq "$(git -C "$R" rev-parse HEAD)" "$h" "a refused report commits nothing"
assert_eq "$(cat "$R/governor/.ticket-seq")" "6" "...and spends no number"
REPORT="$(rep '{"newTickets":["follow up", {"title":"a full one","severity":"Low","body":"its body"}]}')"; land 1
assert_eq "$RC" "0" "a bare string in newTickets lands ($OUT)"
assert_not_contains "$(cat "$Q")" "## #1 " "...the block is gone"
assert_eq "$(block 7 | sed -n '1p;3p;5p')" "## #7 — follow up
**Severity:** Medium
follow up" "...the string is the title and the body"
assert_contains "$(block 8)" "its body" "...and the entry after it is filed too"
assert_eq "$(find "$R/queue" -name '.tickets-landing*')" "" "no work file is left behind"

# --new-tickets-only
REPORT="$(rep '{"newTickets":["found on the way"]}')"; land --new-tickets-only
assert_eq "$RC" "0" "--new-tickets-only without a number lands ($OUT)"
assert_contains "$(block 9)" "found on the way" "...files the ticket"
assert_contains "$(git -C "$P/origin.git" show main:queue/tickets.md)" "found on the way" "...publishes it"
land 2 --new-tickets-only
assert_eq "$RC" "0" "--new-tickets-only takes a number too"
assert_contains "$(block 2)" "the first thing holds; the second" "...and leaves that ticket's block alone"
h="$(git -C "$R" rev-parse HEAD)"; REPORT="$(rep '{}')"; land 2 --new-tickets-only
assert_eq "$RC $(git -C "$R" rev-parse HEAD)" "0 $h" "--new-tickets-only with nothing to file does nothing"

# --keep-unmet: one clause, then two, then none.
W1='{"doneWhen":[{"clause":"the first thing holds","verdict":"met"},{"clause":"the second thing holds","verdict":"not met"},{"clause":"cut a release","verdict":"not applicable"}]}'
REPORT="$(rep "$W1")"; land 2 --keep-unmet
assert_eq "$RC" "0" "--keep-unmet lands ($OUT)"
assert_eq "$(block 2 | sed '/^$/d')" "## #2 — ticket 2
**Severity:** Medium
**Where:** alpha/x2.sh
**Done when:** the second thing holds
**Landed:** $URL, $(date +%F); the clauses above remain
**Pre-approvals:** none
---" "the block keeps only the unmet clause, then the Landed line, and its other fields"
assert_contains "$OUT" "block kept with 1 unmet clause(s)" "...and the summary says so"
assert_not_contains "$(git -C "$R" log -1 --format=%s)" "resolve #2" "...under a commit that does not call it resolved"
assert_eq "$(git -C "$R" status --porcelain)" "" "...with nothing left uncommitted"
REPORT="$(rep '{"doneWhen":[{"clause":"- **Where:** is\n  read","verdict":"not met"},{"clause":"`b` holds","verdict":"Not Met"}]}')"; land 3 --keep-unmet
assert_eq "$RC" "0" "two unmet clauses land ($OUT)"
assert_contains "$(block 3)" "- Where: is read
- \`b\` holds

**Landed:**" "...as a list, a clause that looks like a field included"
assert_contains "$(block 3)" "**Where:** alpha/x3.sh" "...the real field untouched"
REPORT="$(rep '{"doneWhen":[{"clause":"a","verdict":"met"},{"clause":"b","verdict":"not applicable"}]}')"; land 4 --keep-unmet
assert_eq "$(block 4)" "" "nothing unmet: the block is deleted, 'not applicable' does not hold it"

# In a group a clause belongs to the ticket it names, else to the primary.
G='{"tickets":[{"ticket":5,"status":"resolved"},{"ticket":6,"status":"resolved"}],"doneWhen":[{"clause":"primary clause","verdict":"not met"},{"clause":"six clause","verdict":"not met","ticket":6}]}'
REPORT="$(rep "$G")"; land 5 --keep-unmet; land 6 --keep-unmet
assert_contains "$(block 5)" "**Done when:** primary clause" "group: an entry with no ticket holds the primary"
assert_contains "$(block 6)" "**Done when:** six clause" "group: a named entry holds its own ticket"
REPORT="$(rep "$W1")"; land 5
assert_eq "$(block 5)" "" "without --keep-unmet the block is deleted whatever the grades"

assert_done
