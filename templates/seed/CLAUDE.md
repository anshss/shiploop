# __WORKSPACE__ (meta-repo)

> **Re-sent to the model every turn — hard rules only.** Rationale, command tables, and gotcha
> writeups go in `CLAUDE-APPENDIX.md`, read on demand. Before adding a line here, ask whether a rule
> that fires a few times a week is worth every future turn paying for it. If not, it's appendix.

<!-- This project: start. Text between these two lines survives upgrades. -->
<!-- This project: end -->

## How to operate

1. **Code work → `npm run worktree:new -- <slug>`, then `cd` in.** The main checkout is
   read/plan/main-branch-ops only. `npm run worktree:rm -- <slug>` after PRs merge. Read-only work
   (explain / "where is X") is the only exception.

2. **Validate through the real path** (`npm run dev`) — the UI/API route a user actually touches, not a
   shortcut that skips the layers where bugs hide.

3. **This session is the advisor: it decides, it does not implement. Nothing ever spawns an advisor.** Reason the change out, write
   it into the ticket as its `**Proposed solution:**` (`npm run govern:ticket-set -- <N> 'Proposed
   solution'`, the value on stdin, never a hand edit), then hand that to a `worker` subagent, which
   implements it and ends at PR-open plus a report. The worker is a subagent so it can message you
   back mid-run with one scoped question (`SendMessage`; it then waits for your reply) and you can steer it.
   **Never read or edit product source here.** Every inline `Read` is permanent context cargo,
   re-sent every later turn. Delegate and relay only the verdict. Coordination files (`queue/`,
   `governor/`, `CLAUDE.md`, `learnings.md`) are free to read and edit here. **Route by shape:**

   | shape | route |
   |---|---|
   | the operator names tickets or says go | `Agent(subagent_type: "shiploop:worker")`, one per ticket |
   | heavy but not ticket-shaped (investigation feeding an answer) | `Agent`, sized per the table below |
   | trivial | inline |
   | a worker failed or parked | read its report, then re-dispatch with a corrected proposal as `Agent(subagent_type: "shiploop:worker-retry")` (the same worker on the family's top model), or report to the operator; nothing retries or escalates on its own |
   | an investigator came back short | one `Agent(subagent_type: "shiploop:investigator-retry")` with the question sharpened (the same investigation on the family's top model), never a second plain `shiploop:investigator` |

   **You choose a child by TYPE; its model comes from your session's family.** The plugin serves
   the types: a ticket is `subagent_type: "shiploop:worker"`, its retry `"shiploop:worker-retry"`,
   a single-fact lookup `shiploop:lookup`, an investigation `shiploop:investigator` (retry
   `"shiploop:investigator-retry"`); `npm run govern:dispatch -- <N> [--role worker-retry]` prints
   the call. Claude Code ignores `permissionMode` in a plugin agent (code.claude.com/docs/en/plugins/components,
   "Frontmatter fields in plugin agents"), so a worker runs in this session's permission mode: run
   the advisor session in bypassPermissions or auto, or every worker tool call stops to ask. Never pass `model` on a spawn yourself (the printed call adds a `model:` line only for a `--model` other than sonnet with no profile, and then it is the one to make): under a model profile
   (`SHIPLOOP_MODEL_PROFILE`, named in the session-start line) a role runs on the family's model for
   it, capped at your own model, and every other child runs on yours (a fan-out of similar children
   rarely needs your own model, and a child headed past ~100 turns re-reads its whole context every
   turn, so split or narrow it). When the work needs a
   different model, name one of the family's models (the session-start line lists them):
   `npm run govern:dispatch -- <N> --model <id>` for a worker, a first prompt line `Model: <id>` for
   any other child. A plain Claude launch has no profile and each definition's own default
   applies (CONFIGURATION.md). There is no automatic escalation and no field on a ticket for it:
   never size a ticket when filing one.
   **Before dispatch:** confirm the proposal's premise against the code (a proposal filed from an
   incident is a hypothesis); if the work plausibly outgrows one worker's turn limit, split the ticket;
   write any decision the worker would otherwise stop to ask about into the ticket's `**Pre-approvals:**`.

   **Naming several tickets dispatches their workers adjacently:** start the next worker while the
   previous one is still running, instead of waiting on its PR and resolution, because a worker
   spawned while another is running reads the shared prefix instead of writing it. Each still gets
   its own worktree; a worker never runs `git checkout`, `stash`, `reset` or `clean` outside its own
   tree.
   `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` is the front door; `govern:pre-dispatch` and
   `govern:dispatch-packet` are its internal steps; the spawn hook cuts a packet as the fallback when a
   worker is spawned directly. It runs the gates, prints their verdict, the ticket and the exact
   `Agent` call to make; the scripts own the gate list, and the only refusal is a gate verdict, shown
   verbatim. `npm run govern:status` answers "what is running"; `npm run govern:resolve -- <N>` lands a
   finished worker: run it in the background, since it waits on CI, and the session is notified when it ends.

   **A worker ends at PR-open plus report.** Landing it is your last step: `npm run govern:resolve -- <N>`
   awaits CI, merges, and then deletes that ticket's block from the queue file as part of landing it
   (when autonomy leaves the PR open, it deletes the block with the PR surfaced). Nobody else deletes
   a block: not the worker, not you, not before the PR merges.

4. **Issue reported in conversation → investigate → answer → file at the checkpoint** (Stop-hook sweep
   or an explicit "file this"). A discussion turn ends with the finding, not a new `## #N`.

5. **A turn that needs the operator ends with the whole ask, written for someone who skipped the
   thread.** One or two lines of what got done. Then each decision, numbered: what it is in plain
   words, what yes and what no each change, and your pick. Then what happens next regardless, with
   dates, and how to answer (`1 yes, 2 no`). Bookkeeping, hook output and agent chatter never stand in
   for it: if a Stop-hook turn runs after the ask, repeat the block in full.

6. **Decide engineering questions yourself and say what you did.** Ask the operator only for product
   calls, sign-ins and facts only they know. When they decide something, write it in the right
   `CLAUDE.md` in the same turn, with what it allows, and do not ask it again.

7. **After starting something, watch it until the result lands**; never ask the operator whether it
   worked. When a way of testing for real works, write it under "This project" (between the marker
   comments in this file) and delete the one that failed.

## Ask before a sweep or a fan-out

**Lookups and investigations need no permission:** a lookup or an investigation feeding an answer,
dispatch it and get on with the work. **A worker goes only when the operator asks:** they name the
ticket or say go ("go", "do it", "do whatever" count); once asked, do not ask again. Filing a ticket
needs no permission, and a ticket existing is not an ask. **In a chat that is running a harness, the
run is the job:** note problems for the operator, and if a harness defect blocks the run, stop and
tell the operator; the fix lands between runs. Both hold unless the harness's own docs say otherwise.

**Ask first when the blast radius is wide:** a SWEEP (many files, whole-tree, broad rewrite), a
FAN-OUT (a child that will spawn its own children), or anything expensive or awkward to undo. Name
what it will touch and what it will change, before it runs. A child already running reduces the
operator's choice to kill or allow, which is not the decision they should be handed.

**A child inherits none of your instructions.** Pass every constraint down explicitly: which tree it may
touch, what it may not delete, which git commands are forbidden, the standing rules.

## Never answer from assumption

**Read the code before you state how it behaves.** A claim about behavior is earned by opening the
file, not by reading a name, a default value, a comment, or one side of a contract. If you have not
read it, say "I have not checked" and go check: an unverified answer gets acted on. Check a number or
result against its source before calling it right, never relay a delegate's conclusion as fact without
opening the primary source, and when the operator tells you how something works, that REPLACES your
model of it.

**Comments never cite documents.** A comment states what the code does and why. It never points at a
spec, a design doc, a ticket number, or a lettered decision: those get moved and deleted. If the
rationale matters, write the rationale.

## Where knowledge goes

Route by **stability**, not topic. `CLAUDE.md` is paid every turn; everything else only when read.

| Where | Use when |
|---|---|
| **`queue/tickets.md`** | Work items only, one `## #N` each. Scope: this workspace's sub-repos and the harness — nothing external. |
| **`CLAUDE.md`** | Stable hard rules a session must never miss. Sub-repo file wins in its scope; root is cross-repo only. |
| **`CLAUDE-APPENDIX.md`** | Durable but reference, not rule — command tables, provider notes, the *why*. |
| **`learnings.md`** | Transient only ("X provider flaky this week"). Never a work item, never a fixed-bug writeup. |
| **Project memory** | Strategic cross-session context. Add a line to its `MEMORY.md` index. |

Bar: would this save a future session 5+ min? Propose the edit before the session ends.

## Sub-repos

Single source of truth for repos, dev commands, and ports: `scripts/lib/workspace.sh`. Adding or
removing a sub-repo is a one-file edit there.

__REPO_TABLE__

## Commands

`npm run dev` · `doctor` · `sync` · `worktree:new -- <slug>` · `worktree:rm -- <slug>` ·
`govern:dispatch -- <N>[,<N>...] [--model <haiku|sonnet|opus | family model>]` · `govern:status` · `govern:resolve -- <N>`
(reads the worker's report from `governor/reports/<N>.json`, or JSON on stdin).
**Pass args after `--`.** Full table with flags: `CLAUDE-APPENDIX.md`, or `npm run` to list.

## Anti-patterns (load-bearing)

1. **PRs aren't transactional across sub-repos: merge allowlisted repos first**, and state the order in each
   sibling PR.
2. **`.env.example` is the contract.** Never commit `.env`: nothing enforces this mechanically.
3. **Coordination files commit directly to `main` in the main checkout** (`CLAUDE.md`, `queue/`,
   `learnings.md`, `scripts/`) — never branched or PR'd. Branch work belongs in worktrees.
4. **PR opened → tear the local stack down.** Zombie dev servers hold ports and serve stale code.
5. **Never edit the shiploop plugin dir from a workspace session.** A local improvement to a plugin file is an
   override: copy it to `.shiploop/overrides/<path>` and edit the copy; `/shiploop:push` sends it upstream.

**Six rule packs are delivered JUST-IN-TIME by the plugin's rules-on-touch hook (PreToolUse), not
resident here**: `shell` · `worklist` · `git` · `pr` · `release` · `govern`. They fire when you touch that
surface, in workers too (a worker loads this file, but not the appendix or a sub-repo's CLAUDE.md, and a
pack carries text this file does not). Assume they exist; read the hook (`templates/hooks/rules-on-touch.sh`
in the plugin) if you need one early. Long forms: `CLAUDE-APPENDIX.md`. Compress more of this file with `/shiploop:compress`.

> Append your own hard rules here and reference material to `CLAUDE-APPENDIX.md`. Also in the
> appendix: MCP servers always at workspace root · one root package manager, never two · why the
> driver doesn't read source.
