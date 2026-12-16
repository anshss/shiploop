#!/usr/bin/env bash
# The allocator takes max(highest heading in the file, governor/.ticket-seq) + 1 and reads nothing
# from git history: a commit subject naming a number (`file #244`, `resolve #300`, a migration aside)
# never raises the next number. History cannot be edited, so a ceiling read from it made a
# renumber-down unrecoverable: a queue that moved 242-244 back to 140-142 and reset its seq file
# still got 245 next. The seq file is the only memory of a spent number, so every queue writer
# raises it to the file's highest heading before it removes a block.
#   1. subjects naming higher numbers (verb-opened or not) never raise the allocation.
#   2. a renumbered-down queue with its seq file reset allocates file max + 1.
#   3. the seq file still wins when it is above the file (a resolved top ticket stays spent).
#   4. govern::ticket_seq_raise lifts a low or absent seq file to the file max and never lowers it.
#   5. GOVERN_SEQ_PEEK=1 computes the same number without bumping the seq file.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"

mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor"
source "$DIR/../lib/common.sh"
TF="$T/queue/tickets.md"
SEQ="$T/governor/.ticket-seq"

( cd "$T" && git init -q && git config user.email t@t && git config user.name t )
printf '# Tickets\n\n## #140 — renumbered down\n\n**Severity:** Low\n\nb\n\n---\n' > "$TF"
( cd "$T" && git add -A && git commit -qm "init queue" )
for s in "docs(tickets): file #244 — later renumbered" "docs(tickets): resolve #300 (x#1)" \
         "docs(tickets): migrate hub ticket #125 to the workspace queue as #234" "delete #400"; do
  git -C "$T" commit -q --allow-empty -m "$s"
done

# ── 1 & 2. history never counts; a reset seq file recovers a renumber-down ──────────────────────
printf '140\n' > "$SEQ"
n="$(govern::next_ticket_number "$TF")"
assert_eq "$n" "141" "1-2. subjects naming #244/#300/#400 never raise the number: file max 140 -> 141"
assert_eq "$(tr -dc '0-9' < "$SEQ")" "141" "2. ...and the seq file is bumped to it"
declare -F govern::ticket_logmax >/dev/null 2>&1 && got=1 || got=0
assert_eq "$got" "0" "1. the commit-subject scan is gone"

# ── 3. the seq file wins when above the file ────────────────────────────────────────────────────
printf '199\n' > "$SEQ"
assert_eq "$(govern::next_ticket_number "$TF")" "200" "3. a seq high-water mark above the file wins (a resolved top number stays spent)"

# ── 4. ticket_seq_raise ─────────────────────────────────────────────────────────────────────────
printf '## #7 — a\n---\n## #12 — b\n---\n' > "$T/raise.md"
rm -f "$T/seq-absent"
govern::ticket_seq_raise "$T/raise.md" "$T/seq-absent"
assert_eq "$(tr -dc '0-9' < "$T/seq-absent")" "12" "4a. an absent seq file is created at the file max"
printf '9\n' > "$T/seq-low"
govern::ticket_seq_raise "$T/raise.md" "$T/seq-low"
assert_eq "$(tr -dc '0-9' < "$T/seq-low")" "12" "4b. a low seq file is raised to the file max"
printf '50\n' > "$T/seq-high"
govern::ticket_seq_raise "$T/raise.md" "$T/seq-high"
assert_eq "$(tr -dc '0-9' < "$T/seq-high")" "50" "4c. a seq file above the file max is never lowered"

# ── 5. peek ─────────────────────────────────────────────────────────────────────────────────────
printf '140\n' > "$SEQ"
n="$(GOVERN_SEQ_PEEK=1 govern::next_ticket_number "$TF")"
assert_eq "$n" "141" "5. GOVERN_SEQ_PEEK=1 reports the same number"
assert_eq "$(tr -dc '0-9' < "$SEQ")" "140" "5. ...and does not bump the seq file"

assert_done
