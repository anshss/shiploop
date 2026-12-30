# Tickets

The work queue. **Work items only** — bugs, gaps, missing capabilities, follow-ups; anything to
fix/build later. NOT a learnings file (transient knowledge → `learnings.md`) and NOT a fixed-bug
writeup (durable lesson → `CLAUDE.md`).

Each ticket is its own numbered `## #N — Title` block. **Numbers are stable IDs while a ticket is
open** — never renumber an open ticket (in-flight PRs/commits reference it). Gaps from
resolved-and-deleted tickets are expected. Numbering is **per-queue**: this file and the parked queue
(`queue/tickets-parked.md`) are each their own serial `## #N` list. A new ticket's number comes from
`bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh`: **the higher of this file's highest `## #N` and `governor/.ticket-seq`,
plus one**, allocated under a lock, so a resolved number never comes back. Edit a ticket's field with
`npm run govern:ticket-set -- <N> <Label>` (the value on stdin): it takes the same lock, rewrites only
that field of that ticket, and commits and pushes.

**Resolved = a fix PR is opened** (not merged). DELETE the entry in the same session the PR opens
(git history + the PR are the record); reference the PR# in the deletion commit. Before deleting,
promote any durable lesson to `CLAUDE.md` — only if settled, not already recorded, and statable in
≤3 lines; otherwise it belongs in a reference file a session opens on demand. Then sweep the session diff for gaps the fix
uncovered — fold them into open tickets by default, minting a new number only for work that is
independently dispatchable.

The governor reads this file when you DISPATCH a ticket by number
(`npm run govern:dispatch -- <N>[,<N>] [--model <id>]` is the front door; `govern:pre-dispatch` and
`govern:dispatch-packet` are its internal steps; the spawn hook cuts a packet as the fallback when a
worker is spawned directly; or just say "work on 42"), and deletes the entry on resolve. Nothing is selected for you: there is no backlog sweep.
Naming several as one comma-joined PLAN (`pre-dispatch-check.sh 12,14`) sends them to ONE worker as a
group, gated mechanically (dependency, sub-repo, and a size cap, `GOVERN_GROUP_MAX`); a bare number dispatches one worker on one ticket. Keep entries in the shape below
so the parser finds them.

---

### Optional per-ticket fields

- `**Files:**` the repo-relative files the fix touches, when they differ from what `**Where:**` names.
  Paths are read from `**Files:**` first, then `**Where:**` (backticked or bare, each with a slash, no
  globs): a multi-ticket batch (`govern:dispatch -- 12,14`) resolves its sub-repo from them, and the
  packet carries the recorded gotchas for them.

Any other retired field on an existing ticket reads as plain text.

> **There is no `Model:` / `Effort:` field.** Model choice is made at dispatch, not at filing time:
> the advisor runs `npm run govern:dispatch -- <N> --model <alias>` when the work needs more than the
> default (`sonnet` with no model profile; under one, `--model` takes a family model and the default
> is the profile's worker role). Entries in older queues still carrying these fields are inert; they are not an
> error, they just do nothing.

---

<!--
Shape of a ticket (file one with `bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh`, which numbers it):

  ## #N — Title

  **Severity:** High | Medium | Low
  **Where:** `path/to/file.ts` (which sub-repo / area)
  **Observed:** What is wrong or missing, concretely.
  **Fix direction:** The filer's intended approach (not a full design).
  **Proposed solution:** The advisor's decided change; required before a worker is dispatched.
  **Done when:** The acceptance check that closes this.
  **Ref:** A log line, PR or investigation, if any.
  **Depends on:** #K (only when it must land first)
  **Files:** `path` (only when the measured paths differ from Where)

  ---
-->
