---
paths:
  - "queue/tickets.md"
  - "**/queue/tickets.md"
---

# shiploop: Editing queue/tickets.md

- Work items only, one `## #N` each. Scope: this workspace's sub-repos and the harness, nothing external.
- **Consolidate by default:** two tickets one worker would fix in one PR should have been one ticket.
- **Numbering:** never hand-append a `## #N` block or hand-pick a number: file through `bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh`, whose allocator prints the number (max of live `## #N` headings and `governor/.ticket-seq`, +1, bookkeep-locked) and commits + pushes. The seq file is the high-water mark; the session-end lint flags a heading above it as a hand-mint. Numbers are never reused after resolve; gaps are expected; hub-space numbers never count. Blocks are NOT number-ordered.
- **Editing a field:** `npm run govern:ticket-set -- <N> <Label>` with the value on stdin (label without bold or colon, e.g. `'Proposed solution'`). It takes the bookkeep lock, rewrites only that field of that ticket, checks the line delta, then commits and pushes. Never hand-edit or script a replace: labels like `**Done when:**` repeat across tickets, and an unlocked edit races a filing or a resolve.
