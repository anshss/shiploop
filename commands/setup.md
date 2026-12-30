---
# sonnet on purpose: every judgment-heavy step is delegated to a deterministic script
# (detect-inputs.sh, wrap.sh --preflight/--yes, scaffold.sh) with explicit exit codes,
# so the command itself is orchestration — and per-turn latency is the dominant cost
# of a live onboarding (a measured run spent ~7 min on model turns vs ~30s in tools).
model: sonnet
effort: medium
description: Scaffold a new shiploop workspace or upgrade one. Routine bumps -> /update; push fixes upstream -> /push.
---

You are the meta-repo setup command. You convert the current folder into — or upgrade an existing —
**meta-repo workspace**: an npm/pnpm/yarn/bun root (`ROOT_PM`, operator's choice) wrapping N
independent git sub-repos, with cross-cutting tooling and parallel worktrees. Run inside an existing
repo, the default leaves that repo exactly where it is: the workspace is a new sibling folder with the
repo linked in as its sub-repo.

**Install profile.** A new workspace gets the **thin** profile (`SHIPLOOP_PROFILE="thin"` in
`workspace.sh`): worktrees, workers (each a single-item session run as a subagent: named dispatch,
packets, resolve), the learnings digest, the
ability habit and model profiles. Everything else (routing reminders, the end-of-turn reconcile,
rule packs by hook, the steer report, escalations, the lesson pipeline, the main-checkout check) is
off, each switched on by one line in `workspace.sh`; `full` turns them all on. `templates/lib/profile.sh` is the
table; the plugin's CONFIGURATION.md describes each switch. An existing workspace keeps its profile
(none written = full).

The full pattern is documented in the plugin's `SKILL.md` (read if you need context). All mechanical
file writes are executed by `scaffold.sh`: you own the summary, the one question and judgment; it owns byte-level
writes, deterministically and idempotently.

## Locate the plugin

Templates and `scaffold.sh` live together. Resolve `PLUGIN_ROOT` in priority order:
1. `${CLAUDE_PLUGIN_ROOT}` (plugin run)
2. `~/.claude/skills/shiploop/` (legacy clone-into-skills)
3. `~/.claude/plugins/**` cache lookup by plugin name

`SCAFFOLD=$PLUGIN_ROOT/scaffold.sh`.

## Architecture (read once)

Every mechanism script reads ONE config file, `scripts/lib/workspace.sh` (repo names, dev commands,
ports, GitHub org, worktree base, merge-allowlist). The scripts themselves are not in the workspace:
the plugin serves every mechanism script, hook, agent and command, and each npm script and git hook
runs one through `scripts/lib/hub-resolve.sh`, so a plugin update reaches every workspace at once.
**Never hand-edit a plugin file; put the value in `workspace.sh`**, or a deliberate local change in
`.shiploop/overrides/<path>` (served in place of the plugin's file; `/shiploop:push` sends it upstream).

## One pause, one question

Every path (beside, wrap, fresh, greenfield) stops once and asks one question. Everything else is
detected or defaulted, and shown.

1. **Detect.** Run every detection (mode, sub-repos, ports, dev commands, org, root PM, worktree base)
   and every preflight before asking anything. All of it is read-only.
2. **Learn the project** (next section), also before asking.
3. **Show one short summary, then ask** "Set it up as shown?" in a single `AskUserQuestion` call with
   that one question.
4. **Run to completion.** Later stops are only: wrap.sh exit 1 (rolled back), exit 4 (a collision
   preflight missed), a new exit-5 item, or scaffold.sh refusing over git hooks it would switch off.

**A change typed through Other** comes in plain words ("auto, and real users", "call it api", "leave my
CLAUDE.md alone"). Apply every part of it, say in one line what changed, and go on. Do not ask about it
again. Then re-read every project line in `$PROJECT_FILE` and rewrite each one the answer touches: the
rung, who uses it and the push line have to agree with each other. If it changes a name or a folder,
re-run that path's preflight with the new value first.

## Learn the project

Read this yourself, in this session, before the question: the repo's `CLAUDE.md` and `README`, its
deploy config, its CI workflows and the last few dozen commits. Look for four things: **who uses it**,
**how changes reach main** (PRs or direct pushes), **what a push to main triggers**, and **how it is
tested**. For several repos, do it for each. For a greenfield folder, read whatever is there.

Turn it into the "This project" lines, eight at most, and write them to a file outside the repo
(`PROJECT_FILE="$(mktemp)"`). setup passes that file on, and `scaffold.sh` puts it in the root
`CLAUDE.md` between two marker comments, where a seed upgrade keeps it. Rules for the lines:

- **Each line gives the fact and what it allows.** "No users yet" alone does not tell a session it may
  push. Write: "Only the owner uses this. A bad deploy costs only them: fix forward, and do not hold a
  push for follow-up work."
- **One line says what a push to main does and who decides it**, so a deploy never stands alone as a
  warning. It binds this session as much as a worker: on `auto`, "workers may merge" is not enough.
  Write it for the rung (`pr-only` until an answer says otherwise), and when a push does something
  other than deploy, say that instead:
  - `auto`: "A push to main deploys production, and that is expected: when work is finished and its
    tests pass, commit and push it without asking, then say what went live. Ask first only when a later
    push cannot undo it (a store submission, a data migration, money, a message to users)."
  - `pr-only` and `observe`: "A push to main deploys production: open a PR, the owner merges."
- **Say where it came from** when you read it rather than heard it: end the line with
  `(from <file>)`, or `(from git history)`.
- **What nobody knows is written as "not known yet"**, never guessed and never asked. Add once: "The
  first time a decision depends on something not known yet, state the assumption in the reply and
  carry on; stop to ask only when a wrong guess cannot be undone."
- **Testing works the same way.** With no proven way to test for real, write "How to test for real:
  not known yet. The first session that does it writes down what worked."
- **Point at the repo's own `CLAUDE.md`** when it has one: "`<repo>/CLAUDE.md` holds the repo's own
  rules. A session at the root does not load it by itself: read it before working there." After a
  wrap that file sits in the subfolder.
- **History is a fact, not a setting.** Direct pushes to main in the log become a project line. They
  never raise the autonomy rung: only the operator's words set `auto`.

## The summary

One short message, then the question. It holds:

- **What happens**, in one or two sentences (each path below gives its own).
- **Detected:** repos, each with port, dev and test command; org; root package manager; worktree base.
  A repo with no remote is fine: say that a worker cannot open a PR until it has one.
- **This project:** the lines above, each with where it came from.
- **Defaults:** autonomy `pr-only` (workers open PRs, you merge); no remote for the workspace root; the
  thin profile; auto-externalization off; two git hooks installed in each repo's `.git/hooks`:
  `prepare-commit-msg` adds a co-author line to an agent's commits, and `pre-commit` does nothing until a
  lint-fix command is set (an existing `pre-commit` is left alone).
- Only when it applies: the workspace folder already has its own `CLAUDE.md`, so a shiploop section
  goes at its end; its `package.json`, `.claude/settings.json` and `.gitignore` only gain what
  they lack. A script it already runs under one of shiploop's names is kept: repeat scaffold's line
  naming those in the report.
- Last line: **"Say what to change, or go."**

What an answer sets, for the flags below:

| The operator says | Set |
|---|---|
| nothing about the rung | `AUTONOMY=pr-only`, `GOVERN_MERGE_REPOS=""` |
| "auto" | `AUTONOMY=auto`, `GOVERN_MERGE_REPOS` = every repo shown, space-separated |
| "observe" | `AUTONOMY=observe`, `GOVERN_MERGE_REPOS=""` (workers open draft PRs) |
| "full" | `PROFILE_FULL=1` |
| no git hooks | run `git -C <repo> config shiploop.hooks false` in each repo before the hooks step; worktrees, `/shiploop:update` and doctor all read it. It is about the repos: the workspace root keeps its own `.githooks` |
| leave my `CLAUDE.md` alone | `NO_CLAUDE_SECTION=1` |
| a remote for the workspace | create it in the root-remote step |
| a repo URL to add | clone it (fresh: before Phase 2; beside or wrap: in W4) |
| something about the project | correct that line in `$PROJECT_FILE`, without a `(from ...)` |

Workspace layout scaffold.sh produces:
```
<root>/
  package.json            (npm scripts, each `bash scripts/lib/hub-resolve.sh --run <path>`)
  scripts/lib/workspace.sh  scripts/lib/hub-resolve.sh (config; the bootstrap resolver)
  .githooks/{pre-commit,pre-push,prepare-commit-msg}   (one-line stubs that run the resolver)
  queue/tickets.md        queue/tickets-parked.md         queue/focus.md   governor/{preferences,escalations}.md
  .claude/settings.json   (env; no hook entries: the plugin registers them)
  .claude/settings.local.json  (untracked: this machine's worktree and linked-repo paths)
  .claude/workflows/      .claude/skills/                  .worktrees/.gitkeep   .gitignore
  .claude/rules/shiploop-*.md   (thin: the path-scoped rule packs, loaded natively by Claude Code)
  CLAUDE.md               (thin: a short seed with the ability habit; full: the advisor seed)
  CLAUDE-APPENDIX.md      (full only)                      learnings.md
  README.md               (workspace landing page — "<name> on shiploop"; never overwritten)
  <repo>                  (a sub-repo: a clone, or for an existing repo installed beside, a symlink
                           to it; gitignored as `/<repo>` either way)
```

---

## Phase 0 — Detect the mode

Print `── meta-repo setup ──`, then `pwd` and `ls -la`.

```bash
WRAP="$PLUGIN_ROOT/templates/lib/wrap.sh"
MODE="$(bash "$WRAP" --detect --workspace-dir "$(pwd)")"
echo "mode: $MODE"
```

| `$MODE` | Context | Do |
|---|---|---|
| `upgrade` | `scripts/lib/workspace.sh` present | **BUMP MODE** → Phase B |
| `fresh` | not inside any git repo | **FRESH MODE** → Phase 1 |
| `wrap` | AT the root of a git repo, `.git` is a directory | **EXISTING REPO** → Phase W (beside by default, wrap on request) |
| `refuse:gitfile` | `.git` is a FILE (linked worktree/submodule) | STOP — wrapping corrupts the main repo's back-pointers; out of scope for v1 |
| `refuse:below-root` | inside a git repo, below its root | STOP — "cd to the repo root and re-run" (print root path) |
| `refuse:bare` | bare repository | STOP — nothing to wrap |

`fresh` with **zero** sub-repos detected in Phase 1 does not stop — it routes to **Phase G**
(greenfield), which materializes the first sub-repo itself.

## Phase W: an existing repo (`$MODE == wrap`)

Two shapes, both keeping the repo's history:
- **Beside (the default).** Nothing in the repo moves or changes. `wrap.sh --beside` creates the
  workspace as a new sibling folder, `<parent>/<name>-workspace/`, with `<name>` inside it a symlink
  to the repo, and writes one line (the workspace path) to `<repo>/.git/shiploop-workspace`. That and
  the two git hooks in `<repo>/.git/hooks` are all it writes there, never tracked. Worktrees, workers and PRs run from the workspace; the repo keeps its path,
  `.git` and history.
- **Wrap (only when the operator picks it).** The folder becomes the workspace root and the repo's
  contents move into `<path>/<name>/`.

Gather everything first (W0), learn the project, then ask the one question (W1).

### W0: detect + both preflights (ONE combined bash call)

Chain detection and both preflights in a SINGLE call; don't hand-run per-value probes or split turns:

```bash
DET="$(bash "$PLUGIN_ROOT/templates/lib/detect-inputs.sh" --workspace-dir "$(pwd)" --mode wrap)"
printf '%s\n' "$DET"     # root_pm= / worktree_base= / org= / workspace_name= / repo=<NAME>|<port>|<cmd>|<visibility> / repo_test= / repo_run= / repos_spec=
NAME="$(printf '%s\n' "$DET" | sed -n 's/^repo=\([^|]*\).*/\1/p' | head -1)"
bash "$WRAP" --beside --preflight --workspace-dir "$(pwd)" --name "$NAME"; echo "beside preflight exit: $?"   # prints beside_dir= / worktree_base=
bash "$WRAP" --preflight --workspace-dir "$(pwd)" --name "$NAME"; echo "wrap preflight exit: $?"             # read-only; matters only if wrap is picked
```

`repo=` carries the sub-repo name (`NAME`, from `origin` else folder name: the link's name beside,
the subfolder's name in wrap), its port + dev command, and visibility (`unknown` = no `gh`,
treat as private). `repo_test=` and `repo_run=` carry its
test and run commands (empty when none was found); the port falls back to `.env.example`'s `PORT=`
and then to the framework's own default. The workspace is named after the repo
(`workspace_name=`), never after the folder holding it. Only override a detected value you can SEE
is wrong. The beside preflight's `beside_dir=` is the workspace folder and its `worktree_base=` the
worktree base for the beside shape; detect-inputs' `worktree_base=` is the one for wrap.

Beside preflight:
- **exit 0** → beside is available.
- **exit 4** (the workspace folder already exists and is not empty) → re-run it with
  `--beside-dir "<parent>/<name>-shiploop"`. Don't pause.
- **exit 3** → beside is unavailable here (the `REFUSE:` line says why, e.g. the repo already has a
  workspace: then point the operator at it and STOP). Otherwise offer wrap alone.

Wrap preflight (fail-closed; a **prunable** worktree does not refuse, it is pruned; only LIVE
linked worktrees do):
- **exit 5** → collect each `NEEDS-CONFIRM[--confirm-x]: <why>` line; they go into the description of
  the "move the repo inside" option (the live-writer item always fires).
- **exit 4** (name collision) → pick the next default (`<name>-app`), re-run preflight. Don't pause.
- **exit 3** (hard refusal) → wrap is not offered; say why in one line of the summary. Beside
  never needs a clean tree, so a dirty tree only rules wrap out.
- **exit 0** → clean.

### W1: the summary and the one question

Print the summary. Its "what happens" part:

> **Your repo stays where it is.** shiploop sets up its workspace in a new folder next to it,
> `<beside_dir>`, with `<name>` inside it a link to your repo. Nothing in the repo moves and nothing is
> committed to it. It writes three files inside your repo's `.git`, never tracked: a pointer that tells a
> session opened in the repo where the workspace is, and the two git hooks listed below. From now on,
> open Claude in `<beside_dir>` for worktrees and workers (accept its trust dialog once); PRs go to
> your repo's own remote as usual.
> **Or move it inside:** `<path>` becomes the workspace and the repo's contents (full history, every
> untracked file) move into `<path>/<name>/`, verified byte-identical afterwards. Anything that pointed
> at the old location (an editor workspace, a script, a CI or deploy path) then needs `<name>/` added.
> One guarded script does either, and rolls back on failure.

Then ONE `AskUserQuestion` call with ONE question, **"Set it up as shown?"**:
- `yes, beside the repo (recommended)`
- `yes, but move the repo inside`: its description lists every wrap `NEEDS-CONFIRM` item, and picking
  it confirms all of them. Leave the option out when the wrap preflight refused.
- `cancel` → stop.

When beside is unavailable, `yes, move the repo inside` is the first option and the only yes.

Build `REPOS_SPEC` with this repo FIRST: `"$NAME:$PORT:$CMD"` (an empty port or command stays empty:
`"$NAME::"`). Leave out repos the operator asked to add: W4 adds them. `WORKTREE_BASE` is the beside
preflight's `worktree_base=` for beside, detect-inputs' for wrap. `ORG` may be empty. Everything after
this point runs WITHOUT pausing.

### W2 — Invoke wrap.sh (single guarded call)

**Beside:**

```bash
bash "$WRAP" --beside \
  --workspace-dir "$(pwd)" \
  --beside-dir "$BESIDE_DIR" \
  --name "$NAME" \
  --pm "$ROOT_PM" --org "$ORG" \
  --repos "$REPOS_SPEC" \
  --merge-allowlist "$GOVERN_MERGE_REPOS" \
  --worktree-base "$WORKTREE_BASE" \
  --autonomy "$AUTONOMY" --project-file "$PROJECT_FILE" \
  ${PROFILE_FULL:+--profile full} ${NO_CLAUDE_SECTION:+--no-claude-section} \
  --yes && cd "$BESIDE_DIR"
# exit 0 = workspace created beside the repo; 3 = hard refusal; 4 = collision; 1 = rolled back
```

Every later step (W3, W4, Phase 4) runs at the workspace root, `$BESIDE_DIR`.

**Wrap:** pass the exact `--confirm-*` flag for every NEEDS-CONFIRM item the wrap option listed:

```bash
bash "$WRAP" \
  --workspace-dir "$(pwd)" \
  --name "$NAME" \
  --pm "$ROOT_PM" --org "$ORG" \
  --repos "$REPOS_SPEC" \
  --merge-allowlist "$GOVERN_MERGE_REPOS" \
  --worktree-base "$WORKTREE_BASE" \
  --autonomy "$AUTONOMY" --project-file "$PROJECT_FILE" \
  ${PROFILE_FULL:+--profile full} ${NO_CLAUDE_SECTION:+--no-claude-section} \
  --confirm-live-writer <other listed --confirm-* flags> \
  --yes
# exit 0 = wrapped+scaffolded; 3 = hard refusal; 4 = name collision; 5 = needs-confirm; 1 = rolled back
```

Do NOT create, move or link anything yourself: wrap.sh owns every filesystem step.
- **0** → continue to W3.
- **3** (hard refusal, fail-closed; wrap: dirty tree, in-progress op, `.git`-as-file, linked worktree,
  absolute `core.worktree`/`hooksPath`, `includeIf` gitdir abs, pre-existing `.wrap-undo.sh`,
  below-root, bare; beside: `.git`-as-file, below-root, bare, the repo already has a live workspace)
  → print the `REFUSE:` message verbatim and STOP. Do not override.
- **4** (wrap: name collision, case-insensitive on macOS/APFS; beside: the workspace folder exists and
  is not empty) → wrap: re-invoke with the next default name (`<name>-app`); beside: re-invoke with
  `--beside-dir "<parent>/<name>-shiploop"`.
- **5** (wrap only; should not happen, W0 already covered every item) → if a NEW item appears
  (environment changed between preflight and invoke), relay it, get explicit yes, re-invoke with the
  flag added. Decline → STOP.
- **1** (rolled back) → a step failed mid-flight. Beside: the repo was never touched and the workspace
  folder is gone. Wrap: the original layout is restored, keeping `.wrap-undo.sh`. Print the failure
  reason and STOP; don't retry blindly.

### W3: root remote

None by default: the workspace root is a local git repo, and tickets are local commits. The recap says
how to add one. Only when the operator asked for it:
`gh repo create <org>/<name>-workspace --private --source=. --remote=origin` (never `<org>/<name>`: that
is the repo itself).

### W4: extra repos, hooks, install, verify

- **Extra repos the operator named:** `git clone` each into the workspace root, add `/<repo>` to
  `.gitignore`, then
  `bash "$SCAFFOLD" --workspace-dir "$(pwd)" --component workspace-sh --pm "$ROOT_PM" --repos "<full spec, first repo included>" --merge-allowlist "$GOVERN_MERGE_REPOS" --worktree-base "$WORKTREE_BASE" --yes`
  (it keeps the org and the rung already in the file) and
  `bash "$SCAFFOLD" --workspace-dir "$(pwd)" --component config-merge --yes`. Commit the result.
- **No git hooks wanted:** run `git -C <repo> config shiploop.hooks false` for each repo first. The
  installers read it and leave that repo alone, now and on every later run.
- Install sub-repo commit hooks now (this repo + extras). Both shapes deferred these: scaffold ran
  with `--skip-subrepo-hooks` so it never touched the repo's hooks dir while rollback was armed. Run
  both blocks below in ONE call, from the workspace root. The hook loop runs under `bash -c` on
  purpose: the Bash tool's shell is the user's login shell (zsh on macOS), and the helpers it sources
  are bash:

```bash
PLUGIN_ROOT="$PLUGIN_ROOT" bash -c '
  source scripts/lib/workspace.sh
  source "$PLUGIN_ROOT/templates/lib/githooks.sh"
  for repo in "${REPOS[@]}"; do
    [ -d "$META_ROOT/$repo/.git" ] || [ -f "$META_ROOT/$repo/.git" ] || continue
    install_subrepo_attribution_hook "$META_ROOT" "$META_ROOT/$repo"
    install_subrepo_pre_commit_hook  "$META_ROOT" "$META_ROOT/$repo"
  done
'
```

- Install, commit the root lockfile the install made (a pnpm root ignores its own), and run doctor:

```bash
PM="$ROOT_PM" bash -c '
  "$PM" install || exit 1
  lock=""
  case "$PM" in
    npm)  lock=package-lock.json ;;
    yarn) lock=yarn.lock ;;
    bun)  lock=bun.lock; [ -f bun.lock ] || lock=bun.lockb ;;
  esac
  if [ -n "$lock" ] && [ -n "$(git status --porcelain -- "$lock")" ]; then
    git add -- "$lock" && git commit -q -m "chore: root lockfile" -- "$lock"
  fi
  "$PM" run doctor
'
```

Then continue to Phase Z.

The repo is already gitignored at the workspace root (`/<NAME>`) and was NOT swept into the root
commit; wrap.sh asserts both before it reports success.

## Phase 0.5 — Branch guard (root must be on its default branch)

The doctrine + the `check-main-on-main` SessionStart hook assume the root stays on its default branch
(`main`). If setup runs on a feature branch, the governor strands off-main.

```bash
def=$(git -C . symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's@^origin/@@')
def="${def:-main}"; cur=$(git -C . rev-parse --abbrev-ref HEAD 2>/dev/null)
echo "root default branch: $def   currently on: $cur"
```
`cur == def` → continue. `cur != def` → STOP and warn; offer `git switch "$def"` (commit/stash
unrelated dirty work first) and re-confirm before generating.

---

## Phase 1 (fresh): detect, then the one question

```bash
bash "$PLUGIN_ROOT/templates/lib/detect-inputs.sh" --workspace-dir "$(pwd)" --mode fresh
# → root_pm= / worktree_base= / org= / repo=<name>|<port>|<cmd>|<visibility> per sub-repo / repos_spec=
```

It scans every `*/` with its own `.git`; detects port + dev command (package.json script / lockfile /
`Makefile` / `Cargo.toml` / `go.mod`); resolves port collisions to distinct stable ports (3000, 3001,
…); detects root PM from a root lockfile (default `npm`); parses org from the first repo's `origin`;
marks visibility (`unknown` = no `gh`, treat as private). Only
override a value you can SEE is wrong.

**Zero `repo=` lines** → **Phase G**. **One sub-repo is enough** — a single-repo workspace is fully
valid; don't nudge toward a multi-repo split.

**The summary and the one question.** Learn the project (each repo), then print the summary. Its "what
happens" part: this folder becomes the workspace, the repos in it stay exactly where they are, and
nothing in them is committed or changed except the two git hooks in each `.git/hooks`. When the folder
has a `CLAUDE.md` of its own, say that a shiploop section goes at its end.

Then ONE `AskUserQuestion` call with ONE question, **"Set it up as shown?"**: `yes (recommended)` /
`cancel`. Everything after this runs WITHOUT pausing.

## Phase G — Greenfield (fresh mode, zero sub-repos)

A folder with loose source and no `.git` anywhere cannot be started under shiploop without hand-
building the first sub-repo first — `/shiploop:setup` materializes it instead. Gather everything
first (G0), then ask the one question (G1).

### G0 — Detect + preflight (ONE combined bash call)

```bash
DEFAULT_NAME="$(basename "$(pwd)")"
DET="$(bash "$PLUGIN_ROOT/templates/lib/detect-inputs.sh" --workspace-dir "$(pwd)" --mode fresh)"
bash "$WRAP" --greenfield --preflight --workspace-dir "$(pwd)" --name "$DEFAULT_NAME"
# → loose=<entry>|movable / loose=<entry>|reserved, one line per top-level entry
```

`detect-inputs.sh --mode fresh` still runs here even though it will find zero `repo=` lines (that IS
the trigger for Phase G) — its `root_pm=` / `worktree_base=` output is still needed. `wrap.sh
--greenfield --preflight` is read-only and lists every top-level entry classified `movable` or
`reserved`; reserved entries (`.git`, `.claude`, `.omc`, `.specs`, `.plans`, `node_modules`, and the
workspace-owned paths `scripts`/`governor`/`queue`/`logs`/`validation`/`.worktrees`) are never offered
as move candidates.

- **exit 4** (name collision) → pick the next default (`<name>-app`), re-run preflight. Don't pause.
- **exit 3** (hard refusal — not actually fresh, e.g. a repo appeared mid-session) → print verbatim
  and STOP.
- **exit 0** → clean, proceed to G1.

### G1: the summary and the one question

Print the summary. Its "what happens" part: this creates `<name>/` as a new git repo from the files in
this folder, then sets up the workspace around it, with the same guarded rollback as the wrap path.
Show the name (`<DEFAULT_NAME>`), the files that move in (every `movable` entry from G0) and the ones that
stay. The org is what `gh api user -q .login` returns, or empty without `gh`.

Then ONE `AskUserQuestion` call with ONE question, **"Set it up as shown?"**: `yes (recommended)` /
`cancel`. A different name, org or file list is typed through Other. `cancel` → stop. Everything after
this point runs WITHOUT pausing.

Build `MOVE_SPEC` from every `movable` entry, minus any the operator kept back (space-separated entry
names, matching `wrap.sh --move`'s interface; an entry whose name holds a space cannot be listed, so
say it stays at the root). `REPOS_SPEC` is NOT built here: greenfield computes it itself, after the move,
inside G2's `wrap.sh` call (see `templates/lib/wrap.sh`'s greenfield mode: `detect-inputs.sh` re-runs
post-move because a `package.json` that just moved in is invisible before then).

### G2 — Invoke wrap.sh --greenfield (single guarded call)

```bash
bash "$WRAP" \
  --greenfield \
  --workspace-dir "$(pwd)" \
  --name "$NAME" \
  --pm "$ROOT_PM" --org "$ORG" \
  --move "$MOVE_SPEC" \
  --merge-allowlist "$GOVERN_MERGE_REPOS" \
  --worktree-base "$WORKTREE_BASE" \
  --autonomy "$AUTONOMY" --project-file "$PROJECT_FILE" \
  ${PROFILE_FULL:+--profile full} ${NO_CLAUDE_SECTION:+--no-claude-section} \
  --confirm-live-writer \
  --yes
# exit 0 = scaffolded; 3 = hard refusal; 4 = name collision; 1 = rolled back
```

Setup itself never runs `mkdir`, `mv`, or `git init` — wrap.sh owns every filesystem step, same
discipline as W2. Branch on exit codes exactly as W2 does:
- **0** → continue to G3.
- **3** / **4** / **1** → same handling as W2's corresponding codes (print verbatim and stop / re-name
  and retry / print the rollback reason and stop, don't retry blindly).

### G3 — Hooks, verify, report

Identical finalization to W4: the hooks block, then the install, lockfile and doctor block, then the
**Phase Z** report. The new sub-repo is already gitignored at root
and was NOT swept into the root commit — wrap.sh asserts both before removing the undo script, same
as wrap mode.

## Phase 2 (fresh) — Invoke scaffold.sh

`--repos` = `name:port:cmd,name:port:cmd,…` (empty port allowed: `name::cmd`).

```bash
bash "$SCAFFOLD" \
  --workspace-dir "$(pwd)" \
  --pm "$ROOT_PM" \
  --org "$ORG" \
  --repos "$REPOS_SPEC" \
  --merge-allowlist "$GOVERN_MERGE_REPOS" \
  --worktree-base "$WORKTREE_BASE" \
  --autonomy "$AUTONOMY" --project-file "$PROJECT_FILE" \
  ${PROFILE_FULL:+--profile full} ${NO_CLAUDE_SECTION:+--no-claude-section} \
  --git-init \
  --verify \
  --yes
```

`PROFILE_FULL=1` when the operator asked for the full profile; without it scaffold writes thin. The workspace is named after its one repo when there is exactly one (`--name` overrides).

Handles: `workspace.sh` placeholder fills (the profile among them), the bootstrap resolver, the
`.githooks` stubs and their activation, `.gitignore` synth, the package.json scripts block (the
profile's set), `.claude/settings.json` (env) and the untracked `.claude/settings.local.json` (this
machine's paths), the native path rules (thin), seed
files rendered with the repo names and commands (only if absent), the first-session marker, initial
commit. A folder that already has a `package.json`, `CLAUDE.md`, `.claude/settings.json` or `.gitignore` keeps it: each
only gains what it lacks. No mechanism file is copied: the plugin serves them. `--verify` runs `bash -n` over
`scripts/` and `.githooks` + sources `workspace.sh`.

## Phase 3 (fresh) — Sub-repo commit hooks (automatic)

`scaffold.sh` copies the plugin's `prepare-commit-msg` (attribution) and optional `pre-commit`
(lint-fix) hooks into every sub-repo at the end of Phase 2 — no hand-run loop; the
scaffold output shows `✓ <repo>: attribution hook` / `✓ <repo>: pre-commit hook`. When the operator
wanted no git hooks, run `git -C <repo> config shiploop.hooks false` for each repo BEFORE Phase 2.

Pre-commit is a no-op until `WSP_LINT_FIX_CMD` is set in `workspace.sh`. Sub-repos with an existing
pre-commit hook (husky, lefthook, hand-rolled) are left untouched. `worktree/new.sh` re-runs both
installers per worktree. Only re-run by hand if doctor warns (`/shiploop:update` Phase 5).

## Phase 4 (fresh) — Initialize + report

Run W4's install, lockfile and doctor block now and show doctor's summary.

**The first ten minutes.** The workspace's first session gets one `[ABILITY]` line from the plugin
(the ability-habit hook reads the first-session marker scaffold left): after the user's first
request, it offers to turn one action they repeat into a script or skill. Say so in the Phase Z
report, with the repo's detected test command as the thing to try first.

Mention optional next steps: hand-write `scripts/lib/worktree-bootstrap.sh` for per-worktree setup
(`worktree/new.sh` sources it when present; same for `session-cleanup.sh` and `doctor-extra.sh`);
customize `governor/preferences.md`; before the first named dispatch, from a
**plain terminal** run `claude -p "ping" --model sonnet --strict-mcp-config` to confirm worker auth.

### Starter candidate

File nothing. Look for ONE small, certainly doable item that setup came across, and name it in one line
of the Phase Z report, so the operator has a first thing to hand over: a `doctor` warning, a missing
`.env.example` entry for a variable the code reads, or a small self-contained `TODO` in the `README` or
`CLAUDE.md`. Nothing found: say so in that line, and do not invent busywork.

---

## Phase B — BUMP an existing meta-repo

An existing workspace converges through `/shiploop:update`: follow `commands/update.md` from its
Phase 1. It checks the version and drift without writing, runs the one-time migration off copied
mechanism files when a workspace still holds them (dry run, then the operator's yes), runs
`scaffold.sh --component config-merge --yes`, re-asserts the sub-repo commit hooks, and verifies.

Before it, re-run Phase 1 detection (sub-repos, ports, dev commands, org), source
`scripts/lib/workspace.sh` and compare. A sub-repo added or removed since setup is a
`workspace.sh` change: edit its three repo arrays by hand (regenerating the file would reset every knob
the operator tuned).
`package.json` is never regenerated without the operator's ask either; the merge tier adds only what
it lacks.

---

## Phase Z — Report

```
── meta-repo workspace ready ──
Mode:        <fresh | beside | wrapped | bumped>   (beside: the workspace is <beside_dir>, the repo untouched
             at <path>; wrapped: the repo now lives at <path>/<name>/)
Profile:     <thin | full>   (switch a component with one line in scripts/lib/workspace.sh; doctor lists what is on)
Sub-repos:   <name (port)>, dev `<cmd>`, test `<cmd>` …
Installed:   config · resolver · git hook stubs · seeds · README · <thin: native rules>
Autonomy:    <rung read from the file, see below>   (change it: GOVERN_AUTONOMY in scripts/lib/workspace.sh)
This project: <n> lines in CLAUDE.md, <m> of them "not known yet"
Change later: rung and profile are one line each in scripts/lib/workspace.sh; a remote for the workspace is
             `gh repo create <org>/<name>-workspace --private --source=. --remote=origin`
First item:  <one starter candidate, nothing filed | none found>
Try:
  beside: cd <beside_dir> && claude      (open Claude in the workspace from now on, and accept its trust dialog once)
  <ROOT_PM> test                         (the repo's tests from the root, when one test command was found)
  cd <repo> && <its test command>        (the first session offers to make a repeated action an ability)
  <ROOT_PM> run worktree:new -- try-it && cd <worktree-base>/try-it
Still needs you:
  - per-sub-repo .env files (see <repo>/.env.example)
  - enable optional hooks: write scripts/lib/{worktree-bootstrap,session-cleanup,doctor-extra}.sh
  - <no remote: add one to the repo, then set GITHUB_ORG in scripts/lib/workspace.sh, before a worker can open a PR>
  - confirm worker auth (plain terminal): claude -p "ping" --model sonnet --strict-mcp-config
```
Read the rung from the file, never from memory of the answer:
`sed -nE 's/^export GOVERN_AUTONOMY=.*:-([a-z-]+)\}.*/\1/p' scripts/lib/workspace.sh`

Stop. Do not proactively build further features unless asked.
