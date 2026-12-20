# <workspace> — appendix

**This is the DEFAULT sink for durable knowledge.** `CLAUDE.md` is re-sent to the model on every turn;
this file costs nothing until a session actually opens it. So a lesson lands *here* unless it has
earned the always-on slot — the core stays scannable and cheap, the depth lives here. When a
`CLAUDE.md` rule grows a paragraph of justification, the rule stays there and the paragraph moves here.

Read this file when you need the *why* behind a rule, the full command reference, or a deep gotcha
writeup. Append with care: a lesson that names this file is refused once the file plus the lesson would
exceed `SHIPLOOP_CLAUDEMD_MAX_CHARS` (default 14000) with no entry named to evict, so the file is held
to the same budget as `CLAUDE.md` and `/shiploop:compress` trims it.

**What earns the always-on slot in `CLAUDE.md` instead: frequency × severity, never frequency alone.**
Something that fires rarely still earns it when missing it fails *silently* or *irreversibly* (a
command that reports success while changing nothing). Something that fires often but fails loudly and
recoverably does not — you will rediscover it in one turn. Take the cheapest rung that works: make it
impossible (a guard) > make it caught (a lint or a test) > make it retrievable (**here**) > make it
always-on. A promotion into `CLAUDE.md` at budget should also name what it *displaces*: without an
eviction, "is this useful?" is always yes, and the always-on file only ever ratchets upward.

**This file is not a rot reservoir.** Moving a line here fixes COST, never WRONGNESS — a wrong line
parked here is still wrong, it has just gone from *injected always* to *retrieved unpredictably,
reviewed never*. Rot has exactly three fixes: be right, supersede in place, delete. None of them is a
move. So entries here carry the same discipline as `learnings.md`: write **observations, not
recommendations**, keep the **date, source, and n** that make a claim checkable, **rewrite** an entry
when you re-measure it rather than appending a second one beside it, and if something cannot be made
self-correcting and does not clear the bar, **delete it rather than demote it**.

---

## Operating commands (full)

| Command | Purpose |
|---------|---------|
| `npm run dev` | Boot all sub-repos (`-- --only a,b` to scope); tee output to `logs/<name>.log` |
| `npm run dev:<name>` | Boot one sub-repo |
| `npm run doctor` | Health audit: tooling, env, ports, repo presence |
| `npm run sync` | Pull/rebase every sub-repo onto its origin `main`, pruning dead branches |
| `npm run worktree:new -- <slug>` | Allocate a slot; create isolated worktrees on branch `<slug>` |
| `npm run worktree:rm -- <slug>` | Clean up + remove a worktree, free its slot |
| `npm run worktree:status` | List allocated worktree slots |
| `npm run worktree` | Worktree dispatcher (`new` / `rm` / `status` / `exec`) |
| *(say "work on 42 51")* | `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` gates it and cuts the packet, a `worker` subagent runs it |
| `npm run govern:trim` | Evidence-based CLAUDE.md trim: detect and propose only (`--targets` lists every compressible file, `--sections` sizes one); nothing edits `CLAUDE.md` until an operator runs `/shiploop:compress` or `--apply` |
| `npm run govern:ticket-set -- <N> <Label>` | Set one field of one ticket (value on stdin), locked, committed and pushed |
| `npm run govern:externalize` | File open Low-severity tickets as public issues (no-op until opted in) |

**Pass args and flags after the script with `--`** — `npm run worktree:new -- <slug>`,
`npm run dev -- --only console`. npm and pnpm require the `--`; yarn classic tolerates it. Substitute
your root package manager if it isn't npm.

---

## Why the driver session doesn't read product source

Per-turn cost is proportional to the session's context size, which is re-sent **in full on every
turn**. A file read on turn 3 is still being paid for on turn 40. That makes an inline `Read` of a
large source file one of the most expensive things a driver can do — a few "quick" inline fixes can
cost more in re-sent context than the fixes were worth.

A subagent inverts this: its reads live in *its* context and die with it; only the verdict comes back.
The rule is therefore not about capability (the driver could obviously do the edit) but about where the
tokens accumulate.

**There is a floor as well as a ceiling — a subagent is not free.** Every child re-establishes context
from scratch, so delegating a one-line lookup costs more than doing it. The line is roughly: if the
answer needs more than one or two file reads, delegate; if you already know the file and line, don't.

---

## The worker

A **worker** is the trim, single-ticket session that resolves one `## #N` end to end and opens one
PR: `Agent(subagent_type: "shiploop:worker")` from a live session. The plugin serves the definition
(`templates/.claude/agents/worker.md` in the hub; a workspace's own copy at `.claude/agents/worker.md`
answers to the bare name `worker` until it is removed); it pins the tool set and the Claude default model in frontmatter and is the whole worker doctrine; the dispatch packet adds only per-ticket data and the operator's standing rules, and `worker-retry.md` is generated from it. The run shows up in the session UI with live token counts and an openable transcript,
and its structured report comes back to the driver. Dispatch it with
`npm run govern:dispatch -- <N>[,<N>] [--model <id>]`, the front door: `govern:pre-dispatch` and
`govern:dispatch-packet` are its internal steps (the scripts own the gate list, read
`pre-dispatch-check.sh` rather than a copy of it here), and the spawn hook cuts a packet as the
fallback when a worker is spawned directly. It prints the gates' verdict and the exact `Agent` call. The model comes from the session's family and the advisor names
a different one per dispatch when the work needs it (the family's models, see CONFIGURATION.md);
nothing escalates it automatically. `npm run govern:status` shows what is running.

**Roles under a model profile.** A session launched on another model family sets
`SHIPLOOP_MODEL_PROFILE=<family>`. Shiploop then speaks roles, not model names: `worker` is a
ticket's first attempt, `worker-retry` (the same definition under another name) its retry,
`lookup` and `investigator` the read-only children (`investigator-retry` the investigator's one
retry), and the plugin's model-router mod decides each spawn's model at spawn: a role gets the
family's model for it, capped at the session's own model (a retry is uncapped), and every other type
gets the session's model. A prompt whose first line is `Model: <id>` naming one of the family's
models is the advisor's own choice and is uncapped. The profile is one file per family,
the plugin's `templates/lib/model-profiles/<family>.conf`, holding the family's models, one per role,
and the role ladder. With the variable unset no profile is read: the definitions' own `model:` lines apply and
`--model` works as in CONFIGURATION.md.

Anything else you spawn with the `Agent` tool is a **subagent**, never a worker. The distinction is
load-bearing rather than cosmetic: `worker` is a literal string in the call, so a routing rule that
says "worker" cannot be satisfied by a generic spawn that merely feels worker-like.

**Why the worker stops at PR-open.** Merge, the CI await, the park-on-red-CI recovery path and the
queue-block deletion all live in `resolve-ticket.sh`, and a session that merged its own PR would bypass every
one of them. Piping the worker's report into `npm run govern:resolve -- <N>` is the last step.

**Why the worker makes its own worktree.** The `Agent` tool's `isolation: "worktree"` worktrees the
root repo only, and a meta-repo's nested sub-repo `.git` directories do not come along, leaving a
tree that cannot commit or push. `npm run worktree:new -- t<N>` allocates the real thing.

**Why dispatch carries pre-approvals.** A worker that asks you a question (`SendMessage`, then it stops and
waits) holds its turn until a notification wakes you, so it waits a full advisor turn for the reply; a decision written into the
ticket's `**Pre-approvals:**` ("if X, do Y") is one it never has to ask. A worker that reaches its
`maxTurns` stops with its context kept; resuming it is your decision, and a long ticket is better
split in two.

---

## Why filing happens at a checkpoint, not mid-discussion

Filing a ticket the moment a gap is mentioned pre-empts the discussion twice over: it hijacks a thread
the operator opened in order to *think*, and it hands a half-formed problem statement to a future
governor run as authorized work. By the time the discussion reaches its natural checkpoint, it has
usually decided what the item actually is — often that it is part of an existing ticket, or not a
ticket at all.

The consolidation rule follows from the same place. A worker picks up one ticket and opens one PR;
two tickets that would resolve in a single PR cost a full extra dispatch — a fresh context, a fresh
branch, a fresh CI run — to produce the same diff.

---

## Learnings vs. CLAUDE.md vs. tickets

The three files fail in different directions when misused:

- A **work item** in `learnings.md` never gets scheduled — nothing reads that file looking for work.
- A **fixed bug** written up in `learnings.md` becomes archaeology: it describes a state of the world
  that no longer exists. Promote the durable lesson to `CLAUDE.md` or delete it.
- A **transient** note in `CLAUDE.md` is the expensive mistake — "provider X is flaky this week" is
  still being re-sent on every turn six months later, long after it stopped being true.

The SessionStart digest reads only the **root** `learnings.md`, and only the newest few entries. It is
tuned by `SHIPLOOP_LEARNINGS_MAX_ENTRIES` (default 3) and `SHIPLOOP_LEARNINGS_MAX_LINES` (default 40).
When working inside a sub-repo, open that sub-repo's `learnings.md` yourself.

Be aware of what the ranking actually is: entries are ordered by the date **typed into the heading** —
a self-report about when someone wrote it, not evidence that it is still true — with same-date ties
broken by file position. That ranking can promote an entry into every session forever and can never
demote one, so re-measuring means **rewriting the entry in place**.

---

## Rules that live here because something else already enforces them

These were hard rules in `CLAUDE.md` until a frequency audit moved them. Each fires rarely *and* has a
mechanical backstop, so paying for the prose on every turn bought nothing. They are still rules.

- **MCP servers always at workspace root.** Never `claude mcp add` from a sub-repo — the server ends up
  scoped to that sub-repo and is invisible from the root session where you actually work. Rare, and the
  failure is a visibly missing tool rather than silent corruption, so it is cheap to rediscover.

- **One package manager at the root — never two.** Set via `ROOT_PM` in `scripts/lib/workspace.sh`. The
  root `.gitignore` ignores the off-PM root lockfiles, so a stray second lockfile can't be committed
  and diverge. Sub-repos keep their own package managers independently; only the *root* is constrained.

- **The main checkout stays on `main`, every repo, always.** The `check-main-on-main.sh` SessionStart
  hook re-checks this at the start of every session and warns (non-blocking) if any repo has drifted,
  so the invariant is surfaced when it matters instead of being re-read every turn. The half of this
  rule that no hook covers — *coordination files commit directly to `main` here, never branched or
  PR'd* — stayed in `CLAUDE.md`.

The general test used for that audit: a rule earns its place in `CLAUDE.md` if it fires often, **or**
if violating it fails silently and unrecoverably (nobody consults an appendix before `reset --hard`).
Rules that are both rare and mechanically caught belong here.

---

## Fleet visibility — seeing what the governor is actually doing

A worker is an in-session subagent with no pid of its own, so there is no process to poll while it
runs. `npm run govern:status` answers what is running by reading the newest session's subagent
transcripts: who is live, when it last called a tool, what background task it waits on, and what
state its branch's PR is in. The plugin monitor (`tools/fleet-monitor.sh`) raises the stuck-worker
alerts (silent or repeating the same failing command) as in-session notifications. A worker silent
past `GOVERN_WORKER_STALE_S` (2h by default) stops being listed as live.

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

The packs above are keyed on the ACTION being taken (editing any `*.sh` file, running `git`) and fire
at tool-call time regardless of which ticket is running. That model can't carry a rule that's
project-specific to a FILE rather than generic to an action — "this exact module has this exact
quirk" — and it can't reach the moment a worker is DISPATCHED, before it has touched anything at all.

`### <title>` entries in `CLAUDE.md` or `learnings.md` (root or sub-repo) tagged with a `**Paths:**`
line (space-separated globs) close that gap instead: `govern::gotchas_in_file`
(the plugin's `govern/lib/common.sh`) matches a ticket's named files against every tagged entry in the
ROOT `CLAUDE.md`/`learnings.md` and in each SUB-REPO's own copies, and `govern/gotchas-for-paths.sh`
surfaces every match for the worker to read as its own first step, before it touches anything: a
sub-repo's own `CLAUDE.md` is never auto-loaded by a worker (its cwd at session start is the
meta-repo worktree root), so this is the only channel that reaches it at all. Match is dir-boundary,
either direction, the one convention every `**Paths:**` consumer uses. An entry with no `**Paths:**` line is invisible to this mechanism and costs nothing;
it still reaches a session only the way it does today (read the file, or the root `learnings.md`
recency digest). Knobs: `GOVERN_GOTCHA_INJECT=0` (off), `GOVERN_GOTCHA_MAX` (entries per file, default
3), `GOVERN_GOTCHA_MAX_BYTES` (total injected size, default 3000).

---

## Escalation answer format (parsed by `escalations-apply-answers.sh`)

Answering a parked escalation is a hand-edit of `governor/escalations.md`, no separate script
required. The entry lives under `## Open`, headed `### #N` followed by a title. The separator
between the number and the title is a real em dash character (Unicode U+2014, not a hyphen and not
two hyphens): a heading the parser does not recognize is read as body text of whatever entry
preceded it, never as a new entry.

Fields are single-line `- **X:** <value>` entries directly under that heading. The two an operator
fills in:
- `- **Answer:** <free text>`
- `- **Disposition:** <token>`

A field still counts as unanswered if it is empty or contains the substring `(operator` anywhere
(the unfilled stub is `_(operator)_` or `_(operator: <options>)_`), so overwrite the WHOLE
placeholder rather than appending to it.

Disposition is read from the LEADING token of the Disposition field first, so a trailing
clarifying parenthetical (e.g. `keep-open _(not do-the-work)_`) is never misread as another token.
Only when Disposition is blank does it fall back to scanning the Answer field's free text for a
recognized word anywhere in the string.

Recognized Disposition tokens (case-insensitive, tolerant of common synonyms and punctuation):
- `do-the-work`: un-parks the ticket, moving it back into the live queue so the governor retries it.
- `defer`: migrates the ticket's block from `tickets.md` to `tickets-parked.md`, still TODO, just off the live queue.
- `mitigated`: removes the ticket's block from `tickets.md` entirely, closed as accepted-current-state, not parked.
- `keep-open` (or left blank): no action, the entry stays open.
- `approve-all` / `move-back` / `decide-later`: acted on only when the entry also carries a `- **Kind:** externalize-review` line, ignored on any other entry.

`- **Make this a rule?:**` answered with non-empty, non-negative text is appended to `preferences.md`.

---

## Lessons that apply to any workspace

- **`cmd &` inside a `run_in_background` call detaches with no completion notification.** The tool
  tracks the shell it started, and that shell exits at once, so the real work finishes unobserved and
  nothing wakes the session. Run the command itself as the background call, or in the foreground with
  an explicit `timeout`.
- **Keep advisor commits out of a worker's worktree.** `govern:ship` pushes every sub-repo that has
  commits on the ticket branch, so a commit the advisor makes inside the worker's worktree ships a
  second time inside the worker's PR. Advisor edits belong in the main checkout.
- **An operator-only step gets a numbered how-to, never invented busywork.** When the next step is
  one only the operator can take (a credential, a console click, a physical action), write it as
  numbered steps they can follow cold, say what happens next regardless, and stop. Do not fill the
  wait with speculative work.
- **A queue file overwritten by a stale editor copy shows up as deleted tickets and a resurrected
  resolved one.** `govern::queue_stale_copy` detects exactly that: SessionStart warns with the diff,
  and every script that writes the queue refuses (exit 12) until the file is restored from git.
  `GOVERN_QUEUE_STALE_GUARD=0` turns it off.

---

## Overrides: a local improvement to a plugin file

The plugin dir is the hub checkout, live for every workspace on the machine, so a session in a
workspace that is not the hub never edits it. To change a plugin file for this workspace, copy it to
`.shiploop/overrides/<path>` (`<path>` is its path under the plugin's `templates/`) and edit the copy:
it runs in place of the plugin's file at once, with the plugin's other files served beside it.

SessionStart keeps the overrides honest: one identical to the plugin's file is deleted, one that
differs while the plugin's file changed since the override was first seen is reported as `override
shadows a newer upstream version` (merge the upstream change in, then delete
`.shiploop/override-base/<path>`, or delete the override), and one not yet sent upstream is reported
as `unpushed override`. `/shiploop:push` genericizes the overrides through a porter subagent and
opens a PR against the hub for human review; once it merges and the plugin ships it, the override
equals the plugin's file and removes itself.

## A product built inside the workspace

A product never writes `queue/tickets.md` from its runtime: it records its own events in its own state, and an operator decides what becomes a ticket and files it with `file-ticket.sh`.
The governor refuses (exit 12) to commit a queue file it finds dirty, so a stray write blocks bookkeeping instead of riding along in a resolve commit.
A sub-repo that runs long-lived processes from its main checkout declares `GOVERN_RUN_PROBE`, and turns on `GOVERN_POST_MERGE_SYNC` only together with a probe. The probe reads a durable open-run marker, never only the process table.

## Workspace-specific notes

_(append your own architecture notes, provider gotchas, and rule rationale below)_
