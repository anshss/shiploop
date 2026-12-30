
<p align="center">
  <img src="assets/shiploop-readme-header-8b.png" width="880" alt="Shiploop">
</p>

<p align="center">
Shiploop is a harness for Claude Code that makes you build faster.  <br> 
Shiploop gives each task the right model, context, and execution path so Claude can ship more work with less wasted effort.
</p>

## Get Started

Install the plugin once. `/shiploop:setup` and the rest then appear in every session:

```
/plugin marketplace add anshss/shiploop
/plugin install shiploop@shiploop
```

Or run it from a clone: start sessions with `claude --plugin-dir <clone>`, and link the clone at
`~/.claude/skills/shiploop` so a workspace's npm scripts and git hooks find it outside a session:

```
git clone https://github.com/anshss/shiploop.git ~/code/shiploop
ln -s ~/code/shiploop ~/.claude/skills/shiploop
```

Then set it up on a project, once per project:

```bash
cd ~/code/your-project && claude   # then run: /shiploop:setup
```

Setup adapts to the folder. A folder that holds your repos, or an empty folder, becomes the
workspace root. Inside a single existing repo, the default leaves the repo exactly where it is: the
workspace is a new folder beside it, `<name>-workspace/`, with the repo linked in as its sub-repo;
nothing in the repo's files moves and nothing is committed to it. You then open Claude in the workspace
folder, and the pull requests it opens go to the repo's own remote. Wrapping is the other choice, made
only when you pick it: the folder becomes the workspace root and **the repo's contents move into a
`<name>/` subfolder under it**, still its own Git repo with its history verified byte for byte; tools
that pointed at the repo's files by their old location need the subfolder added, and a `.wrap-undo.sh`
is written first. Either way any failure rolls back.

Setup reads the repo first (its `CLAUDE.md`, README, deploy config, CI and recent history), then shows
one short summary: the repos, ports and commands it found, what it learned about the project, and the
defaults (`pr-only` autonomy, no workspace remote, the thin profile, two git hooks, which you can
leave out). It asks one question, "Set it up as shown?", and you change anything by saying it in plain
words. A `CLAUDE.md` you already have keeps its content, and setup adds its own marked section at the
end.

## What a new workspace runs

A new workspace starts on the **thin** profile:

| Component | What it does |
|---|---|
| Worktrees | `npm run worktree:new -- <name>` gives a task its own checkout, branch and port slot; SessionEnd cleans up |
| Workers | a piece of work you write down goes to a worker, a single-item session run as a `shiploop:worker` subagent: it implements the work in its own worktree, can stop to ask you a question, and ends at an open PR for you to review |
| Learnings | the newest dated entries in `learnings.md` open every session |
| The ability habit | a need met twice becomes a script, a skill or a scoped rule; the plugin points out a command or an edit that keeps repeating, once per session, and `npm run doctor` lists the workspace's own scripts, skills and commands that nothing calls and no session ever used |
| Model profiles | with `SHIPLOOP_MODEL_PROFILE` set, each subagent role runs on that model family's model for it |

Path-scoped rules land in `.claude/rules/`, which Claude Code loads natively when a session touches
a matching file. Everything else is off until you switch it on with one line in
`scripts/lib/workspace.sh` (the switches are listed there, commented):

| Switch | Turns on |
|---|---|
| `SHIPLOOP_ROUTER_POSTURE=1` | the routing reminder and the guard's nudges (fan-out count, verify-filter, inline-work) |
| `SHIPLOOP_STOP_BOOKKEEPING=1` | the end-of-turn prompt to reconcile what the session found and resolved |
| `GOVERN_RULES_ON_TOUCH=1` | rule packs delivered by hook as a surface is touched, command-triggered ones included |
| `SHIPLOOP_STEER_REPORT=1` | a fact line per message the advisor sends a worker |
| `GOVERN_SESSION_RECONCILE=1` | escalations: reconcile at session start, emit and apply answers |
| `SHIPLOOP_LESSONS=1` | a worker report's lesson written into `CLAUDE.md` when its work lands |
| `SHIPLOOP_MAIN_CHECK=1` | a session-start warning when the main checkout leaves `main` |
| `SHIPLOOP_PROFILE="full"` | all of the above, plus the post-merge gate and the externalize lane as configured |

A workspace set up before profiles existed has no profile line and runs the full profile, as it
always did. `npm run doctor` shows which components are on. Every switch: [CONFIGURATION.md](CONFIGURATION.md).

## How shiploop works

You run ordinary Claude Code sessions to build your project. Work worth handing off gets written
down as a short numbered item, with the change it needs spelled out. You choose which items run and
in what order: dispatch is a call you make by naming items, never an automatic sweep.

How a named item ships, in one pass:

1. Each item gets a fresh worker, a session of its own in its own Git worktree. It reads only what it
   needs, makes the change, opens a pull request, and reports the result. Parallel items never collide
   or inherit each other's state.
2. Advisor-worker orchestration. Your interactive session acts as the advisor and delegates work to
   subagents, each on the model its role needs. A worker runs sonnet by default (the family's
   worker-role model under a model profile) and the advisor raises the model for a dispatch when the
   work needs it. A worker that cannot finish says why, and the advisor re-specifies the work. A worker
   can message the advisor mid-run, and the advisor steers it.
3. The workspace grows abilities from use: the ability habit turns repeated needs into scripts, skills
   and scoped rules, and with the lesson pipeline on, a finished worker's lesson lands in `CLAUDE.md`.

### Core Idea

- **The whole product in one place.** Multiple repos are driven as one workspace from a single
  terminal, and the sessions there cover the product, not only its code.

- **Advisor + workers.** One advisor session thinks and plans. Workers do the coding, each in its own
  git worktree, so parallel work does not collide. Work stays steerable: nothing runs that you did not
  name.

- **Abilities grown from use.** A need met twice becomes a script, a skill or a scoped rule; doctor
  shows the ones nothing ever used.

- **Persistent context.** Learnings carry across sessions, and a worker that stops leaves its notes
  in its worktree so a retry resumes instead of starting over.

- **Model orchestration.** Each subagent role runs on its model, and the advisor raises a dispatch's
  model when the work needs it.

- **Written down first.** Every piece of handed-off work is written to a file before it runs, so
  nothing is lost if a session dies.

- **Runaway protection.** A fleet monitor alerts the advisor to a subagent that goes silent or repeats
  a failing command, and a stopped worker's worktree is preserved so work can resume.

## Writing a work item

Ask your session to file it, or add a block to `queue/tickets.md` in this shape:

```
## #7 — Export button gives an empty file on an empty report

**Severity:** Medium
**Where:** `web/src/export.ts`
**Observed:** Exporting a report with no rows downloads a zero-byte file.
**Proposed solution:** Write the header row even when there are no rows.
**Done when:** An empty report exports a file holding the header row.
```

`**Proposed solution:**` is the change the worker makes, and dispatch refuses an item without it.
Then say "work on 7".

## Dispatch flow

You name the items, and the coordination happens almost entirely outside Claude. A check runs before
anything starts, and another step waits for CI, merges, and records the result. A model session runs
only for the work in between. Every dispatch checks the same gates: dependencies, base CI, upstream
changes, and recent failures.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
    <img src="assets/how-it-works-light.svg" width="880" alt="The shiploop loop: you name work items, and each one dispatches to a fresh worker in its own git worktree (sonnet by default with no model profile, the profile's worker-role model under one; raised per dispatch by the advisor), which opens a PR and waits for CI. A merge guard (allowlist + author/fork checks by default, the branch-pattern check opt-in via `GOVERN_MERGE_BRANCH_GUARD=1`) auto-merges green-CI PRs on opted-in repos, or leaves the PR for you on the default pr-only rung.">
  </picture>
</p>

- **Inside the worktree.** Branches are named after the item in every in-scope sub-repo; out-of-scope sub-repos stay detached and read-only. A worker starts from the plugin's worker definition and a packet written into its worktree: the item's text, the worktree path, each touched repo's `CLAUDE.md` path, and recorded gotchas and earlier validation records for the files it names. `governor/preferences.md` goes into the packet only once an answered escalation has added a rule to it. A retry also reads the notes the earlier attempt left in the preserved worktree. It can act without asking permission at each step, but only inside that worktree, on the branch it pushes, and only when the session that dispatched it runs in bypassPermissions or auto: the plugin serves the worker, and Claude Code ignores `permissionMode` in a plugin agent ([Frontmatter fields in plugin agents](https://code.claude.com/docs/en/plugins/components#frontmatter-fields-in-plugin-agents)), so a worker runs in its dispatching session's permission mode.

- **Hard stops.** A hard stop parks the item and reports why, and resolving the report prints it.

- **Harness improvement follows discipline.** Fixes to the mechanism itself go to `governor/improvements.md` through observe, propose, triage, and never auto-apply to safety rails. A workspace improves a plugin file as an override (`.shiploop/overrides/<path>`) and never edits the plugin dir; `/shiploop:update` pulls hub fixes in and `/shiploop:push` sends overrides upstream, always through a human-reviewed PR.

## Glossary

One noun, one meaning. Every page pairs a term with its definition on its first prose use, because none of these
words is exclusively ours: Factory's docs, for one, call their in-session delegated children "worker
agents". In shiploop they mean exactly this:

| Term | Definition |
|---|---|
| **work item** | One written-down piece of work: a numbered `## #N` block with its proposed change and its done-when. The code and file names call it a ticket (`queue/tickets.md`, `govern:ticket-set`). |
| **driver** | Your interactive Claude Code session, acting as the advisor. It decides what a change is, writes that down as the item's `**Proposed solution:**`, dispatches a worker to implement it, and steers that worker mid-run. It delegates reading and execution to children rather than bulk-reading product source itself. |
| **worker** | The one subagent type that takes a work item: `Agent(subagent_type: "shiploop:worker")`, working in a worktree it creates itself, ending at an open PR plus a JSON report (`resolved`, `parked` or `failed`). Only this type is ever called a worker, and item-shaped work goes only to it. |
| **subagent** | The platform's term for any Agent-tool child, the worker included. The other shipped types are `shiploop:lookup` (single-fact lookups), `shiploop:investigator` (multi-file diagnosis), `shiploop:worker-retry` (the worker on its one retry) and `shiploop:investigator-retry`; the plugin serves all of them under the `shiploop:` prefix. With no model profile their models are haiku, sonnet and opus; under `SHIPLOOP_MODEL_PROFILE` each runs on the profile's model for its role, capped at the session's own model. |
| **governor** | The script layer the plugin serves (`templates/govern/`, run as `govern:*` npm scripts). `govern:dispatch` is the front door: it runs `pre-dispatch-check.sh` (an item gets `proceed`, `skip:` or `refuse:`) and cuts the worker's packet; `resolve-ticket.sh` waits for CI, merges, and records the result in the item file. That path never calls a model. Deciding *when* to run it is the driver's job. |
| **profile** | `SHIPLOOP_PROFILE` in `workspace.sh`: `thin` (a new workspace) or `full` (every component; what a workspace with no profile line runs). Each component's switch overrides it. |

## Commands

| Command | What it does |
|---|---|
| `/shiploop:setup` | Scaffold or upgrade a workspace: from a folder of repos, or beside an existing repo, which stays where it is (moving it into a subfolder is a choice you make) |
| *(say "work on 42")* | Ship the items you name: natural language onto the session lane (`npm run govern:dispatch -- <N>[,<N>] [--model <id>]` → a worker → `govern:resolve`, which the advisor runs in the background), end to end |
| `npm run govern:focus` | What you said matters now, how you tend to choose, and the picks behind it. Say a priority in chat and it is written down; a guessed one is saved only when you say yes |
| `/shiploop:compress` | Compress this workspace's `CLAUDE.md` by moving mechanically-triggered rules into just-in-time rule packs, deleting none of them (operator-triggered, never automatic) |
| `/shiploop:update` | Converge this workspace's seeds, config and native rules with the installed plugin, and once move it off copied scripts (`workspace.sh` is never overwritten) |
| `/shiploop:push` | Send the workspace's overrides of plugin files to the hub as a human-reviewed PR, ported by a subagent (never auto-merges) |
| `/shiploop:validated <N>` | Record a work item as validated: the durable, git-tracked evidence summary at `.claude/shiploop/validation/ticket-<N>-<slug>.md` |
| `npm run validation:record -- <N>` | The script behind that record (also the one the resolve path calls on a passing autonomous validation) |
| `npm run validation:find -- <path\|word>` | List existing validation records worth reading before verifying the same thing again, and whether each still holds at HEAD |
| `npm run govern:ticket-set -- <N> <Label>` | Set one field of one work item (value on stdin) under the bookkeeping lock, then commit and push it; the supported way to edit an item |
| `npm run govern:externalize` | File open low-severity items as public good-first-issues and drop them from the local file (full profile; off until `GOVERN_EXTERNALIZE_REPO` is set) |

`npm run doctor` warns when your workspace lags the hub by N releases, and **fails** when root `CLAUDE.md` exceeds its context budget (`SHIPLOOP_CLAUDEMD_MAX_CHARS`, default 14000), since an over-budget file is a tax on every turn of every session.

### Fleet visibility

A worker is an in-session subagent with no pid of its own, so while one runs there is no process to
poll. `npm run govern:status` answers what is running by reading the newest session's subagent
transcripts: who is live, when it last called a tool, what background task it waits on, and what
state its branch's PR is in. The plugin monitor (`tools/fleet-monitor.sh`) raises the stuck-worker
alerts (silent or repeating the same failing command) as in-session notifications.

## Configuration

The operator knobs live in `scripts/lib/workspace.sh`: the profile, each component's switch, and
the rest, with defaults that keep a new workspace thin until you opt in. Some toggles are read
straight from the environment by the one script that uses them and are never seeded into
`workspace.sh`; those, with every default and reading site, are in
[CONFIGURATION.md](CONFIGURATION.md).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Everything the scaffolder installs lives under `templates/`; the slash commands under `commands/`; hermetic governor tests under `templates/govern/test/` (hub-only; the suite is not installed into a workspace).

## License

[Apache License 2.0](LICENSE). Includes an express patent grant and a
trademark reservation; redistributions must carry the [NOTICE](NOTICE) file
and state any changes made. Releases up to and including v1.15.1 were
published under the MIT license and remain available under those terms.
