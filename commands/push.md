---
description: Push direction: sends this workspace's overrides of plugin files to the hub as a reviewed PR. Opposite of /update.
allowed-tools: Bash, Read, Agent
---

# /shiploop:push

**The push direction of the harness-code update channel.** A workspace improves a plugin file by
writing its own version at `<workspace>/.shiploop/overrides/<path>` (`<path>` is the file's path under
the plugin's `templates/`: `govern/verify-filter.sh`, `hooks/rules-on-touch.sh`). The overrides dir
holds exactly the workspace's local changes, so it is `/push`'s whole input: no hash history, no
sync marker. `/push` genericizes each override, validates the result, and opens a PR against the
hub for HUMAN review. It is `git push` for harness code.

Companion to `/shiploop:update` (pull).

## The rule that makes it work

A session in a workspace that is not the hub **never edits the plugin dir** (it is the hub checkout
and live for every workspace on the machine). A local improvement to a plugin file is written as an
override: copy the plugin's file to `.shiploop/overrides/<path>` and edit the copy. It runs at once,
and `/push` sends it upstream.

## Override lifecycle

The SessionStart hook (`check-main-on-main.sh`) reconciles every override against the plugin's file:

- **Identical to the plugin's file** (the plugin shipped the change): the override is deleted.
- **Differs, and the plugin's file changed since the override was first seen** (it records the
  plugin's file at `.shiploop/override-base/<path>` the first time it sees the override): reported as
  `override shadows a newer upstream version`. Merge the upstream change into the override and delete
  its `override-base` copy, or delete the override.
- **Differs, upstream unchanged**: reported as `unpushed override`. `/push` ports it.

## What it does (procedure)

1. **Preconditions** (Phase 0).
2. **Dry run** (Phase 1): `sync-port.sh --dry-run` fetches the hub clone's `origin` and lists the
   overrides to port, the branch, the PR target.
3. **Prepare** (Phase 2): `sync-port.sh --prepare` fetches, deletes overrides equal to the file
   published on `origin/main`, cuts a branch off `origin/main` in a worktree of its own
   (`logs/govern/sync-port/port-<digest>`) and writes the porter's instructions to a file. The hub
   clone's own checkout is never touched, so it may be dirty or on any branch.
4. **Port** (Phase 2): this session spawns the **porter as a subagent** on that file. It genericizes
   each override into the worktree's counterpart file (strips identity strings, adds placeholders
   like `__META_NAME__`, `__GITHUB_ORG__`) and commits on the branch. There is no headless `claude -p`
   anywhere in the channel.
5. **Finish** (Phase 2): `sync-port.sh --finish` validates (only the overrides' files changed, `bash -n`
   on changed shell files, the forbidden-identity-strings gate on the added lines and the message of
   every commit, the scaffold suite against its baseline), pushes by your access posture, opens the PR
   and removes the worktree. On any gate failure it files an escalation that names the kept worktree
   and exits non-zero. NEVER pushes an unvalidated port.
6. **Report** (Phase 3) the PR URL.

## The three access postures (the contribution funnel)

`sync-port.sh` derives where the branch lands and where the PR opens from **git + GitHub**, not from
workspace config: it reads the hub clone's `origin`, finds the canonical hub as that repo's
`parent` (falling back to `origin` itself when there is no parent), and checks your push permission.
So the PR **always** targets the real canonical hub, never stranding inside your own fork:

| Posture | Your hub clone | What `/push` does |
|---|---|---|
| **direct-access** | you can push to `origin`, and `origin` **is** the hub (the maintainer) | push the branch to `origin`, open a **same-repo** PR (bare head). |
| **fork** | `origin` is **your fork** of the hub (has a `parent`), you can push to it | push to `origin` (your fork), open a **cross-repo** PR against the hub (`<you>:<branch>`). |
| **plain-clone** | a clone of the hub with **no push access** (the common adopter) | `gh repo fork --clone=false` creates your fork, the branch is pushed there, and a **cross-repo** PR opens against the hub. No manual fork step needed. |

If GitHub can't resolve the clone's repo (offline, a non-GitHub remote), sync-port **degrades safely**
to a direct-to-origin push: it only takes the fork funnel on an *affirmative* no-push signal.

## Why HUMAN review, never auto-merge

`/push` never merges: a human reviews the genericized port before it lands on the plugin every
workspace runs. There is no merge flag. When the PR merges and the plugin ships it, the override
equals the plugin's file and the SessionStart reconcile deletes it.

Workspace-specific files (`scripts/lib/workspace.sh`, `package.json`, repo lists, `governor/`
operator-data files) are not plugin files, so they can never be overrides and are never pushed.

## Phase 0: Preconditions

### Must be in a meta-repo workspace

`scripts/lib/workspace.sh` and `scripts/lib/hub-resolve.sh` exist. If `hub-resolve.sh` is missing the
workspace predates the plugin-served channel; instruct the operator:

```
This workspace has no scripts/lib/hub-resolve.sh. Run /shiploop:update first, then re-run /shiploop:push.
```

### Overrides must exist

`ls .shiploop/overrides` shows files. If the dir is missing or empty, print `No overrides: nothing to
push.` and STOP.

### `GOVERN_UPSTREAM_HARNESS_REPO` must be set

Source `scripts/lib/workspace.sh` (in a subshell) and check. If empty, STOP and print:

```
GOVERN_UPSTREAM_HARNESS_REPO not set in scripts/lib/workspace.sh — the sync channel is inert.

To enable /shiploop:push:
  1. Get a local clone of the hub to port INTO. Either is fine:
       • a PLAIN clone of https://github.com/anshss/shiploop  — no fork needed; /push auto-forks
         on your behalf if you lack push access, and
       • a clone of YOUR fork of the hub                      — /push opens a cross-repo PR from it.
     Call its path $HUB_DIR.
  2. Edit scripts/lib/workspace.sh and set:
       GOVERN_UPSTREAM_HARNESS_REPO="shiploop"
       GOVERN_UPSTREAM_HARNESS_DIR="$HUB_DIR"
  3. Re-run /shiploop:push.
```

### Local hub clone must be reachable

`sync-port.sh` reads `GOVERN_UPSTREAM_HARNESS_DIR` (or `wsp_repo_localdir`). If the resolved directory
isn't a git repo it stops with a clear reason; surface its output.

### `gh` must be authenticated

`gh auth status` must succeed.

## Phase 1: Dry run first (default)

Unless the operator passed `--run` or `--yes` in `$ARGUMENTS`, run the dry run first:

```bash
bash scripts/lib/hub-resolve.sh --run govern/sync-port.sh --dry-run
```

It prints the plan and changes nothing (it only fetches the hub clone's `origin`). Print the output
and ask the operator to confirm. If it reports `no overrides ... differ from the hub`, stop with:

```
── /shiploop:push ──
No override differs from the hub. Nothing to do.
```

## Phase 2: Full run

On operator confirm (or when `--run` was passed):

1. Prepare:

   ```bash
   bash scripts/lib/hub-resolve.sh --run govern/sync-port.sh --prepare
   ```

   It prints `PORTER_CONTEXT=<path>` and `BRANCH=<name>`. If it printed no
   `PORTER_CONTEXT` (a PR for these overrides is already open or merged, nothing differs, or the
   branch already holds a port), surface its output and STOP. In that last case it prints the branch,
   its worktree and how to continue: once the port there is finished and committed, run `--finish`
   (step 3). Never spawn a porter over it.

2. Spawn the porter, a subagent (`Agent`, `subagent_type: "general-purpose"`, no `isolation`), with the
   prompt: `You are the sync-porter. Read <PORTER_CONTEXT path> and follow it exactly.` It edits and
   commits in the worktree named there and ends with one JSON object, `{"status":"ported"|"escalated",...}`.

3. On `"ported"`:

   ```bash
   bash scripts/lib/hub-resolve.sh --run govern/sync-port.sh --finish
   ```

   On `"escalated"` or anything unparseable:

   ```bash
   bash scripts/lib/hub-resolve.sh --run govern/sync-port.sh --abandon "<the porter's reason>"
   ```

`sync-port.sh` handles the rest: a single-owner lock (`governor/.locks/sync-port`, held by another
run it exits 0 with no work), a port that lives entirely in its own worktree, so an error leaves the
hub clone's branch, index and files as they were and keeps the worktree for you to finish by hand,
and a numbered, branch-deduped escalation in `governor/escalations.md ## Open` on any gate failure.

## Phase 3: Report

`--finish` prints the PR URL. Surface it verbatim, then:

```
── /shiploop:push ──
Overrides ported:  <N>
Porter:            ported cleanly · gate PASSED
PR:                <url>   (opened for HUMAN review — NOT merged)
Next:              review the PR on GitHub. Once it merges and the plugin ships it, each override
                   equals the plugin's file and the next session removes it.
```

If anything escalated, surface the reason and its number in `governor/escalations.md`, then STOP.

## Failure modes and what each means

| Symptom | What it means | What to do |
|---|---|---|
| `feature off` | `GOVERN_UPSTREAM_HARNESS_REPO` empty | Set the knobs per Phase 0. |
| `not a git repo` | `GOVERN_UPSTREAM_HARNESS_DIR` wrong | Point at the actual clone. |
| `porter did not port cleanly` | The porter escalated | Read the escalation; port by hand if needed. |
| `FORBIDDEN identity string` | An added line or a commit message names the workspace. Every commit on the branch is scanned | Read the leak; rewrite the commit that holds it in the kept worktree and run `--finish`, or start over. |
| `already holds a port` | The branch has commits or uncommitted changes from an earlier run | Finish and commit it in the worktree it names, then `--finish`. It also prints the command that discards it. |
| `could not 'git fetch origin'` | The clone cannot reach the hub, so nothing can be compared | Fix the network or the remote and retry. |
| `not one of the overrides` | Porter changed a file beyond the overrides | The PR may carry only the overrides' change. |
| `'bash -n' syntax error` | Porter produced a bad shell file | The escalation carries the file list. |
| `scaffold test` | Port regressed a govern invariant | Read the scaffold log under `logs/`; the port needs work. |
| `committed NOTHING` / `UNCOMMITTED changes` | Porter half-finished | The escalation carries the strand info and the worktree to finish it in. |

## Guarantees

- **Never merges.** There is no merge path.
- **No headless spawn.** The porter is this session's subagent.
- **Workspace files preserved.** Only files under `.shiploop/overrides/` are ever read as input.
- **The hub clone's checkout is never touched.** Its branch, index and files stay as they are.
- **No side effects on dry-run**: no branch, no PR, no override removed.

## Pair with the pull direction

`/shiploop:update` is the reverse channel: it pulls the latest hub templates into this workspace.
