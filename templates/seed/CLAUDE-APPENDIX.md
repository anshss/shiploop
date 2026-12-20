# <workspace> — appendix

**This is the DEFAULT sink for durable knowledge.** `CLAUDE.md` is re-sent to the model on every turn;
this file costs nothing until a session opens it, so a lesson lands here unless it has earned the
always-on slot. When a `CLAUDE.md` rule grows a paragraph of justification, the rule stays there and
the paragraph moves here. Read it for the *why* behind a rule, the command reference, or a deep gotcha.

**Keep it small.** A lesson that names this file is refused once the file plus the lesson would exceed
`SHIPLOOP_CLAUDEMD_MAX_CHARS` (default 14000) with no entry named to evict, so the file is held to the
same budget as `CLAUDE.md`, and `/shiploop:compress` trims it.

**What earns the always-on slot: frequency x severity, never frequency alone.** A rare rule earns it
when missing it fails *silently* or *irreversibly*; a frequent one that fails loudly and recoverably
does not. Take the cheapest rung that works: a guard > a lint or test > retrievable (**here**) >
always-on. A promotion into `CLAUDE.md` at budget names what it *displaces*.

**This file is not a rot reservoir.** Moving a line here fixes cost, never wrongness. Rot has three
fixes: be right, supersede in place, delete. Write observations, not recommendations, with the date,
source and n that make a claim checkable; rewrite an entry when you re-measure it; delete what cannot
be kept true.

---

## Operating commands (full)

| Command | Purpose |
|---------|---------|
| `npm run dev` | Boot all sub-repos (`-- --only a,b` to scope); `npm run dev:<name>` boots one |
| `npm run doctor` | Health audit: tooling, env, ports, repo presence |
| `npm run sync` | Pull/rebase every sub-repo onto its origin `main` |
| `npm run worktree:new -- <slug>` / `worktree:rm -- <slug>` / `worktree:status` | Allocate, remove, list isolated worktrees |
| `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` | Gate a ticket and cut the packet a `worker` subagent runs |
| `npm run govern:trim` | Measure and check every file a session loads (`--targets`, `--loaded`, `--sections`, `--audit`, `--preflight`); edits go through `/shiploop:compress` |
| `npm run govern:ticket-set -- <N> <Label>` | Set one field of one ticket (value on stdin), locked, committed, pushed |

Pass args after the script with `--` (npm and pnpm require it). Substitute your root package manager
if it isn't npm.

---

## Why the driver session doesn't read product source

Per-turn cost is proportional to the session's context, re-sent in full on every turn: a file read on
turn 3 is still paid for on turn 40. A subagent's reads die with it and only the verdict comes back.
The rule is about where tokens accumulate, not capability. There is a floor too: a child re-establishes
context from scratch, so delegate when the answer needs more than one or two file reads, not for a
lookup you already know the file and line for.

---

## The worker

A **worker** resolves one `## #N` end to end and opens one PR: `Agent(subagent_type:
"shiploop:worker")`. Its whole doctrine is the plugin's `templates/.claude/agents/worker.md`; the
dispatch packet adds per-ticket data. Dispatch with `npm run govern:dispatch -- <N>`, which prints the
gates' verdict and the exact `Agent` call (`pre-dispatch-check.sh` owns the gate list); `npm run
govern:status` shows what is running. Model choice and `SHIPLOOP_MODEL_PROFILE` roles are in
`CONFIGURATION.md`. Anything else spawned with the `Agent` tool is a subagent, never a worker.

- **It stops at PR-open.** Merge, the CI await, park-on-red and queue-block deletion live in
  `resolve-ticket.sh`; piping the report into `npm run govern:resolve -- <N>` is the last step.
- **It makes its own worktree** (`npm run worktree:new -- t<N>`): the `Agent` tool's `isolation:
  "worktree"` covers the root repo only, leaving nested sub-repos without a usable `.git`.
- **Pre-approvals beat questions.** A worker that asks waits a full advisor turn; a decision written in
  the ticket's `**Pre-approvals:**` ("if X, do Y") is one it never asks.

---

## Why filing happens at a checkpoint, not mid-discussion

Filing the moment a gap is mentioned hijacks a thread opened to think, and hands a half-formed problem
to a future run as authorized work. Consolidate by default: two tickets that would resolve in one PR
cost a full extra dispatch (fresh context, branch, CI run) for the same diff.

---

## Learnings vs. CLAUDE.md vs. tickets

- A **work item** in `learnings.md` never gets scheduled: nothing reads that file looking for work.
- A **fixed bug** written up there becomes archaeology. Promote the durable lesson or delete it.
- A **transient** note in `CLAUDE.md` is the expensive mistake: it is re-sent every turn long after it
  stopped being true.

The SessionStart digest reads only the root `learnings.md`, newest few entries
(`SHIPLOOP_LEARNINGS_MAX_ENTRIES` default 3, `SHIPLOOP_LEARNINGS_MAX_LINES` default 40). Inside a
sub-repo, open its `learnings.md` yourself. Entries rank by the date typed into the heading, a
self-report that can promote an entry forever and never demote it, so re-measuring means **rewriting
the entry in place**.

---

## Rules that live here because something else already enforces them

- **MCP servers always at workspace root.** `claude mcp add` from a sub-repo scopes the server to that
  sub-repo, invisible from the root session.
- **One package manager at the root** (`ROOT_PM` in `scripts/lib/workspace.sh`); the root `.gitignore`
  ignores the off-PM lockfiles. Sub-repos keep their own.
- **The main checkout stays on `main`, every repo.** The `check-main-on-main.sh` SessionStart hook warns
  on drift. No hook covers the other half, which stays in `CLAUDE.md`: coordination files commit
  directly to `main`, never branched or PR'd.

---

## Fleet visibility

A worker is an in-session subagent with no pid, so `npm run govern:status` reads the newest session's
subagent transcripts: who is live, its last tool call, the background task it waits on, its PR state.
The plugin monitor (`tools/fleet-monitor.sh`) raises stuck-worker alerts. A worker silent past
`GOVERN_WORKER_STALE_S` (2h default) stops being listed as live.

---

## Rules that live in a just-in-time pack instead of CLAUDE.md

The plugin's rules-on-touch hook (a PreToolUse hook) delivers a rule at the moment the surface it
governs is touched, so `CLAUDE.md` does not pay for it on every turn. The pack texts, the triggers, the
per-call cap and the kill switches are in the hook itself, `templates/hooks/rules-on-touch.sh` in the
hub: read that file rather than a copy here. A workspace adds its own packs in
`scripts/rules-on-touch.local.sh`, and `/shiploop:compress` is the playbook that moves a rule out of
`CLAUDE.md` into a pack (or out of this file, when it is dead).

---

## Rules that live in a dispatch-time gotcha instead of a just-in-time pack

Packs key on the ACTION (editing a `*.sh`, running `git`). A rule about one FILE, or one that must
reach a worker at dispatch, is a `### <title>` entry in `CLAUDE.md` or `learnings.md` (root or
sub-repo) with a `**Paths:**` line of space-separated globs. `govern/gotchas-for-paths.sh` surfaces
every entry whose globs match a ticket's named files (dir-boundary match, either direction) for the
worker to read first, and is the only channel that reaches a sub-repo's own `CLAUDE.md`. An entry
without `**Paths:**` costs nothing here. Knobs: `GOVERN_GOTCHA_INJECT=0` (off), `GOVERN_GOTCHA_MAX`
(entries per file, default 3), `GOVERN_GOTCHA_MAX_BYTES` (total, default 3000).

---

## Escalation answer format (parsed by `escalations-apply-answers.sh`)

Answer a parked escalation by hand-editing `governor/escalations.md`. The entry sits under `## Open`,
headed `### #N` + a real em dash (U+2014) + the title; an unrecognized heading is read as body text of
the previous entry. Fields are single-line `- **X:** <value>` under it; fill in:
- `- **Answer:** <free text>`
- `- **Disposition:** <token>`

A field is unanswered if empty or if it contains `(operator` anywhere (the stub is `_(operator)_`), so
overwrite the WHOLE placeholder. The leading token of Disposition wins over any parenthetical; only a
blank Disposition falls back to scanning Answer for a token. Tokens (case-insensitive):
- `do-the-work`: un-park the ticket back into the live queue.
- `defer`: move the block from `tickets.md` to `tickets-parked.md`, still TODO.
- `mitigated`: remove the block, closed as accepted-current-state.
- `keep-open` (or blank): no action.
- `approve-all` / `move-back` / `decide-later`: only on an entry with `- **Kind:** externalize-review`.

A non-empty, non-negative `- **Make this a rule?:**` answer is appended to `preferences.md`.

---

## Lessons that apply to any workspace

- **`cmd &` inside a `run_in_background` call detaches with no completion notification.** Run the
  command itself as the background call, or in the foreground with a `timeout`.
- **Keep advisor commits out of a worker's worktree:** `govern:ship` pushes every sub-repo with commits
  on the ticket branch, so they would ship twice.
- **An operator-only step gets a numbered how-to,** what happens next regardless, and then a stop.
- **A queue file overwritten by a stale editor copy** shows as deleted tickets and a resurrected
  resolved one. SessionStart warns, and queue writers refuse (exit 12) until it is restored from git
  (`GOVERN_QUEUE_STALE_GUARD=0` turns it off).

---

## Overrides: a local improvement to a plugin file

The plugin dir is live for every workspace on the machine, so a session outside the hub never edits it.
Copy the file to `.shiploop/overrides/<path>` (its path under the plugin's `templates/`) and edit the
copy; it runs in place of the plugin's at once. SessionStart deletes an override identical to the
plugin's file, reports `override shadows a newer upstream version` (merge upstream in, then delete
`.shiploop/override-base/<path>`, or delete the override) and `unpushed override`. `/shiploop:push`
opens a hub PR for review; once shipped, the override removes itself.

## A product built inside the workspace

A product never writes `queue/tickets.md` from its runtime; it records events in its own state and an
operator files tickets with `file-ticket.sh`. The governor refuses (exit 12) to commit a dirty queue
file. A sub-repo running long-lived processes from its main checkout declares `GOVERN_RUN_PROBE` (a
durable open-run marker, never only the process table) and turns on `GOVERN_POST_MERGE_SYNC` only with
a probe.

## Workspace-specific notes

_(append your own architecture notes, provider gotchas, and rule rationale below)_
