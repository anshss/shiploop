# <workspace> — appendix

**This is the DEFAULT sink for durable knowledge.** `CLAUDE.md` is re-sent to the model on every turn;
this file costs nothing until a session actually opens it. So a lesson lands *here* unless it has
earned the always-on slot — the core stays scannable and cheap, the depth lives here. When a
`CLAUDE.md` rule grows a paragraph of justification, the rule stays there and the paragraph moves here.

Read this file when you need the *why* behind a rule, the full command reference, or a deep gotcha
writeup. Append freely — there is no length budget on this file.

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
| `npm run tail` | Tail sub-repo dev logs, interleaved and prefixed by name |
| `npm run worktree:new -- <slug>` | Allocate a slot; create isolated worktrees on branch `<slug>` |
| `npm run worktree:rm -- <slug>` | Clean up + remove a worktree, free its slot |
| `npm run worktree:status` | List allocated worktree slots |
| `npm run worktree:exec -- <slug> [-- <cmd>]` | Run a command with that slot's env |
| `npm run worktree` | Worktree dispatcher (`new` / `rm` / `status` / `exec`) |
| *(say "work on 42 51")* | `npm run govern:pre-dispatch -- <N>` gates it, a `worker` subagent runs it, one ticket at a time |
| `npm run govern:health` | Governor health audit |
| `npm run govern:dry-run -- <N>` | Rehearse one ticket end to end, nothing merged or committed |
| `npm run govern:context-budgets` | Enforce context budgets outside a dispatch (`--dry` to preview) |
| `npm run govern:trim` | Evidence-based CLAUDE.md trim: auto-move provably dead or duplicate blocks, propose the rest |
| `npm run govern:externalize` | File open Low-severity tickets as public issues (no-op until opted in) |
| `npm run govern:validations` | Run the governor validation suite |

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
PR: `Agent(subagent_type: "worker")` from a live session. The scaffolded definition at
`.claude/agents/worker.md` pins the tool set and the Claude default model in frontmatter and points at the canonical doctrine, `governor/worker-prompt.md`, rather than
restating it. The run shows up in the session UI with live token counts and an openable transcript,
and its structured report comes back to the driver. Dispatch it with
`npm run govern:dispatch -- <N>[,<N>...] [--model <model>]`, which runs the gates (the
scripts own that list, read `pre-dispatch-check.sh` rather than a copy of it here), prints their
verdict and the exact `Agent` call. The model comes from the session's family and the advisor names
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
`scripts/lib/model-profiles/<family>.conf`, holding the family's models, one per role, and the role
ladder. With the variable unset no profile is read: the definitions' own `model:` lines apply and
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

**Why dispatch carries a cap and pre-approvals.** A worker that asks you a question holds its turn until
a notification wakes you, so it waits a full advisor turn for the reply; a decision written into the
ticket's `**Pre-approvals:**` ("if X, do Y") is one it never has to ask. A worker that hits the
wall-clock cap loses its context: the guard denies its tool calls, and the re-dispatch starts from the
handoff block in `.governor-notes.md` plus the adopted worktree, so a long ticket is better dispatched
with a raised cap (the packet's `Wall-clock cap:` line shows what it got) or split in two.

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

Two optional digest gates, both **off** by default:

- `SHIPLOOP_LEARNINGS_TTL=1` degrades an entry older than `SHIPLOOP_LEARNINGS_TTL_DAYS` (default 14)
  to a **title-only** line. Not a delete — a still-true measurement that vanishes just gets re-derived
  at full cost by a future session.
- `SHIPLOOP_LEARNINGS_LINT=1` prints one line when `learnings.md` is structurally broken (a heading
  with no body, or body text orphaned before the first heading) and stays silent when it is healthy.
  The digest slices the file at headings, so appending an entry *between* a heading and its body
  injects a garbled fragment into every session until someone notices.

Be aware of what the ranking actually is: entries are ordered by the date **typed into the heading** —
a self-report about when someone wrote it, not evidence that it is still true — with same-date ties
broken by file position. That ranking can promote an entry into every session forever and can never
demote one, which is why the TTL exists and why re-measuring means **rewriting the entry in place**.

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

A worker is an in-session subagent, not a separate OS process with a pid of its own. `SubagentStart`
and `SubagentStop` hooks (`worker-event-emit.sh`) write `worker_spawned`/`worker_done` for it, keyed
on its `agent_id`; `npm run govern:status` and the statusline segment below fold that into "running
right now" without ever needing to poll a process. Claude's own subagent panel cannot substitute for
this: it renders Task-tool children of *this* session, and there is no way to inject a row into it
from outside.

`GOVERN_EVENTS=1` turns on one append-only log, `governor/events.jsonl`, and everything else folds
it. Off by default; nothing about a run changes when you enable it, and a failed append is swallowed
rather than aborting the run.

| Want | Run |
|---|---|
| A snapshot, right now | `npm run govern:status` (add `--json` for machines) |
| It in the statusline | `/shiploop:statusline` — opt-in, and it **wraps** your existing statusline rather than replacing it |
| Live notifications in-session | Nothing: the shiploop plugin's monitor already tails the log and reports state transitions |

Three things worth knowing before you go looking for a bug in it:

- **A "live" worker in the log is a claim, not a fact.** A worker is an in-session subagent with no
  pid of its own, so a killed session or an OOM leaves a `worker_spawned` with no matching
  `worker_done` forever. Every reader arbitrates by AGE (`GOVERN_WORKER_STALE_S`, 2h by default):
  `govern:status` additionally appends a synthetic `status:"stale"` row past that bound so the log
  self-heals. A `driver_spawned` row names an OS process with a pid and is arbitrated with `kill -0`
  instead, though no launcher emits one today.
- **The fold is last-event-wins per (run_id, agent_id)** for a worker, not spawned-minus-done. A
  retry is spawn → done → spawn, and a subtraction would call that worker idle.
- **The monitor is deliberately stingy.** Every line it prints becomes a notification in the driver's
  context — the exact resource shiploop exists to conserve. It emits transitions only, dedupes, caps
  at `GOVERN_MONITOR_MAX_PER_MIN` (6) per minute, and never replays history. If you want the raw
  stream, `tail -f governor/events.jsonl` yourself; do not make the monitor chattier.

---

## Rules that live in a just-in-time pack instead of CLAUDE.md

`CLAUDE.md` is re-sent to the model in full on every turn, so a rule that only matters while editing a
shell script is charged to every session that never opens one. The rules below moved out of the
always-on file into `scripts/rules-on-touch.sh`, a PreToolUse hook that delivers them at the moment
the surface they govern is touched. This is a DELIVERY change, not a deletion: the imperative is in
the pack, the reasoning is here, and nothing was dropped.

**What can move, and what cannot.** A rule moves only if its trigger is mechanically detectable from
the tool call itself: a `*.sh` path, a `git` command, `gh pr`. Rules whose trigger is a judgment call
("is this a proxy or an outcome?") cannot move and stay resident in `CLAUDE.md`. **Detectability is
the sort key, never frequency**: a rule that fires rarely but prevents a destroyed box is high value
precisely because nobody recalls it, which is exactly the case for just-in-time delivery rather than
against it.

**It is worth more in a delegate than in the driver.** A subagent editing a sub-repo never loads the
root `CLAUDE.md` at all, so the hook is the only channel that reaches it. Unlike
`router-posture-guard.sh`, this hook deliberately does not skip sub-agent or governor-worker calls.

Advisory only, never blocking. At most 2 packs per call (five firing at once buried the one that
mattered), each pack once per session, and a pack the cap skips is not stamped, so it still fires on a
later call. Knobs: `GOVERN_RULES_ON_TOUCH=0` (off), `GOVERN_RULES_MAX_PACKS` (per-call cap, default 2),
`GOVERN_RULES_ON_TOUCH_PACKS` (comma-list to restrict, for debugging), `GOVERN_RULES_STATE_DIR` (stamp
dir, for tests), `GOVERN_RULES_LOCAL` (path to this workspace's own packs).

**Adding this workspace's own packs without editing the template.** Drop a file at
`scripts/rules-on-touch.local.sh` defining `rules_local_triggers` (called with `$tool_name`, `$probe`,
`$search_only` and `$search_is_action` in scope; call `add_pack <name>` for each match) and
`rules_local_pack_text <name>` (print that pack's text). Nothing in the hub ships that path, so
`/shiploop:update` never overwrites it, and a broken local file cannot take the built-in packs down.
Local packs share the same cap, stamping and kill switches. Add each new pack to the index line in
`CLAUDE.md`.

**Two guards worth not simplifying away**, both found by running the hook against real traffic in the
fleet it was ported from. A pure search or read command (`grep`, `cat`, `sed`, `awk`, `head`, `ls`,
`jq`, and friends, after leading `VAR=x` assignments are stripped) never fires an action pack: it only
MENTIONS the action. `grep -r` is exempt from that exemption, because a recursive sweep is itself a
governed action, but the exemption feeds only packs keyed on searching, never the action packs (a
sweep whose pattern is `gh pr` must not fire the pr pack). And the command probe is cut at the first
`<<`, because a heredoc body is data: the hook once misfired on the very edit that removed the prose
it was replacing.

### `shell`: writing or editing a `*.sh` file

Both traps are silent: the script keeps running and produces wrong state rather than an error.

- Under `set -euo pipefail`, a function whose LAST statement is a bare `[[ cond ]] && cmd` returns the
  TEST's status. A false condition therefore returns 1 from the function, and under `-e` that aborts
  the CALLER, not just the branch. End such a function with an explicit `return 0`.
- `local a=x b="$a"` is unbound: `local` evaluates its assignments left to right in a single pass, so
  `$a` is not yet set when `b` is assigned. Under `-u` this aborts; without `-u` it silently assigns
  empty. Split dependent locals onto separate `local` lines.
- Under `pipefail`, a consumer that stops early (`grep -q`) SIGPIPEs a live producer and kills the
  script silently at exit 141: no output, no side effect, and a pipeline that matched still reports
  failure. Feed consumers from a file or a herestring (`<<< "$var"`), never a live `printf "$var" |`.

### `worklist`: editing `queue/tickets.md`

Work items only, one `## #N` each, scoped to this workspace's sub-repos and the harness. When editing
ONE ticket, bound its region by the `## #N` heading FIRST: anchors like `**Done when:**` repeat across
tickets, so a bare index-of can slice backwards and a scripted replace then rewrites the whole file
(in the fleet this pack came from, that turned 1.9k lines into a 305MB blob GitHub refused). Verify
the line count after any scripted edit, before committing. Consolidate by default: a worker picks up one ticket and opens one PR, so two tickets that would resolve in a
single PR cost a full extra dispatch (a fresh context, a fresh branch, a fresh CI run) to produce the
same diff. See "Why filing happens at a checkpoint, not mid-discussion" above.

### `git`: running git in a meta-repo

These were `CLAUDE.md` anti-patterns 1 to 4. Each fails silently in a nested-repo layout, which is why
they were always-on until the hook could deliver them on the exact call.

- `cd` into the sub-repo before committing: `git add` from root will not stage sub-repo files, and
  `git status` at the root proves nothing about sub-repo state.
- Never assume sub-repos share a branch. They drift, so check each sub-repo's `git status` first.
- Verify which sub-repo you are in before destructive git (`reset --hard`, `clean -fd`, `branch -D`).
- Never `git stash` to A/B a baseline: the edits usually live in a nested sub-repo, so a root-level
  stash silently no-ops and the "baseline" run measures the same tree twice. Use a throwaway
  `git archive HEAD | tar -x -C "$(mktemp -d)"` export instead.

### `pr`: a command containing `gh pr`

Never mutate an OPEN PR with `gh pr edit`. Two separate failures, one loud and one silent:

- `gh pr edit` issues a GraphQL query that pulls `projectCards`, which hard-fails on repos where that
  field is unavailable. The edit does not happen and the command errors out.
- `gh pr edit --base` is the dangerous one: it reports success while changing nothing. A rare but
  irreversible-looking rule like this is exactly the frequency x severity case that earns a slot.

Use the REST API instead, which has no `projectCards` query and fails loudly:
`gh api -X PATCH repos/<org>/<repo>/pulls/<N> -F body=@body.md` (add `-F base=<branch>` for the base).

### `release`: a command touching `VERSION`, `npm version`, or `git tag`

Cut a PATCH release yourself. Ask the operator before a MINOR or a MAJOR, and never publish an x.0.0
release without them: the version number is a public promise to everyone who has already installed,
and only the operator makes that promise.

### `govern`: editing anything under `scripts/govern/` or `templates/govern/`

- Never add a new `claude` flag to the dispatch path unguarded. Gate it on a cached parse probe
  (`claude -p <flag> <value> </dev/null`, read the error; `govern::claude_flag_parses`), never on a
  `--help` grep (it misses hidden flags) or a version compare: a version string reports what shipped,
  not what this binary supports, and the probe reports the thing you actually need. Give the gate an env kill switch, and expose a
  `_GOVERN_<X>_SUPPORTED` pre-seed seam so the test suite can skip the probe (an unbounded probe on
  the dispatch path is also a hang risk, so bound it).
- Diff the workspace copy against the hub template before fixing a govern-script defect
  (`bash scripts/govern/sync-templates.sh --check`). The bug is often already fixed upstream, and a
  local-only fix silently forks the fleet from the hub.

---

## Rules that live in a dispatch-time gotcha instead of a just-in-time pack

The packs above are keyed on the ACTION being taken (editing any `*.sh` file, running `git`) and fire
at tool-call time regardless of which ticket is running. That model can't carry a rule that's
project-specific to a FILE rather than generic to an action — "this exact module has this exact
quirk" — and it can't reach the moment a worker is DISPATCHED, before it has touched anything at all.

`### <title>` entries in `CLAUDE.md` or `learnings.md` (root or sub-repo) tagged with a `**Paths:**`
line (space-separated globs) close that gap instead: `govern::gotchas_in_file`
(`scripts/govern/lib/common.sh`) matches a ticket's named files against every tagged entry in the
ROOT `CLAUDE.md`/`learnings.md` and in each SUB-REPO's own copies, and `scripts/govern/gotchas-for-paths.sh`
surfaces every match for the worker to read as its own first step, before it touches anything: a
sub-repo's own `CLAUDE.md` is never auto-loaded by a worker (its cwd at session start is the
meta-repo worktree root), so this is the only channel that reaches it at all. Match is dir-boundary,
either direction, same rule the flow-staleness
heads-up already uses for `**Paths:**` in `.claude/shiploop/validation/flows.md` — one convention,
three consumers. An entry with no `**Paths:**` line is invisible to this mechanism and costs nothing;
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
- `kill`: acted on only when the ticket carries a `Flow:` id (the validations kill loop), files a removal ticket for that flow and closes the escalation.
- `approve-all` / `move-back` / `decide-later`: acted on only when the entry also carries a `- **Kind:** externalize-review` line, ignored on any other entry.

`- **Make this a rule?:**` answered with non-empty, non-negative text is appended to `preferences.md`.

---

## Lessons that apply to any workspace

- **`cmd &` inside a `run_in_background` call detaches with no completion notification.** The tool
  tracks the shell it started, and that shell exits at once, so the real work finishes unobserved and
  nothing wakes the session. Run the command itself as the background call, or in the foreground with
  an explicit `timeout`.
- **The sync-templates marker lives only in the main checkout.** In a worktree, `sync-templates.sh
  --check` reports "no marker", and re-marking there discards the drift the marker was tracking. Run
  sync commands from the main checkout.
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

## A product built inside the workspace

A product never writes `queue/tickets.md` from its runtime: it records its own events in its own state, and an operator decides what becomes a ticket and files it with `file-ticket.sh`.
The governor refuses (exit 12) to commit a queue file it finds dirty, so a stray write blocks bookkeeping instead of riding along in a resolve commit.
A sub-repo that runs long-lived processes from its main checkout declares `GOVERN_RUN_PROBE`, and turns on `GOVERN_POST_MERGE_SYNC` only together with a probe. The probe reads a durable open-run marker, never only the process table.

## Workspace-specific notes

_(append your own architecture notes, provider gotchas, and rule rationale below)_
