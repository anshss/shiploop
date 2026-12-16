#!/usr/bin/env bash
# Lint tickets.md through the same parser every reader uses (lib/tickets.sh), so what this reports
# is what dispatch, the packet, the gates and externalize see: a lint and a reader can never
# disagree about where a ticket starts or what a field holds.
#
# FAILS (exit 1) on three independent faults, each TAGGED on its stdout lines so the Stop hook
# routes them to the right remedy:
#   HEADING #N ×count   two tickets headed with one number: two filings collided (a hand-edit, an
#                       unserialized append). govern::next_ticket_number prevents it at the source.
#   SEVERITY #N ×count  a ticket carrying two `**Severity:**` fields: whatever renders the ticket
#                       reads the FIRST, so the second is dead text that can disagree with it.
#   SEQ #N              a heading numbered above governor/.ticket-seq: a filing that bypassed the
#                       allocator (file-ticket.sh), which reads and bumps the seq for every filing.
# Human headers go to stderr; silent + exit 0 when clean. Wired into the Stop hook
# (scripts/hooks/ticket-sweep-reminder.sh) and run by file-ticket.sh after every filing.
#
# ALSO runs NON-BLOCKING warning passes (stderr, exit code untouched): a prose dependency phrase
# ("depends on #N", "blocked by #N") in a ticket with no `**Depends on:**` field, which the
# dependency gate cannot see; and a dependency on a number with no heading.
#
# Usage: scripts/govern/lint-tickets.sh [tickets-file]   (defaults to the root tickets.md)
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"

file="${1:-$TICKETS_FILE}"

# ── Non-blocking pass: prose deps without a bold marker. Advisory only — stderr, exit
# untouched — so a prose-only dependency surfaces for canonicalization without failing the lint.
if warns="$(govern::prose_dep_warnings "$file")" && [[ -n "$warns" ]]; then
  printf 'WARN: prose dependency phrase without a **Depends on:** marker in %s:\n' "$file" >&2
  printf '%s\n' "$warns" | sed 's/^/  - /' >&2
  printf '  → add a `**Depends on:**` field so the dependency gate sees it.\n' >&2
fi

# ── Non-blocking pass: a dependency on a ticket that no longer exists. Advisory only, like the
# prose-dep pass above. Findings are durable; "blocked on #M" is a claim about the PRESENT, and #M
# gets resolved and deleted (often by another session on the same queue) while the blocker line goes
# on reading authoritative. Warn rather than fail: a dangling ref can be deliberate history, and
# this lint gates the Stop hook for everyone.
if dangling="$(govern::dangling_dep_refs "$file")" && [[ -n "$dangling" ]]; then
  printf 'WARN: dependency on a ticket that no longer exists in %s:\n' "$file" >&2
  printf '%s\n' "$dangling" | sed 's/^/  - /' >&2
  printf '  → the blocker is resolved or was never filed. Re-check and update the ticket, do not just delete the ref.\n' >&2
fi

rc=0
if dups="$(govern::duplicate_ticket_headings "$file")"; then
  :
else
  printf 'DUPLICATE ## #N heading(s) in %s — two filings reused one number:\n' "$file" >&2
  printf '%s\n' "$dups" | sed 's/^/HEADING /'
  rc=1
fi
if sevdups="$(govern::duplicate_severity_fields "$file")"; then
  :
else
  printf 'Ticket(s) carrying two **Severity:** fields in %s — only the FIRST is read:\n' "$file" >&2
  printf '%s\n' "$sevdups" | sed 's/^/SEVERITY /'
  rc=1
fi
# A heading numbered above governor/.ticket-seq is a hand-minted filing. Skipped when the seq file is
# absent: with no high-water mark on disk the allocator derives everything from the file.
seq_over="$(govern::tickets_above_seq "$file" "$GOVERNOR_DIR/.ticket-seq")"
if [[ -n "$seq_over" ]]; then
  printf 'Ticket heading(s) numbered above the allocator high-water mark (%s) in %s — a hand-minted filing that bypassed file-ticket.sh:\n' "$(govern::ticket_seq_read "$GOVERNOR_DIR/.ticket-seq")" "$file" >&2
  printf '%s\n' "$seq_over" | sed 's/^/SEQ #/'
  printf '  → renumber the block(s) through allocator conventions (file-ticket.sh prints the next safe number), then set the seq file to the live max.\n' >&2
  rc=1
fi
if [[ "$rc" -eq 0 ]]; then
  exit 0
fi
# Tagged "#N ×count" list → stdout (machine-readable for the Stop hook); human headers → stderr.
exit "$rc"
