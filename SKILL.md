---
name: shiploop
description: Runs a product's git repos as one Claude Code workspace with worktrees per task, workers you steer (each a single-item session run as a subagent) that implement the work you name and stop at an open PR, a learnings digest, and the ability habit (a need met twice becomes a script, skill or scoped rule). A new workspace starts on the thin profile; each other component switches on with one setting. Use when working in or scaffolding a shiploop workspace (root has scripts/lib/workspace.sh). Scaffold via /shiploop:setup.
---

# shiploop — self-improving multi-agent harness

## What it is

A workspace root holding N independent git repos as sub-folders — each its own remote, PR queue, CI
— where the root is *also* its own git repo holding config, cross-cutting scripts, the ticket queue,
the governor, and shared AI context. A self-improving multi-agent harness sits on top (worktrees +
tickets + governor + hooks): a worker is a trim, single-ticket session, one per ticket, dispatched
as a `worker` subagent whose model comes from the session's family, the advisor naming another
model per dispatch when the work needs it (no automatic escalation); every
resolved ticket promotes a durable lesson into the git-tracked `CLAUDE.md`.

Example shape: `your-workspace/{api,console,website}/` (three sub-folders, each its own git
repo) and a script launcher at the root.

**The root uses ONE package manager** — npm/pnpm/yarn/bun (`ROOT_PM` in `scripts/lib/workspace.sh`,
default `npm`). Root `package.json` holds only thin aliases that run the plugin's scripts through
`scripts/lib/hub-resolve.sh`, so `npm run dev` / `pnpm dev` / `yarn dev` all run the same PM-agnostic bash — `ROOT_PM` only picks the CLI you type
and what `doctor` checks. Each sub-repo keeps its own PM independently. Rule: never mix two PMs at
the root (a stray second lockfile diverges from the real one); root `.gitignore` ignores the
off-PM lockfiles.

## Install profile: thin and full

`SHIPLOOP_PROFILE` in `scripts/lib/workspace.sh` picks which components run; each component's own
switch overrides it (`templates/lib/profile.sh` holds the table, the hook runner and
`workspace-lib.sh` resolve it, and a hook whose component is off exits before it starts).

| Component | Switch | thin | full |
|---|---|---|---|
| Worktrees (worktree:new/rm/reap/status, port slots, SessionEnd cleanup) | `SHIPLOOP_WORKTREES` | on | on |
| Learnings digest | `SHIPLOOP_LEARNINGS` | on | on |
| Ability habit (an `[ABILITY]` note on a repeat; doctor's never-used list) | `SHIPLOOP_ABILITY_HABIT` | on | on |
| Model profiles | `SHIPLOOP_MODEL_PROFILE` (unset = passthrough) | on | on |
| Child-usage line | `GOVERN_CHILD_USAGE_LINE` | on | on |
| Background-task hold | `GOVERN_BG_LEDGER`, `GOVERN_BG_WAIT_GUARD` | on | on |
| Workers (filing, dispatch, gates, packets, worker agents, resolve/ship/merge, report capture, the worker-spawns-worker deny) | `SHIPLOOP_WORKERS` | on | on |
| Router posture (the reminder, the guard's nudges) | `SHIPLOOP_ROUTER_POSTURE` | off | on |
| Stop bookkeeping | `SHIPLOOP_STOP_BOOKKEEPING` | off | on |
| Rule packs by hook (thin uses native `.claude/rules/shiploop-*.md` for the path packs) | `GOVERN_RULES_ON_TOUCH` | off | on |
| Steer report | `SHIPLOOP_STEER_REPORT` | off | on |
| Escalations | `GOVERN_SESSION_RECONCILE` | off | on |
| Spend record | `SHIPLOOP_SPEND_AWARENESS` | on | on |
| Lesson pipeline | `SHIPLOOP_LESSONS` | off | on |
| Main-checkout check | `SHIPLOOP_MAIN_CHECK` | off | on |
| Post-merge gate (checks the merged tree before the merge) | `GOVERN_POST_MERGE_GATE` | off | as configured |
| Externalize lane | `GOVERN_EXTERNALIZE_LANE` | off | as configured |
| Worktree bootstrap | the file `scripts/lib/worktree-bootstrap.sh` | absent; worktree:new prints the install commands | as configured |

A new install writes `thin`; a workspace.sh with no profile line is full, so every workspace set up
before profiles runs as it did. Always on, no switch: locks, the hook runner, `doctor`, the
`lookup`/`investigator` agents, the deep-research workflow, `/shiploop:compress`. Plugin agents load
in every session whatever the profile (Claude Code has no per-workspace agent switch); a component
being off means no hook or seed points at it. The thin seed `CLAUDE.md` carries the ability habit and
no advisor posture; the full seed is the advisor seed.

## When to use this pattern

Use when: services deploy on independent cadences · you want to scope contractor access to one
sub-repo · you want full product context while editing one slice, with an agent working the tickets
you name semi-autonomously · you want cross-stack QA without coupling code.

Don't use when: all services deploy together (Turborepo / single repo) · sub-repos share code daily
(N git remotes make sharing painful) · too early for the abstraction cost.

If unsure, default to a single repo or Turborepo — meta-repo is a deliberate, opinionated choice.

**N=1 is fine** — ticket queue, governor, worktrees, and lesson-accretion pay for themselves on one
repo. Fastest first taste: `/shiploop:setup` beside an existing repo — the workspace wraps it in
place (nothing in the repo moves) and you can dispatch a worker on it the same day.

## Operating commands (once installed)

Examples use `npm run` (default `ROOT_PM`); substitute `pnpm <script>` / `yarn <script>` /
`bun run <script>`.

| Command | Purpose |
|---------|---------|
| `npm run dev` | Boot all sub-repos; tee output to `logs/<name>.log`. `-- --only a,b` to scope |
| `npm run dev:<name>` | Boot one sub-repo |
| `npm run doctor` | Health audit: tooling, env files, ports, sub-repo presence (+ project `doctor-extra.sh`) |
| `npm run sync` | Pull/rebase every sub-repo onto its origin `main`, pruning dead branches |
| `npm run worktree:new -- <slug>` | Allocate a slot; create isolated worktrees on branch `<slug>` |
| `npm run worktree:rm -- <slug>` | Clean up + remove a worktree, free its slot |
| `npm run worktree:status` | Slot table (`-- --gc` prunes orphans) |
| `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` | The front door: runs the gates (`govern:pre-dispatch`, one verdict line `proceed` / `skip: <reason>` / `refuse: <reason>`), cuts the packet (`govern:dispatch-packet`), prints the verdict, the ticket and the exact `Agent` call; `--role <worker\|worker-retry>` under a model profile. `--over <N>[,<N>]` (with `--why "<their words>"`) records that the operator chose this over tickets you had put first, `--suggested` that they took your list; `--again` lets a ticket with a live worker through |
| `npm run govern:status` | What is running now: active workers, their age and pending background tasks, under the recorded focus area |
| `npm run govern:focus` | What the operator cares about: the focus, leanings and declined leans in `queue/focus.md`, every pick they made over your list in the last 60 days, and the last ten picks. Read it before proposing a leaning |
| `npm run govern:spend` | What sessions and tickets have cost: last 7 and 30 days, the five most expensive tickets, CI wait share and retry rate, each with its window and inputs; `-- --ticket <N>`, `-- --json` |
| *(say "work on \<tickets\>")* | Dispatch a `worker` subagent for ticket N and pipe its JSON report onward (see Dispatch below) |
| `npm run govern:resolve -- <N>` | Reads the worker's report from `governor/reports/<N>.json` (or JSON on stdin): awaits CI, merges, lands the resolution and deletes the queue block |
| `npm run govern:trim` | Evidence-based CLAUDE.md compression detector alone: classifies every over-budget block, never edits the file |
| `npm run validation:record -- <N>` | Record durable, git-tracked validation evidence for ticket N at `.claude/shiploop/validation/ticket-<N>-<slug>.md` |
| `npm run validation:find -- <path\|word>` | List existing validation records worth reading before verifying the same thing again, and whether each still holds at HEAD |
| `/shiploop:validated <N>` | The interactive twin of `validation:record`: you gather and state the evidence, the script writes it |
| `npm run govern:ticket-set -- <N> <Label>` | Set one field of one ticket (value on stdin) under the queue lock, then commit and push it; the supported way to edit a ticket |
| `npm run govern:externalize` | File open low-severity tickets as public good-first-issues and drop them from the queue (no-op until `GOVERN_EXTERNALIZE_REPO` is set) |
| `/shiploop:compress` | Move mechanically-triggered `CLAUDE.md` rules into just-in-time rule packs (no rule is deleted) |

**Pass args/flags after the script with `--`** — npm/pnpm need it or they swallow the flags; yarn
classic tolerates it either way. Bare verbs are fine without it.

## Parallel worktrees (the isolation primitive)

**Any task that will touch code starts with `npm run worktree:new -- <slug>` and `cd` into it.** The
main checkout is read/plan/main-branch-ops only — never edit code there. Each worktree is isolated:
own branches, dev stack, ports, SessionEnd cleanup.

- Worktrees live at `$WORKTREE_BASE/<slug>/`, gitignored under the workspace root by default (`.wt/`)
  so a worker's Read/Write/Edit there stay covered by the workspace's own directory grant; an
  explicit sibling base still works but needs the workspace trusted once (`doctor` says so).
- A slot **registry** (`.worktrees/registry.json`, mkdir-locked) assigns each worktree a slot number.
  **Ports offset by `slot × 10`** (set in `worktree.env`, consumed by `dev.sh`/`doctor.sh`/hooks) — N
  stacks run at once without collisions.
- The **meta-repo worktree is detached at `main`** — coordination files (CLAUDE.md, queue/tickets.md,
  learnings.md, scripts/) commit directly to main in the main checkout, never branched. Only sub-repo
  code gets a feature branch.
- Per-worktree project setup (deps, codegen, DB pointer, per-slot namespace) lives in the optional
  `scripts/lib/worktree-bootstrap.sh` hook — `new.sh` calls it; the mechanism stays project-agnostic.
- Clean up with `npm run worktree:rm -- <slug>` after PRs merge (runs the project's
  `session-cleanup.sh` first, then removes trees and frees the slot).

**Main checkout stays on `main`, every repo, always.** `check-main-on-main.sh` (SessionStart hook)
warns on drift.

## Ticket queue

A durable, file-based backlog the whole harness reads.

- **`queue/tickets.md`** — work items only. Each is its own numbered `## #N — Title` block (Severity
  / Where / Observed / Fix direction / Done when / Ref). **Numbers are stable IDs while open** — never
  renumber an open ticket (in-flight PRs reference it). Gaps from deleted tickets are expected.
- **Scope-isolated to two things: the PROJECT + the HARNESS** (this workspace's sub-repos, and
  meta-repo mechanism — `scripts/`, `governor/`, `queue/`, hooks, config). Anything external (a
  bolt-on tool/skill invoked from this terminal) must never file here — its own tracker instead. A
  ticket that turns out to be external tooling is deleted, not worked.
- **`tickets-parked.md`** — defer a ticket by moving it here; the governor ignores it. Independent
  serial numbering (renumber to destination max+1 when moving).
- **Resolved = a fix PR is OPENED** (not merged). DELETE the entry the same session the PR opens,
  referencing the PR# in the deletion commit. Promote any durable lesson first — root-worthy via
  `lessonPatch`, sub-repo-scoped by editing that sub-repo's own `CLAUDE.md` inside the PR.
- **Close-out discipline** — when the PR opens: promote the durable lesson, delete the entry, then
  sweep the session diff for newly-discovered gaps (fold into open tickets by default; mint a new
  number only for independently dispatchable work).
- **Placement gate on `lessonPatch`** — root `CLAUDE.md` is re-sent every turn of every
  session, so a lesson that is really one sub-repo's internals permanently taxes sessions that never
  touch that sub-repo. `land-resolution.sh` doesn't trust the reporting worker's placement claim: it
  re-derives scope from the lesson text itself (`govern::lesson_placement` in `lib/common.sh`) and
  redirects — committing straight into `<sub-repo>/CLAUDE.md` — ONLY when exactly one sub-repo is
  referenced as a path, no second sub-repo is named anywhere in the text, and no cross-cutting signal
  (governor / workspace.sh / meta-repo / …) is present. Any less clear-cut case stays at root; either
  outcome is logged for audit.
- The **Stop hook** (`ticket-sweep-reminder.sh`) fires once at the end of a code-touching session
  (marker-gated on session_id, honors `stop_hook_active`) reminding you to file/delete tickets.
  Read-only sessions stop silently.

Learnings routing (queue vs CLAUDE.md vs learnings.md vs project memory) follows the workspace's own
root `CLAUDE.md` — that file auto-loads every session; this skill doesn't restate its table. Bar
either way: would knowing this save a future session 5+ min?

## Dispatch, natural language onto the session lane

There is no `/govern` command, and there is no always-on loop behind it either. Dispatch runs
inside YOUR session, one ticket at a time; the gates and the landing are scripts, and only the worker runs in a model session of its own:

1. `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` is the front door; `govern:pre-dispatch` and
   `govern:dispatch-packet` are its internal steps; the spawn hook cuts a packet as the fallback when
   a worker is spawned directly. It runs every pre-spawn gate (the scripts own the list), prints the
   verdict (`proceed` / `skip: <reason>` / `refuse: <reason>`) and, on `proceed`, the exact `Agent`
   call. The type is the role: the session's family decides the model (the plugin's model-router mod,
   see CONFIGURATION.md), a retry is `subagent_type: "shiploop:worker-retry"` (`--role`), and `--model` names a
   different model for that one dispatch. Nothing escalates the model automatically.
2. On `proceed`, dispatch `Agent(subagent_type: "shiploop:worker")` with the printed call. The plugin
   serves the worker, and Claude Code ignores `permissionMode` in a plugin agent
   (code.claude.com/docs/en/plugins/components, "Frontmatter fields in plugin agents"), so a worker
   runs in the permission mode of the session that dispatched it: run the advisor session in
   bypassPermissions or auto, or every worker tool call stops to ask. A worker spawned
   directly with no fresh packet gets one cut by the hook, and the advisor receives the ticket's
   proposed solution and done-when as context at spawn time. The only refusal is a pre-dispatch gate
   verdict (dependency unmerged, failure streak, drift), shown verbatim. The worker's whole doctrine is
   `.claude/agents/worker.md`; the packet adds the ticket data and the operator's standing rules. It
   implements the ticket's proposed solution and returns a JSON report: it never merges and never
   touches `queue/tickets.md`. A question only the advisor can answer goes to it as a `SendMessage`.
3. `npm run govern:resolve -- <N>`, run in the background (it waits on CI; the session is notified when
   it finishes), reads the worker's report (`governor/reports/<N>.json`), awaits CI, merges, lands the
   resolution and deletes the ticket's queue block, printing the worker's `doneWhen` verdicts beside
   the ticket's Done-when clauses first.

Named dispatch is the only front door: you name the ticket, the pipeline works exactly that one, with
every gate on. There is no backlog sweep and no grind-until-empty loop.

| You say | Run |
|---|---|
| "work on 414" | `govern:dispatch 414` → dispatch a `worker` subagent → `govern:resolve 414` |
| "work on 414 156 234 235" | the same three steps, once per ticket, in severity order, sequential, there is no fan-out |

These differ **only in selection and count**, there is no concurrency knob left to reach for.
**Do not re-implement the pipeline in-context**, driving a worker by hand instead of through the
gate/dispatch/land steps is the anti-pattern this design replaces; if `pre-dispatch-check.sh`
returns `skip`/`refuse`, or `resolve-ticket.sh` exits non-zero, report why, don't take over.

Dispatch requires a live session: a worker is a subagent, not a separate process, so there is no
headless or unattended path.

**Autonomy is a ladder — observe → pr-only → auto**, set by `GOVERN_AUTONOMY` in
`scripts/lib/workspace.sh`. A new workspace starts on **pr-only** (setup writes another rung only when the operator says so): workers open normal PRs but
`resolve-ticket.sh` never merges them. In **observe**, workers push a `ticket-<N>` branch but open
the PR as **draft**. **auto** needs both `GOVERN_AUTONOMY=auto` (global rung) *and* the repo listed
in `GOVERN_MERGE_REPOS` (per-repo allowlist, empty by default), only then does that repo's tickets
auto-merge on green CI. Graduate one repo at a time. (Absent/empty `GOVERN_AUTONOMY` resolves to
`auto` for backward compat.)

- **Per ticket:** `pre-dispatch-check.sh` gates it → a worker runs in a fresh `ticket-<N>` worktree →
  it implements + validates + opens a PR and returns a JSON report → `resolve-ticket.sh`, for an
  auto-merge repo, awaits CI and merges on **green-or-no-checks** → deterministic `queue/tickets.md`
  bookkeeping via `land-resolution.sh` (the worker never writes it). Human-merge (PR-only) repos stop at
  the open PR.
- **Two co-located tickets run as two dispatches, one worker each.**
  `pre-dispatch-check.sh` prints a non-blocking `[overlap]`/`[overlap-dir]` nudge when an OTHER
  open ticket shares a measured file (or, weaker, a directory) with the one you named; there is no
  action to take on it beyond working both tickets, one at a time, through the normal dispatch.
- **Escalation reconcile runs at SessionStart, not at dispatch time.** `session-reconcile.sh` applies
  any answered escalations and regenerates `governor/pending-escalations.json` the moment a plain
  session starts, so `pre-dispatch-check.sh` never has to. Run it by hand with
  `npm run govern:escalations-apply` / `npm run govern:escalations-emit` if you don't want to wait
  for the next session.
- **Worker autonomy:** `bypassPermissions` scoped to throwaway worktrees; a worker inherits the
  project's hooks. The doctrine in `worker.md` defines the **hard-stops** (destructive git; prod data /
  destructive schema / secrets) that make a worker **park + escalate** instead of acting, and
  `governor/preferences.md` carries the operator's standing rules into every packet once an answered
  escalation has added one.
- **Always ends:** a worker is bounded by its agent definition's `maxTurns` (a stop that keeps its context, resumed only by the advisor's decision), and the fleet monitor tells the advisor about a silent or repeatedly failing subagent of any type (`GOVERN_WORKER_ALERTS`). Across attempts,
  `GOVERN_MAX_TICKET_FAILS` (default 2 consecutive failed/timed-out/budget-exceeded dispatches) makes
  `pre-dispatch-check.sh` file an escalation and skip re-spawning instead of retrying forever.
- **Progress-preserving:** only a cleanly-landed worktree is torn down (by `resolve-ticket.sh`);
  failed/parked worktrees are kept, and a re-dispatch adopts one with `worktree:new -- <name> --adopt`.
  A re-run of `govern:ship` reuses the ticket's open PR; nothing skips a worker because a PR exists.

**Escalations, surface and answer them whenever `pending-escalations.json` is non-empty.**
1. Read `governor/pending-escalations.json` (kept current by `session-reconcile.sh` at every
   SessionStart). `count: 0` → nothing needed, just summarize.
2. Present **ALL** pending escalations in a **single batched `AskUserQuestion` call** (4 questions per
   prompt limit → one entry per question; `count > 4` → chunk into `ceil(count/4)` calls). For each
   entry use its `question` + `options`, and always include: **Do the work** (un-park → the ticket is
   dispatchable again), **Defer / keep-manual** (moves to `tickets-parked.md`), **Keep open** (decide
   later). Batch every escalation from one sweep into one ask, don't fragment it across turns.
3. Write the answer directly into `governor/escalations.md` under that `### #N` entry: fill in its
   `- **Answer:** "<their words>"` and `- **Disposition:** <token>` lines (`<token>` = `do-the-work`
   | `defer` | `mitigated` | `keep-open`); the exact field contract is documented in
   `CLAUDE-APPENDIX.md`. The next SessionStart applies it automatically, or run
   `npm run govern:escalations-apply` yourself to apply it immediately.

## Hooks (deterministic session scaffolding)

Registered by the plugin in `hooks/hooks.json`, each through `templates/lib/hub-resolve.sh --hook`:
outside a shiploop workspace (no `scripts/lib/workspace.sh` at or above the session's directory) a
hook exits at once with no output, and while the workspace's own `.claude/settings.json` still
registers that hook's copy (a workspace the one-time migration, `templates/migration/migrate.sh`, has
not reached yet) the plugin's hook stays silent so nothing fires twice. The hooks:
Each hook belongs to a component of the install profile (above); the runner skips a hook whose
component is off.
- **SessionStart:** `learnings-digest.sh` (inject newest `learnings.md` entries, nothing if none) ·
  `focus-digest.sh` (the operator's focus and leanings from `queue/focus.md`, and how to rank by them) ·
  `check-main-on-main.sh` (warn on drift) · `session-reconcile.sh` (apply answered escalations and
  regenerate `governor/pending-escalations.json`; the stale-queue warning) · `model-family-line.sh`
  (under a model profile, print the family and its models, highest first) · `ability-habit.sh` (the
  first session after setup is asked to offer one repeated action as a script or skill) · optional
  project drift check.
- **SessionStart (compact):** `rules-rearm.sh` (after a compaction the session gets the rules of
  `rules-on-touch.sh` and `claudemd-on-touch.sh` again on its next touch; no switch).
- **UserPromptSubmit:** `focus-digest.sh` (prints again only when `queue/focus.md` changed since this
  session last saw it) · `router-posture-reminder.sh` (prime delegate-heavy-work-to-a-child posture
  once per session) · `child-usage-line.sh` (a prompt carrying a `<task-notification>` from a
  background child gets its usage line).
- **PostToolUse (Bash|Monitor):** `bg-task-ledger.sh` (record each background launch for the wait
  guard; subagent calls only).
- **PostToolUse (Agent):** `child-usage-line.sh` (one usage line per child: type, model, turns,
  tokens).
- **PostToolUse (Bash|Edit|Write|MultiEdit):** `ability-habit.sh` (the same command run three times,
  or the same file edited six times, adds one `[ABILITY]` note per session; never blocks).
- **PreToolUse (Read|Bash, and Agent with a longer timeout, since cutting a packet may create a
  worktree):** `router-posture-guard.sh`. Workers: it DENIES a worker spawning another worker and
  prepares a worker spawn's packet, naming a worker already live on the ticket and saying so when no
  packet came out (`SHIPLOOP_WORKERS=0` turns both off). Router
  posture: it adds the fan-out count, the ticket-route line (`GOVERN_TICKET_ROUTE_GUARD=0`), and the
  verify-filter and inline-work advisories (`SHIPLOOP_ROUTER_POSTURE=0` silences them all).
- **PreToolUse (Write|Edit|Bash):** `rules-on-touch.sh` (deliver the rule pack for the surface being
  touched, so a rule that only matters while editing a shell script is not resident in `CLAUDE.md`
  for every session that never opens one; advisory only, once per agent, at most 2 packs per call, kill switch
  `GOVERN_RULES_ON_TOUCH=0`). It deliberately fires in workers too: a worker loads the main checkout's root
  `CLAUDE.md`, not its worktree's copy, the appendix or a sub-repo's `CLAUDE.md`, and a pack carries
  text that lives outside the root file, at the moment of the touch. A workspace adds its own packs in `scripts/rules-on-touch.local.sh` without editing the
  template. A path pack whose native copy (`.claude/rules/shiploop-<pack>.md`, what a thin install
  gets) is in the workspace is left to Claude Code, which loads it when a session reads, writes or
  edits a matching file.
- **PreToolUse (Read|Edit|Write|MultiEdit|NotebookEdit):** `claudemd-on-touch.sh` (a file under a
  worktree base that sits outside the workspace root gets no sub-repo or directory `CLAUDE.md` from
  Claude Code, so the hook emits each one on the file's path once per agent, top-down, and again
  when the branch changed it; a file under `$CLAUDE_PROJECT_DIR` is never served, and a file read only
  through Bash is not seen). `govern:trim --targets` lists every file a session loads with its budget,
  `--loaded` reports what recent sessions loaded, `--audit` proves a compression lost no rule.
- **PreToolUse (*):** `advisor-steer-guard.sh` (the steer report: one fact line per message the
  advisor sends a worker, carrying that worker's own count; `SHIPLOOP_STEER_REPORT=0` silences it).
- **Stop:** `ticket-sweep-reminder.sh` (reconcile tickets once per code-touching session) · `session-spend.sh` (append the session's spend row to `governor/session-spend.jsonl`).
- **SubagentStop:** `agent-progress-guard.sh` (a child that stops while a background task it started
  is still unreported is held until the task finishes) · `worker-report-capture.sh` (write the
  worker's structured JSON report to `governor/reports/<N>.json`).
- **TeammateIdle:** `agent-progress-guard.sh` (the same wait guard, reason to stderr).
- **SessionEnd:** `worktree/session-end-cleanup.sh` (kill the servers listening on this worktree's
  stack ports, then project cleanup; in the main checkout the servers go only with the last session
  open there, and `/clear` or a resume ends nothing).

## CLIs and MCPs — built for autonomy

- **External tools are CLIs, not MCP servers, wherever possible** — Claude shells out (`gh`, `git`,
  cloud CLIs, `scripts/*.sh`); those auth CLI-side once and never prompt mid-session. Reserve MCP
  (registered only in the root `.mcp.json`) for things with no good CLI, authed via env-var expansion
  (`${TOKEN}`).
- **MCP servers always at the workspace root.** Never `claude mcp add` from a sub-repo.
- Governor workers run as `bypassPermissions` subagents in throwaway worktrees: safety comes from
  doctrine hard-stops + the merge allowlist, not interactive prompts.

## Anti-patterns

The scaffolded workspace `CLAUDE.md` (auto-loaded every session) carries the enforced list: MCP-at-
root, `cd`-before-commit, no shared-branch assumption, verify-repo-before-destructive-git,
allowlisted-first-merge, `.env.example`-is-the-contract, one-PM-at-root, main-only-in-main-checkout,
tear-down-stack-on-PR, workers-never-write-tickets, driver-never-reads-source. This skill doesn't
restate it — see that file.

## Cross-stack discipline

1. `npm run worktree:new -- feat/foo`
2. Make changes per sub-repo
3. `cd <sub-repo> && git add … && git commit … && git push -u origin HEAD`
4. `gh pr create` per changed sub-repo
5. Track sibling PRs together; merge allowlisted repos first, state the order in each PR.

PRs land independently — don't expect atomicity.

## Setup / upgrade a workspace

Invoke **`/shiploop:setup`**. Detects the mode (`wrap.sh --detect`), idempotent:
- **Inside an existing repo (beside, the default):** `cd your-project && /shiploop:setup`. Nothing in
  the repo moves: `templates/lib/wrap.sh --beside` creates `<parent>/<name>-workspace/` (the usual
  layout, `git init`) with `<name>` inside it an absolute symlink to the repo, gitignored as
  `/<name>`, and writes the workspace path to `<repo>/.git/shiploop-workspace` (inside `.git`, never
  tracked) so a session opened in the repo gets one SessionStart line naming the workspace. Every
  script joins `$ROOT/<repo>` through the link, so worktrees are linked worktrees of the real repo
  and PRs go to its own remote. Claude Code resolves the link before its working-directory check, so
  the untracked `.claude/settings.local.json` grants the repo's physical path in
  `permissions.additionalDirectories` (applied once the workspace folder is trusted). Rollback removes only the workspace folder and
  the pointer.
- **Inside an existing repo (wrap, when picked):** the folder stays where it is and becomes the
  workspace root; the repo's contents move into a `<name>/` subfolder under it, so the `cd` path is
  unchanged and the repo's files now sit one level down. Same script: fail-closed preflight →
  rename-only move → byte-identical verify → scaffold with the repo pre-registered → final verify,
  with a `trap` rollback and a manifest-based `.wrap-undo.sh` written first and removed only once
  verified.
- **Fresh folder:** detects sub-repos (`.git/` folders), ports, dev commands and the root PM, shows them with what it learned about the project, and asks one question; writes
  `package.json` (every harness key runs through the resolver; `test:<repo>` runs a repo's detected
  test command and, with one repo, `test` runs it, each added only when absent), `.gitignore`, `scripts/lib/workspace.sh` (with
  `SHIPLOOP_PROFILE="thin"`, or `full` when chosen), the bootstrap `scripts/lib/hub-resolve.sh`,
  one-line `.githooks` stubs, seeds `queue/tickets.md`/`learnings.md`/`CLAUDE.md` (rendered with the
  repo's name and its detected dev, test and run commands; the workspace takes the name of its one
  repo), the native path rules in thin; writes `.claude/settings.json` (env keys; this machine's paths go to the untracked `.claude/settings.local.json`; no
  hook entries); optionally installs + runs doctor. No mechanism file is copied: the plugin serves them.
- **Existing meta-repo (bump):** `/shiploop:update` converges the seeds and config, and once retires
  the copied mechanism files an older scaffold installed (`templates/migration/migrate.sh`: unedited
  copies deleted, edited ones parked in `.shiploop/overrides-pending/`, `--dry-run` first).
  A workspace extends shiploop only through the seams CONFIGURATION.md's "Specialize" section lists
  (`scripts/lib/workspace.sh`, its own hooks, its dispatch gate and the rest); `.shiploop/overrides/`
  holds a local fix to one plugin file on its way upstream.

## Tradeoffs

**Costs:** N git remotes multiply every PR/CI/branch op; silent cross-stack contract breaks (no
shared-types hedge by default); custom tooling with no community ecosystem; the governor consumes
real tokens and can open billable resources — bounded but not free.

**Gains:** independent deploy cadences without losing cross-product context; bounded file trees with
full product visibility; parallel agent work without merge conflicts; one home for MCP config +
shared scripts; tickets a session can dispatch semi-autonomously.

Migrating meta-repo → Turborepo is only worth recommending once independent-deploy pain is concrete.

## What the templates install

The templates carry the governor's core pipeline (named dispatch → spawn worker in a worktree →
open PR → green-or-none auto-merge → deterministic bookkeeping → escalations). They also install:

- **Monotonic ticket numbering.** `land-resolution.sh` allocates new numbers above the persisted
  high-water mark in `governor/.ticket-seq`, so deleting the top ticket never recycles its number.
- **One owner per fact.** `templates/govern/lib/facts.sh` answers every "is this PR merged", "is CI
  green", "is this worktree in use" and "is this ticket resolved" question the scripts ask, and each
  dispatched ticket's worktree, branch and base live in one record in `.worktrees/registry.json`.
  A PR merges only when its base is the expected branch and its head is the worker's branch head.
- **Tolerant worker-report extraction.** The last balanced `{...}` object carrying `status` is pulled
  out of arbitrary text.
- **Main reconcile.** `preflight-main.sh` reconciles the root checkout onto `origin/main`; `npm run
  sync` runs it, and so does `npm run preflight:main`.

Workers are in-session subagents, so there are no per-run worker log files to scope.

`governor/improvements.md` is operator-maintained notes on harness friction; nothing proposes or
applies changes from it automatically.

## Skill location

The marketplace install, or a clone loaded with `claude --plugin-dir <clone>` and linked at
`~/.claude/skills/shiploop/` so npm scripts and git hooks find it outside a session. Templates for
everything above are under `templates/` — `lib/workspace.sh`
(config contract), `lib/workspace-lib.sh` (the helpers that read it), core workspace scripts,
`worktree/`, `govern/`, `governor/` (prompt scaffolds), `hooks/`, `seed/`.

The plugin serves the mechanism itself. Every plugin hook and every harness npm script runs through
`lib/hub-resolve.sh`, which finds the plugin at run time (`SHIPLOOP_PLUGIN_ROOT`, the live plugin
root, the install Claude Code records, the skills-directory link) and runs
`<workspace>/.shiploop/overrides/<path>` when that file exists, else the plugin's `templates/<path>`.
The workspace keeps its data and config, its own copy of `scripts/lib/hub-resolve.sh` (npm scripts
run outside any hook, so they need it to find the plugin), and any overrides. The plugin also serves
the read-only agents as `shiploop:lookup`, `shiploop:investigator` and `shiploop:investigator-retry`;
every guard that matches on an agent type accepts the plugin-scoped name beside the bare one.

A workspace session never edits the plugin dir: a local improvement to a plugin file is an override.
SessionStart deletes one that has become identical to the plugin's file and reports one that shadows a
newer upstream version or has not been pushed. `/shiploop:push` ports the overrides upstream through a
porter subagent and opens a human-reviewed PR; it never merges.
