
<p align="center">
  <img src="assets/shiploop-readme-header-8b.png" width="880" alt="Shiploop">
</p>

<p align="center">
Shiploop is a harness for Claude Code that makes you build faster.  <br> 
Shiploop gives each task the right model, context, and execution path so Claude can ship more work with less wasted effort.
</p>

## Get Started

Install the plugin globally once. `/shiploop:setup` and the rest then appear in every session:

```
/plugin marketplace add anshss/shiploop
/plugin install shiploop@shiploop
```
or 
```
git clone https://github.com/anshss/shiploop.git ~/.claude/skills/shiploop &&
bash ~/.claude/skills/shiploop/install.sh
```

Then set it up on a project, once per project:

```bash
cd ~/code/your-project && claude   # then run: /shiploop:setup
```

Setup adapts to the folder. A single existing repo is wrapped in place: moved into a subfolder while remaining a separate Git repo, with history verified byte-for-byte and your cd path unchanged. A folder of repos or an empty folder gets a new scaffold; existing workspaces are upgraded component by component without changing your config.

Add every repo related to your project to the folder. Shiploop detects sub-repos, ports, dev commands, and your package manager, asks all setup questions in one batch, then finishes setup. It never overwrites README.md, CLAUDE.md, config, or governor files without --yes, and creates .wrap-undo.sh before wrapping.

## How Shiploop works

You launch regular Claude Code sessions to build your project. What comes out of those conversations gets broken into short items called **tickets**, kept in one file, the **queue**. You choose which tickets run and in what order: dispatch is a call you make by naming tickets, not an automatic sweep through the whole queue.

How a named ticket actually ships, in one pass:

1. Each ticket gets a fresh worker, a single-ticket session in its own Git worktree. It reads only what it needs, makes the change, opens a pull request, and reports the result. Parallel tickets never collide or inherit each other’s state.
2. Advisor-worker orchestration. An interactive Claude session acts as the advisor and delegates work to subagents using the right model for each task. A worker runs sonnet by default (the family's worker-role model under a model profile) and the advisor raises the model for a dispatch when the work needs it. If a worker cannot finish, it reports why and the advisor re-specifies the work.
3. Memory improves over time. Resolved tickets leave short lessons in CLAUDE.md, which later sessions read so each new worker starts with what the system has already learned.

### Core Idea

- **Multi-repo workspace.** Multiple repos can be driven as one workspace from a single terminal.

- **Advisor + workers.** One advisor session thinks and plans. Workers do the coding, each in its own git worktree, so parallel work does not collide.

- **Persistent context.** Manages context across sessions, preserving learnings from failures and allowing retries to resume instead of starting over.

- **Model orchestration.** Matches work to the right model tier, with a higher-tier advisor session planning solutions and workers (sonnet by default, the profile's worker-role model under a model profile) handling implementation, raised per dispatch when the work needs it.

- **Deterministic work.** Identifies work that can be handled deterministically and skips the model when it can.

- **Task queue.** Every task is written to a queue file first, so work is not lost if a session dies.

- **Parallel exploration.** Related tasks can share exploration instead of repeatedly rediscovering the same part of the codebase.

- **Runaway protection.** A fleet monitor alerts the advisor to a subagent that goes silent or repeats a failing command, and a stopped worker's worktree is preserved so work can resume.

## Dispatch flow

You name the tickets, and the coordination happens almost entirely outside Claude. A small check runs before anything starts, and another step waits for CI, merges, and completes the ticket. A model session runs only for the actual work in between. Every dispatch checks the same gates: dependencies, base CI, upstream changes, and recent failures.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/how-it-works-dark.svg">
    <img src="assets/how-it-works-light.svg" width="880" alt="The shiploop loop: you name tickets from queue/tickets.md, and each one dispatches to a fresh worker in its own git worktree (sonnet by default with no model profile, the profile's worker-role model under one; raised per dispatch by the advisor), which opens a PR and waits for CI. A merge guard (allowlist + three-factor) auto-merges green-CI PRs on opted-in repos, or leaves the PR for you on the default pr-only rung. Hard-stops park and escalate to governor/escalations.md; Every resolved ticket writes a lesson into CLAUDE.md, so the next worker starts smarter.">
  </picture>
</p>

- **Inside the worktree.** Branches are ticket-named in every in-scope sub-repo; out-of-scope sub-repos stay detached and read-only. A worker's prompt is built from a fixed skeleton, `governor/preferences.md`, the ticket text, and, on a retry, the prior attempt's handoff. It can act without asking permission at each step, but only inside that worktree, on the branch it pushes, and only when the session that dispatched it runs in bypassPermissions or auto: the plugin serves the worker, and Claude Code ignores `permissionMode` in a plugin agent ([Frontmatter fields in plugin agents](https://code.claude.com/docs/en/plugins/components#frontmatter-fields-in-plugin-agents)), so a worker runs in its dispatching session's permission mode.
  
- **Hard stops.** A hard stop parks the ticket and writes an escalation to `governor/escalations.md`.

- **Harness improvement follows discipline.** Fixes to the mechanism itself go to `governor/improvements.md` through observe, propose, triage, and never auto-apply to safety rails. A workspace improves a plugin file as an override (`.shiploop/overrides/<path>`) and never edits the plugin dir; `/shiploop:update` pulls hub fixes in and `/shiploop:push` sends overrides upstream, always through a human-reviewed PR.

## Glossary

One noun, one meaning. Every page pairs a term with its definition on its first prose use, because none of these
words is exclusively ours: Factory's docs, for one, call their in-session delegated children "worker
agents". In shiploop they mean exactly this:

| Term | Definition |
|---|---|
| **driver** | Your interactive Claude Code session, acting as the advisor. It decides what a change is, writes that down as the ticket's `**Proposed solution:**`, dispatches a worker to implement it, and steers that worker mid-run. It delegates reading and execution to children rather than bulk-reading product source itself. |
| **worker** | The one subagent type that takes a ticket: `Agent(subagent_type: "shiploop:worker")`, working in a worktree it creates itself, ending at an open PR plus a JSON report (`resolved`, `parked` or `failed`). Only this type is ever called a worker, and ticket-shaped work goes only to it. |
| **subagent** | The platform's term for any Agent-tool child, the worker included. The other shipped types are `shiploop:lookup` (single-fact lookups), `shiploop:investigator` (multi-file diagnosis), `shiploop:worker-retry` (the worker on its one retry) and `shiploop:investigator-retry`; the plugin serves all of them under the `shiploop:` prefix. With no model profile their models are haiku, sonnet and opus; under `SHIPLOOP_MODEL_PROFILE` each runs on the profile's model for its role, capped at the session's own model. |
| **governor** | The script layer the plugin serves (`templates/govern/`, run as `govern:*` npm scripts). `govern:dispatch` is the front door: it runs `pre-dispatch-check.sh` (a ticket gets `proceed`, `skip:` or `refuse:`) and cuts the worker's packet; `resolve-ticket.sh` waits for CI, merges, and records the resolution in the ticket file. That path never calls a model. Deciding *when* to run it is the driver's job. |

## Commands

| Command | What it does |
|---|---|
| `/shiploop:setup` | Scaffold or upgrade a workspace: wrap-in-place inside an existing repo, or from a parent folder of repos |
| *(say "work on \<tickets\>")* | Ship the tickets you name: natural language onto the session lane (`npm run govern:dispatch -- <N>[,<N>] [--model <id>]` → a worker → `govern:resolve`, which the advisor runs in the background), end to end |
| `/shiploop:compress` | Compress this workspace's `CLAUDE.md` by moving mechanically-triggered rules into just-in-time rule packs, deleting none of them (operator-triggered, never automatic) |
| `/shiploop:update` | Converge this workspace's seeds and config with the installed plugin, and once move it off copied scripts (`workspace.sh` is never overwritten) |
| `/shiploop:push` | Send the workspace's overrides of plugin files to the hub as a human-reviewed PR, ported by a subagent (never auto-merges) |
| `npm run govern:ticket-set -- <N> <Label>` | Set one field of one ticket (value on stdin) under the queue lock, then commit and push it; the supported way to edit a ticket |
| `npm run govern:externalize` | File open low-severity tickets as public good-first-issues and drop them from the queue (opt-in, off until `GOVERN_EXTERNALIZE_REPO` is set) |

`npm run doctor` warns when your workspace lags the hub by N releases, and **fails** when root `CLAUDE.md` exceeds its context budget (`SHIPLOOP_CLAUDEMD_MAX_CHARS`, default 14000), since an over-budget file is a tax on every turn of every session.

### Fleet visibility

A worker is an in-session subagent with no pid of its own, so while one runs there is no process to
poll. `npm run govern:status` answers what is running by reading the newest session's subagent
transcripts: who is live, when it last called a tool, what background task it waits on, and what
state its branch's PR is in. The plugin monitor (`tools/fleet-monitor.sh`) raises the stuck-worker
alerts (silent or repeating the same failing command) as in-session notifications.

## Configuration

Every knob lives in one file, `scripts/lib/workspace.sh`, and ships with sane defaults so a fresh
install is inert until you opt in. Full table and behaviour: [CONFIGURATION.md](CONFIGURATION.md).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Everything the scaffolder installs lives under `templates/`; the slash commands under `commands/`; hermetic governor tests under `templates/govern/test/` (hub-only; the suite is not installed into a workspace).

## License

[Apache License 2.0](LICENSE). Includes an express patent grant and a
trademark reservation; redistributions must carry the [NOTICE](NOTICE) file
and state any changes made. Releases up to and including v1.15.1 were
published under the MIT license and remain available under those terms.
