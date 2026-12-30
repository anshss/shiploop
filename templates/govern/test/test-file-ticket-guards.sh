#!/usr/bin/env bash
# file-ticket.sh filing guards, ported onto the 1.20.7 numbering + queue guard:
#   1. NOTHING exits silently: an ERR trap names the failing line, and the EXIT trap reports any
#      exit that appended nothing ("EXITED WITHOUT FILING"), forcing it non-zero.
#   2. Outcome assertion: the append only counts as filed once the heading is READ BACK from disk.
#   3. The emitter owns `**Severity:**`: a copy the caller put in the body is stripped (marker
#      only — any rationale survives as prose), so a block never carries two fields.
#   4. Duplicate scan reaches the parked file and the git ledger (previously-filed), not just the
#      live queue.
# Negative controls: a body with no Severity field is untouched, a clean-title filing carries no
# duplicate marker, and numbering stays collision-safe.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e   # assert.sh arms -e; the git-ledger fixture and rc-expecting runs below need it off
FILE_TICKET="$DIR/../file-ticket.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" 2>/dev/null || true
mkdir -p "$T/governor"

printf '# Tickets\n' > "$T/queue/tickets.md"

block_of() { # <N> <file> — the ticket block, tolerant boundaries (same shape govern::ticket_block)
  awk -v n="$1" '
    /^##[[:space:]]+#[0-9]+/ { if ($0 ~ ("^##[[:space:]]+#" n "([^0-9]|$)")) { grab=1 } else if (grab) exit }
    grab { print }
  ' "$2"
}

# 1. Severity strip: a body carrying its own field ends up with exactly ONE Severity line (the
#    emitter's), and the rationale survives as prose.
n1="$(printf 'Where: x\n**Severity:** High — a caller restated it in the body\nObserved: y\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "severity strip case" Medium)"
blk="$(block_of "$n1" "$T/queue/tickets.md")"
assert_contains "$blk" "**Severity:** Medium" "the emitter's own Severity field is present"
sev_count="$(printf '%s\n' "$blk" | grep -cE '^[[:space:]]*(-[[:space:]]+)?\*\*Severity' || true)"
assert_eq "$sev_count" "1" "exactly ONE Severity field survives the strip (was 2 before)"
assert_contains "$blk" "a caller restated it in the body" "the rationale is kept as prose"
assert_not_contains "$blk" "**Severity:** High" "the duplicate marker itself is gone"

# 2. Negative control: a body with NO Severity field is untouched, and no strip log fires.
stderr2="$(printf 'Where: x\nObserved: plain body with no field\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "no-field control case" Low 2>&1 >/dev/null)"
if printf '%s' "$stderr2" | grep -q "marker is stripped"; then
  echo "FAIL - strip log fired on a body with no Severity field"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - no strip log on a clean body"
fi

# 3. Nothing exits silently: a failing run reports EXITED WITHOUT FILING and never exits 0.
err="$(printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" 2>&1 >/dev/null || true)"
assert_contains "$err" "EXITED WITHOUT FILING" "an exit that appended nothing names itself"
assert_contains "$err" "Do NOT record a ticket number" "the no-number warning is present"
rc4=0
printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" >/dev/null 2>/dev/null || rc4=$?
if [[ "$rc4" -eq 0 ]]; then
  echo "FAIL - a no-op filing exited 0"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - a no-op filing never exits 0 (got rc $rc4)"
fi

# 4. Read-back verification: each filed number IS on disk exactly once.
assert_eq "$(grep -cE "^## #$n1[[:space:]]" "$T/queue/tickets.md")" "1" "the filed heading reads back exactly once"

# 5. Duplicate scan over the LIVE queue file (existing behavior, kept as a control).
n5="$(printf 'Where: x\nObserved: the release wrapper is stuck again\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "severity strip case again" Low 2>"$T/err5")"
assert_contains "$(cat "$T/err5")" "possible duplicate of #$n1" "a live-queue title overlap still flags (control)"
assert_not_contains "$(block_of "$n5" "$T/queue/tickets.md")" "possible duplicate" "the advisory goes to the filer, not into the ticket"

# 6. Ledger duplicate scan: a git history holding `docs(tickets): file #900 — <title>` flags a
#    similarly-titled new ticket as `previously-filed #900`, even though the block is deleted.
L="$(mktemp -d)"
mk_ws_stub "$L"
( cd "$L" && git init -q && git config user.email t@t && git config user.name t && git checkout -q -b main )
mkdir -p "$L/queue"
printf '# Tickets\n' > "$L/queue/tickets.md"
git -C "$L" add -A && git -C "$L" commit -qm init
printf '\n## #900 — publish failed on v0.5.3 wrapper stuck\n\n**Severity:** High\nbody\n---\n' >> "$L/queue/tickets.md"
git -C "$L" add -A && git -C "$L" commit -qm "docs(tickets): file #900 — publish failed on v0.5.3 wrapper stuck"
printf '# Tickets\n' > "$L/queue/tickets.md"
git -C "$L" add -A && git -C "$L" commit -qm "docs(tickets): resolve #900 (none)"
led_out="$(printf 'Where: x\nObserved: the release wrapper is stuck again\nDone when: z\n' \
  | GOVERN_WS_ROOT="$L" bash "$FILE_TICKET" "publish failed on v0.5.4 wrapper stuck" Low 2>&1)"
assert_contains "$led_out" "previously-filed #900" "a deleted ticket's ledger commit still flags a duplicate"
assert_contains "$led_out" "possible duplicate of previously-filed #900" "the filer's advisory names the ledger hit"
assert_not_contains "$(cat "$L/queue/tickets.md")" "possible duplicate" "the ledger advisory is not written into the queue"

# 7. Negative control: an unrelated title over the same ledger files with NO marker.
unrelated="$(printf 'Where: x\nObserved: totally different area\nDone when: z\n' \
  | GOVERN_WS_ROOT="$L" bash "$FILE_TICKET" "unrelated layout regression in a panel" Low 2>&1)"
assert_not_contains "$unrelated" "possible duplicate" "an unrelated title files clean over the same ledger"

# 8. A bullet-prefixed field marker is a field as written: the body is stored unchanged (no
#    de-bulleting) and govern::ticket_proposal reads `* **Proposed solution:**` back, because every
#    reader goes through the one field rule in lib/tickets.sh. Prose bullets stay bullets.
source "$DIR/../lib/common.sh"
n8="$(printf '%s\n' \
  '- Where: x' \
  '* **Proposed solution:** Read the bulleted marker as a field.' \
  '- **a bold list item with no colon stays** a list item' \
  | GOVERN_WS_ROOT="$L" bash "$FILE_TICKET" "bullet-prefixed field markers read as fields" Low 2>"$T/err8")"
blk8="$(block_of "$n8" "$L/queue/tickets.md")"
assert_contains "$blk8" "* **Proposed solution:** Read the bulleted marker as a field." "the bulleted marker is stored as written"
assert_not_contains "$blk8" "(advisor: fill in before dispatch" "the bulleted proposal counts as the body's own (no placeholder beside it)"
assert_not_contains "$(cat "$T/err8")" "de-bullet" "nothing is de-bulleted"
plain_item="$(printf '%s\n' "$blk8" | grep -cE '^- \*\*a bold list item with no colon stays\*\* a list item' || true)"
assert_eq "$plain_item" "1" "a bold list item without the colon placement stays a list item"
prose_bullet="$(printf '%s\n' "$blk8" | grep -cE '^- Where: x' || true)"
assert_eq "$prose_bullet" "1" "a plain prose bullet stays a bullet"
prop8="$(govern::ticket_proposal "$n8" "$L/queue/tickets.md")"
assert_contains "$prop8" "Read the bulleted marker as a field." "the bulleted proposal reads back through govern::ticket_proposal"
sev8="$(printf '%s\n' "$blk8" | grep -cE '^[[:space:]]*(-[[:space:]]+)?\*\*Severity' || true)"
assert_eq "$sev8" "1" "exactly one Severity field survives (the emitter's)"

# 8b. A bold label on a PROSE bullet is content, not a field: it is outside the field vocabulary,
#     so it never ends the field above it, and an evidence list inside a proposal stays part of it.
n8b="$(printf '%s\n' \
  '**Proposed solution:** Narrow the check.' \
  '- **Live sitemap:** 2242 entries, none null.' \
  '- **Spend hazard:** a create is not free.' \
  '**Precision:** stated' \
  | GOVERN_WS_ROOT="$L" bash "$FILE_TICKET" "prose bold-label bullets stay bullets" Low)"
blk8b="$(block_of "$n8b" "$L/queue/tickets.md")"
prose8b="$(grep -cE '^- \*\*(Live sitemap|Spend hazard):\*\*' <<<"$blk8b" || true)"
assert_eq "$prose8b" "2" "bold-label prose bullets are stored as bullets"
prop8b="$(govern::ticket_proposal "$n8b" "$L/queue/tickets.md")"
assert_contains "$prop8b" "- **Spend hazard:** a create is not free." "the proposal reads back whole, its prose bullets included"
assert_not_contains "$prop8b" "Precision" "the next column-0 bold label ends the proposal"

# 10. An unknown leading --flag is REJECTED, never consumed as the title: non-zero exit, nothing
#     appended, and the error names the positional usage and the near-misses (--title/--body-file).
before10="$(grep -cE '^## ' "$T/queue/tickets.md")"
rc10=0
err10="$(printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" --title "x" 2>&1 >/dev/null || true)"
printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" --title "x" >/dev/null 2>/dev/null || rc10=$?
if [[ "$rc10" -eq 0 ]]; then
  echo "FAIL - an unknown --flag filing exited 0"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - an unknown --flag filing exits non-zero (got rc $rc10)"
fi
assert_eq "$(grep -cE '^## ' "$T/queue/tickets.md")" "$before10" "an unknown --flag filing appended nothing"
flag_heads="$(grep -cE '^## .*--' "$T/queue/tickets.md" || true)"
assert_eq "$flag_heads" "0" "no heading carries a --flag as its title"
assert_contains "$err10" "unknown flag '--title'" "the error names the offending flag"
assert_contains "$err10" '"Short title" [Severity] < body.md' "the error names the positional usage"
assert_contains "$err10" "no --body-file" "the error names the near-miss --body-file"

# 11. --model/--effort are NOT accepted any more: like any unknown flag they exit non-zero and
#     file nothing (model choice belongs at dispatch, not filing).
before11="$(grep -cE '^## ' "$T/queue/tickets.md")"
rc11=0
err11="$(printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" --model haiku "flag swallow control" Low 2>&1 >/dev/null || true)"
printf 'body\n' | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" --model haiku "flag swallow control" Low >/dev/null 2>/dev/null || rc11=$?
if [[ "$rc11" -eq 0 ]]; then
  echo "FAIL - a --model filing exited 0"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - a --model filing exits non-zero (got rc $rc11)"
fi
assert_eq "$(grep -cE '^## ' "$T/queue/tickets.md")" "$before11" "a --model filing appended nothing"
assert_contains "$err11" "unknown flag '--model'" "the error names the offending flag"

# 12. A body carrying its own labelled Proposed solution files with NO proposal placeholder
#     (the placeholder would sit beside a real proposal in one block, and the pre-dispatch gate
#     refuses a block holding more than one real proposal), keeps its own proposal verbatim,
#     still gets the Precision placeholder, and logs the skip.
n12="$(printf 'Where: x\n**Proposed solution (verified on the fixture):** keep this exact line.\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "labelled proposal body" Low 2>"$T/err12")"
blk12="$(block_of "$n12" "$T/queue/tickets.md")"
assert_contains "$blk12" "**Proposed solution (verified on the fixture):** keep this exact line." "the body's own labelled proposal survives verbatim"
assert_not_contains "$blk12" "(advisor: fill in before dispatch" "no proposal placeholder beside a real proposal"
assert_not_contains "$blk12" "**Precision:**" "no Precision placeholder is appended (field retired)"
assert_contains "$(<"$T/err12")" "body carries its own Proposed solution; placeholder not appended" "the skip is logged"

# 13. A body carrying its own Proposed solution AND Precision lines files with neither placeholder.
n13="$(printf 'Where: x\n**Proposed solution:** trim the field block.\n**Precision:** scoped\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "self-stated fields body" Low)"
blk13="$(block_of "$n13" "$T/queue/tickets.md")"
assert_contains "$blk13" "**Proposed solution:** trim the field block." "the body's own proposal survives"
assert_not_contains "$blk13" "(advisor: fill in before dispatch" "no proposal placeholder when the body states its own proposal"
assert_not_contains "$blk13" "(advisor: stated | scoped | open" "no Precision placeholder when the body states its own precision"

# 14. Control: a plain body still gets BOTH placeholders.
n14="$(printf 'Where: x\nObserved: plain body with no fields\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "placeholder control body" Low)"
blk14="$(block_of "$n14" "$T/queue/tickets.md")"
assert_contains "$blk14" "**Proposed solution:** _(advisor: fill in before dispatch" "a plain body still gets the proposal placeholder"
assert_not_contains "$blk14" "**Precision:**" "a plain body gets no Precision placeholder (field retired)"

# 15. Where a filing may land. A real origin, so "did it publish" is read off origin/main.
set +e   # common.sh, sourced above, arms -e again
P="$(cd "$(mktemp -d)" && pwd -P)"
mk_ws_stub "$P/ws"
R="$P/ws"; mkdir -p "$R/queue" "$R/governor"
printf '# Tickets\n\n## #1 — first\n\n**Severity:** Low\nWhere: a/b.sh\n\n---\n' > "$R/queue/tickets.md"
printf '1\n' > "$R/governor/.ticket-seq"
git init -q --bare "$P/origin.git"
git -C "$R" init -q; git -C "$R" symbolic-ref HEAD refs/heads/main
git -C "$R" config user.email t@t; git -C "$R" config user.name t
mkdir -p "$R/.git/hooks"; git -C "$R" config core.hooksPath "$R/.git/hooks"
git -C "$R" add -A; git -C "$R" commit -qm init
git -C "$R" remote add origin "$P/origin.git"; git -C "$R" push -q origin main
TICKET_SET="$DIR/../ticket-set.sh"
file_in() { # <ws> <title> : body on stdin; sets OUT (stdout), RC, ERR
  OUT="$(GOVERN_WS_ROOT="$1" GOVERN_NO_PUSH=0 bash "$FILE_TICKET" "$2" Low 2>"$P/err")"; RC=$?; ERR="$(cat "$P/err")"
}
origin_q() { git -C "$P/origin.git" show main:queue/tickets.md; }

# 15a. On a branch, and on a detached HEAD, nothing is written and origin/main does not move.
git -C "$R" checkout -q -b feature
printf 'unmerged\n' > "$R/feature.md"; git -C "$R" add feature.md; git -C "$R" commit -qm "unmerged work"
om="$(git -C "$P/origin.git" rev-parse main)"; q="$(cat "$R/queue/tickets.md")"
for head in feature detached; do
  [[ "$head" == detached ]] && git -C "$R" checkout -q --detach
  file_in "$R" "filed on $head" <<<"body"
  assert_eq "$RC" "18" "15a. filing on $head: exit 18"
  assert_eq "$OUT" "" "15a. ...no ticket number"
  assert_contains "$ERR" "not on main" "15a. ...saying why"
  rc=0; printf 'x/y.sh\n' | GOVERN_WS_ROOT="$R" GOVERN_NO_PUSH=0 bash "$TICKET_SET" 1 Where >/dev/null 2>&1 || rc=$?
  assert_eq "$rc" "18" "15a. setting a field on $head: exit 18"
  assert_eq "$(cat "$R/queue/tickets.md")" "$q" "15a. $head: the queue is untouched"
  assert_eq "$(git -C "$P/origin.git" rev-parse main)" "$om" "15a. $head: origin/main did not move"
done
git -C "$R" checkout -q main

# 15b. Run inside a linked worktree (detached HEAD), the filing lands in the main checkout.
git -C "$R" worktree add -q --detach "$P/linked" main
file_in "$P/linked" "filed from a worktree" <<<"body"
assert_eq "$RC" "0" "15b. filing from a linked worktree works ($ERR)"
assert_contains "$(cat "$R/queue/tickets.md")" "filed from a worktree" "15b. ...in the main checkout's queue"
assert_not_contains "$(cat "$P/linked/queue/tickets.md")" "filed from a worktree" "15b. ...not in the worktree's copy"
assert_contains "$(origin_q)" "filed from a worktree" "15b. ...and origin/main carries it"

# 15c. A commit git refuses is a failed filing: no number, and the message names the file.
printf '#!/bin/sh\necho "HOOK SAYS NO" >&2\nexit 1\n' > "$R/.git/hooks/pre-commit"; chmod +x "$R/.git/hooks/pre-commit"
file_in "$R" "refused by a hook" <<<"body"
assert_eq "$RC" "19" "15c. a failing pre-commit hook: exit 19"
assert_eq "$OUT" "" "15c. ...no ticket number"
assert_contains "$ERR" "HOOK SAYS NO" "15c. ...with git's message"
assert_contains "$ERR" "NOT filed: its block is in $R/queue/tickets.md" "15c. ...naming the file to fix or restore"
file_in "$R" "after the refusal" <<<"body"
assert_eq "$RC" "12" "15c. the next filing refuses until that file is clean"
git -C "$R" restore --staged --worktree -- queue/tickets.md governor/.ticket-seq
rc=0; err="$(printf 'x/y.sh\n' | GOVERN_WS_ROOT="$R" GOVERN_NO_PUSH=0 bash "$TICKET_SET" 1 Where 2>&1)" || rc=$?
assert_eq "$rc" "19" "15c. ticket-set under the same hook: exit 19"
assert_contains "$err" "was NOT set" "15c. ...saying so"
assert_not_contains "$err" "Where set in" "15c. ...and no success line"
git -C "$R" restore --staged --worktree -- queue/tickets.md governor/.ticket-seq
rm "$R/.git/hooks/pre-commit"

# 16. A stdin that is open and silent files nothing and says what was waited for; no arguments
#     prints the usage line.
# The writer stays silent for longer than the wait, then closes, so a reader with no bound still ends.
q="$(cat "$R/queue/tickets.md")"
rc=0; err="$(sleep 4 | GOVERN_RESOLVE_STDIN_WAIT_S=1 GOVERN_WS_ROOT="$R" bash "$FILE_TICKET" "silent stdin" Low 2>&1)" || rc=$?
assert_eq "$rc" "1" "16. file-ticket on a silent stdin gives up"
assert_contains "$err" "waited 1s for the ticket body on stdin" "16. ...naming what it waited for"
rc=0; err="$(sleep 4 | GOVERN_RESOLVE_STDIN_WAIT_S=1 GOVERN_WS_ROOT="$R" bash "$TICKET_SET" 1 Where 2>&1)" || rc=$?
assert_eq "$rc" "1" "16. ticket-set on a silent stdin gives up"
assert_contains "$err" "waited 1s for the new value on stdin" "16. ...naming what it waited for"
assert_eq "$(cat "$R/queue/tickets.md")" "$q" "16. neither wrote anything"
assert_contains "$(GOVERN_WS_ROOT="$R" bash "$FILE_TICKET" 2>&1 </dev/null)" 'Usage: file-ticket.sh "Short title" [Severity] < body.md' "16. no arguments: the usage line"
rm -rf "$P"

assert_done
