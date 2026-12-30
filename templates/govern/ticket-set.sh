#!/usr/bin/env bash
# ticket-set.sh <N> <Label>: set ONE field of ONE ticket, the new value on stdin, and publish it the
# way file-ticket.sh publishes a filing. This is the supported way to edit a ticket field (a Proposed
# solution, a Where line, a Depends on): a hand edit or an ad hoc script takes no lock, so two
# editors clobber each other, and a scripted replace anchored on a label that repeats across tickets
# rewrites the wrong one.
#
#   printf 'Rewrite the parser on lib/tickets.sh.\n' | scripts/govern/ticket-set.sh 42 'Proposed solution'
#   npm run govern:ticket-set -- 42 Where < where.txt
#
# What it does, in order:
#   1. takes the bookkeep lock (the one land-resolution.sh and file-ticket.sh hold) through
#      govern::lock_acquire, and refuses to go on without it;
#   2. refuses a tickets file that already has uncommitted changes it did not make (exit 12, the
#      same guards file-ticket.sh runs), then syncs local main onto origin/main;
#   3. rewrites only that field of that ticket's block (govern::ticket_set_field: label marker kept,
#      atomic write, aborted when the file's line delta differs from the field's own or the field
#      does not read back as the value given), and raises governor/.ticket-seq to the file's
#      highest heading if it is below it;
#   4. commits the tickets file and the seq file, and nothing else, then publishes main.
#
# Label: the field's label without bold or colon (`Where`, `Proposed solution`). A ticket without
# the field gets it as `**<Label>:**` after its last non-blank line.
# Honors GOVERN_NO_PUSH=1 (commit locally, skip the push); outside a git repo it rewrites the file
# and commits nothing.
# Exit 0: set (and published, when a push applies). Exit 1: nothing written (bad arguments, ticket
# absent or headed twice, empty value, a failed rewrite check, lock busy). Exit 12: foreign or stale
# changes in the tickets file, nothing written. Exit 10: committed on local main but the push failed
# after its retries, so the edit is UNPUBLISHED (stderr says how to reconcile). Exit 18: the checkout
# is not on main, nothing written. Exit 19: git refused the commit; the edit is in the tickets file,
# uncommitted, and stderr names the file to commit or restore. The value is read with a bounded wait
# for its first line (GOVERN_RESOLVE_STDIN_WAIT_S, default 10s); a silent stdin writes nothing.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Run from a linked worktree, work on the main checkout: the queue lives there.
GOVERN_USE_MAIN_CHECKOUT=1
source "$DIR/lib/common.sh"

N="${1:-}"
LABEL="${2:-}"
[[ "$N" =~ ^[0-9]+$ && -n "$LABEL" ]] \
  || govern::die "usage: ticket-set.sh <N> <Label> < value   (e.g. ticket-set.sh 42 'Proposed solution' < proposal.md)"
value=""
govern::read_stdin_bounded value \
  || govern::die "ticket-set: waited ${GOVERN_RESOLVE_STDIN_WAIT_S:-10}s for the new value on stdin and nothing arrived; nothing written. Pipe or redirect it in: ticket-set.sh $N '$LABEL' < value.md"
[[ -n "${value//[[:space:]]/}" ]] || govern::die "ticket-set: empty value on stdin; nothing written"

commit_dir="$(cd "$(dirname "$TICKETS_FILE")" && pwd)"
SEQ_FILE="$GOVERNOR_DIR/.ticket-seq"
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"

ts_rc=0; govern::publish_guard "$commit_dir" || ts_rc=$?
[[ "$ts_rc" -eq 0 ]] || exit "$ts_rc"
govern::lock_acquire "$BK_LOCK" 60 300 \
  || govern::die "ticket-set: bookkeep lock $BK_LOCK busy >60s ($(govern::lock_holder_desc "$BK_LOCK")); refusing to edit without it. Nothing was written: re-run once the holder finishes."
trap 'govern::lock_release "$BK_LOCK"' EXIT

in_git=0
git -C "$commit_dir" rev-parse --git-dir >/dev/null 2>&1 && in_git=1
if [[ "$in_git" == "1" ]]; then
  _stale="$(govern::queue_stale_copy "$TICKETS_FILE")"
  if [[ -n "$_stale" ]]; then
    govern::queue_stale_refusal "ticket-set" "$_stale"
    exit 12
  fi
  _foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
  if [[ -n "$_foreign" ]]; then
    govern::queue_foreign_refusal "ticket-set" "$_foreign"
    exit 12
  fi
  if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git -C "$commit_dir" remote get-url origin >/dev/null 2>&1; then
    git -C "$commit_dir" pull --ff-only origin main >/dev/null 2>&1 \
      || git -C "$commit_dir" pull --rebase origin main >/dev/null 2>&1 \
      || { git -C "$commit_dir" rebase --abort >/dev/null 2>&1 || true
           govern::log "ticket-set: pre-edit ff-pull AND rebase-pull failed; local main diverged from origin/main. Editing on the local copy; the push below reports whether it published."; }
  fi
fi

govern::ticket_set_field "$N" "$LABEL" "$TICKETS_FILE" <<<"$value" || exit 1
govern::ticket_seq_raise "$TICKETS_FILE" "$SEQ_FILE"
govern::publish_main "$commit_dir" "docs(tickets): set $LABEL on #$N" "$(basename "$TICKETS_FILE")" "$SEQ_FILE" || ts_rc=$?
case "$ts_rc" in
  0) govern::log "ticket-set: #$N $LABEL set in $TICKETS_FILE" ;;
  10) printf '[govern ERROR] ticket-set: #%s %s is UNPUBLISHED: committed on local main, but the push to origin/main failed, so origin/main still carries the old value. Reconcile (git pull --rebase origin main && git push).\n' "$N" "$LABEL" >&2 ;;
  *) printf '[govern ERROR] ticket-set: #%s %s was NOT set: the edit is in %s but not committed, and every queue writer refuses with exit 12 while that file has uncommitted changes. Fix the cause above and commit the file, or restore it (git -C %q restore --staged --worktree -- %q) and set it again.\n' "$N" "$LABEL" "$TICKETS_FILE" "$commit_dir" "$(basename "$TICKETS_FILE")" >&2 ;;
esac
exit "$ts_rc"
