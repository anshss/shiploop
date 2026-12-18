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
off, each switched on by one line in `workspace.sh`; `full` turns them all on. Starter packs
(incident-response, why-failed, deploy-drift) are off in both. `templates/lib/profile.sh` is the
table; the plugin's CONFIGURATION.md describes each switch. An existing workspace keeps its profile
(none written = full).

The full pattern is documented in the plugin's `SKILL.md` (read if you need context). All mechanical
file writes are executed by `scaffold.sh` — you own the interview and judgment; it owns byte-level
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

## Interview doctrine — ONE pause

1. **Detect first, ask second.** Run EVERY detection (mode, sub-repos, ports, dev commands, org, root
   PM, worktree base, visibility) AND, for an existing repo, both preflights (`wrap.sh --beside
   --preflight` and `wrap.sh --preflight`) BEFORE the first question. Preflight is read-only and
   surfaces every `REFUSE`/`NEEDS-CONFIRM` item up front.
2. **One batched interview.** Ask everything in a SINGLE `AskUserQuestion` call (4-question limit is
   enough — see per-mode specs below). Print the detected-defaults table BEFORE the call; detected
   values aren't questions — override via "Other".
3. **Then run to completion without pausing.** Legitimate post-interview stops are ONLY: wrap.sh exit
   1 (rolled back), exit 4 (a collision preflight missed), or a NEW exit-5 item preflight could not
   have seen. Never re-ask something the interview covered.

Workspace layout scaffold.sh produces:
```
<root>/
  package.json            (npm scripts, each `bash scripts/lib/hub-resolve.sh --run <path>`)
  scripts/lib/workspace.sh  scripts/lib/hub-resolve.sh (config; the bootstrap resolver)
  .githooks/{pre-commit,pre-push,prepare-commit-msg}   (one-line stubs that run the resolver)
  queue/tickets.md        queue/tickets-parked.md         governor/{preferences,escalations}.md
  .claude/settings.json   (env, worktree grant; no hook entries: the plugin registers them)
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
  to the repo, and writes one line (the workspace path) to `<repo>/.git/shiploop-workspace`, inside
  `.git`, never tracked. Worktrees, workers and PRs run from the workspace; the repo keeps its path,
  `.git` and history.
- **Wrap (only when the operator picks it).** The folder becomes the workspace root and the repo's
  contents move into `<path>/<name>/`.

Gather everything first (W0), then run the single interview (W1). Do NOT ask anything before W1.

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
the subfolder's name in wrap), its port + dev command, and visibility (`PUBLIC` unlocks
auto-externalization; `unknown` = no `gh`, treat as private). `repo_test=` and `repo_run=` carry its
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
- **exit 5** → collect each `NEEDS-CONFIRM[--confirm-x]: <why>` line; they go into the wrap option's
  description in Q1 (the live-writer item always fires).
- **exit 4** (name collision) → pick the next default (`<name>-app`), re-run preflight. Don't pause.
- **exit 3** (hard refusal) → wrap is not offered; say why in one line beside the interview. Beside
  never needs a clean tree, so a dirty tree only rules wrap out.
- **exit 0** → clean.

### W1 — The single interview (the ONLY pause)

Print in one message: (a) the explanation below, (b) the detected-defaults table (sub-repo name, port,
dev, test and run commands, org, root PM, workspace folder, worktree base) with *"these apply as
shown; pick Other to override, or name extra repo clone URLs to add them"*, then (c) ONE
`AskUserQuestion` call.

> **Your repo stays where it is.** shiploop sets up its workspace in a new folder next to it,
> `<beside_dir>`, with `<name>` inside it a link to your repo. Nothing in the repo moves, nothing is
> committed to it, and its history is untouched; the one write is a pointer file inside `.git` that
> tells a session opened in the repo where the workspace is. From now on, open Claude in
> `<beside_dir>` for worktrees and workers (accept its trust dialog once: it lists your repo's
> folder, which the workspace grants so a session there can read and edit it); their PRs go to
> your repo's own remote as usual.
> **Or wrap it:** `<path>` becomes the workspace root and the repo's contents (full history, every
> untracked file) move into `<path>/<name>/`, verified byte-identical afterwards; anything that
> pointed at the repo's files by their old location (an editor workspace, a script, a CI or deploy
> path) then needs `<name>/` added. One guarded script (`wrap.sh`) does either, with automatic
> rollback on failure; never a sequence of moves driven by hand.

Four questions:
1. **Proceed?** `set up beside it at <beside_dir> (recommended)` / `move the repo into <name>/ and
   set up here (wrap)`, whose description lists every wrap `NEEDS-CONFIRM` item (picking it confirms
   all of them; omit this option when the wrap preflight refused) / `cancel`. When beside is
   unavailable, wrap is the first option.
2. **Autonomy rung** (`GOVERN_AUTONOMY`) — trust ladder, one honest sentence each (see shared
   interview-content section). `auto` allowlists THIS repo for auto-merge.
3. **Root remote** — `create private GitHub repo (<org>/<name>-workspace)` / `skip for now`. The
   skip description must say plainly: without a root remote the governor's CAS ticket pushes and
   cross-driver ticket sync stay DISABLED. (Never `<org>/<name>`: that is the repo itself.)
4. **Extras** (multiSelect): `run <ROOT_PM> install + doctor at the end (recommended)`, `file one
   small first work item if one surfaces (recommended)` (the starter ticket, Phase 4), `full
   profile: every component on (default is thin)`, plus (only when a registered repo is PUBLIC)
   `enable auto-externalization of Low tickets` (it needs the full profile or
   `GOVERN_EXTERNALIZE_LANE=1`).

`cancel` → stop. Extra repos named via Other are cloned after W2 (W4).

Build `REPOS_SPEC` with this repo pre-registered FIRST: `"$NAME:$PORT:$CMD"` (plus any extra repos).
`WORKTREE_BASE` is the beside preflight's `worktree_base=` for beside, detect-inputs' for wrap.
Everything after this point runs WITHOUT pausing.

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
  ${PROFILE_FULL:+--profile full} \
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
  ${PROFILE_FULL:+--profile full} \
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

### W3 — Root remote (already answered — do not re-ask)

Apply the interview's Q3 answer, from the workspace root:
- **create** → `gh repo create <org>/<name>-workspace --private --source=. --remote=origin`.
- **skip** → note in the Phase Z report: **without a root remote the governor's CAS ticket pushes and
  cross-driver ticket sync are DISABLED**; `doctor` will keep surfacing it.

### W4 — Extra repos, hooks, verify

- Clone any operator-named extra repos into the workspace root (`git clone`), then re-run the config
  component so `workspace.sh` lists them.
- Install sub-repo commit hooks now (this repo + extras). Both shapes deferred these: scaffold ran
  with `--skip-subrepo-hooks` so it never touched the repo's hooks dir while rollback was armed. Fold
  into ONE finalization block with the other post-install steps, run from the workspace root. The
  hook loop runs under `bash -c` on purpose: the Bash tool's shell is the user's login shell (zsh on
  macOS), and the helpers it sources are bash:

```bash
bash -c '
  source scripts/lib/workspace.sh
  source "$1/templates/lib/githooks.sh"
  for repo in "${REPOS[@]}"; do
    [ -d "$META_ROOT/$repo/.git" ] || [ -f "$META_ROOT/$repo/.git" ] || continue
    install_subrepo_attribution_hook "$META_ROOT" "$META_ROOT/$repo"
    install_subrepo_pre_commit_hook  "$META_ROOT" "$META_ROOT/$repo"
  done
' finalize-hooks "$PLUGIN_ROOT"
npm run doctor                              # no-auth smoke, same turn (<ROOT_PM> run doctor)
```
- If the interview's extras included install + doctor, run `<ROOT_PM> install` + `<ROOT_PM> run
  doctor` now.
- Verify: `<ROOT_PM> run doctor`, consider the starter-ticket block (Phase 4 — consent
  already collected in Q4), then continue to Phase Z.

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

## Phase 1 (fresh) — Detect, then the single interview

```bash
bash "$PLUGIN_ROOT/templates/lib/detect-inputs.sh" --workspace-dir "$(pwd)" --mode fresh
# → root_pm= / worktree_base= / org= / repo=<name>|<port>|<cmd>|<visibility> per sub-repo / repos_spec=
```

It scans every `*/` with its own `.git`; detects port + dev command (package.json script / lockfile /
`Makefile` / `Cargo.toml` / `go.mod`); resolves port collisions to distinct stable ports (3000, 3001,
…); detects root PM from a root lockfile (default `npm`); parses org from the first repo's `origin`;
marks visibility (`PUBLIC` enables auto-externalization; `unknown` = no `gh`, treat as private). Only
override a value you can SEE is wrong.

**Zero `repo=` lines** → **Phase G**. **One sub-repo is enough** — a single-repo workspace is fully
valid; don't nudge toward a multi-repo split.

**The single interview:** print the detected table (repos, ports, dev commands, org, root PM,
worktree base) with *"these apply as shown — pick Other to override, or name extra repo clone URLs to
add them"*, then ONE `AskUserQuestion` call:

1. **Proceed?** — `scaffold with these detected values (recommended)` / `cancel`.
2. **Autonomy rung** (`GOVERN_AUTONOMY`) — trust ladder (shared interview-content section below).
3. **Governor merge-allowlist** (multiSelect) — which sub-repos may be auto-merged on
   green-or-no-checks CI: one option per repo plus `none (default, safest)`. Only matters on the
   `auto` rung — say so.
4. **Extras** (multiSelect) — `run <ROOT_PM> install + doctor at the end (recommended)`, `file one
   small first work item if one surfaces (recommended)` (the starter ticket, Phase 4), `full
   profile: every component on (default is thin)`, and — only when a repo is PUBLIC — `enable
   auto-externalization of Low tickets`.

Everything after this runs WITHOUT pausing.

## Phase G — Greenfield (fresh mode, zero sub-repos)

A folder with loose source and no `.git` anywhere cannot be started under shiploop without hand-
building the first sub-repo first — `/shiploop:setup` materializes it instead. Gather everything
first (G0), then run the single interview (G1). Do NOT ask anything before G1.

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

### G1 — The single interview (the ONLY pause)

Print in one message: (a) a one-paragraph explanation — this creates `<name>/` as a new git repo
seeded from whichever loose top-level entries you pick, then scaffolds the workspace root around it,
same guarded rollback machinery as wrap-in-place; (b) the detected-defaults table (sub-repo name,
GitHub org, root PM, worktree base) with *"these apply as shown — say so if you want something
different"*, then (c) ONE `AskUserQuestion` call, four questions:

1. **Proceed?** — `create <DEFAULT_NAME> from the selected files (recommended)` / `cancel`.
2. **Sub-repo name** — `<DEFAULT_NAME>` (default) / `Other` (free text; re-run G0's preflight against
   the new name before G2 if it differs).
3. **GitHub org** — the value `gh api user -q .login` returned when `gh` is available (default) /
   `Other`. Required — scaffold dies without it.
4. **What goes into `<name>/`, plus the standard extras** (multiSelect) — one `move: <entry>` option
   per G0 `loose=<entry>|movable` line, all preselected; plus the shared interview content that a
   single-sub-repo flow reduces to toggles (autonomy rung has no separate question here since there
   is only ever one sub-repo to allowlist, mirroring W1's "auto allowlists THIS repo" fold): `autonomy:
   observe` / `autonomy: pr-only (default)` / `autonomy: auto` (pick at most one; none picked =
   pr-only), `run <ROOT_PM> install + doctor at the end (recommended)`, `file one small first work
   item if one surfaces (recommended)` (the starter ticket, Phase 4), `full profile: every component
   on (default is thin)`, and — only when the org lookup found a `gh` session — `enable
   auto-externalization of Low tickets` once the new repo is pushed public.

`cancel` → stop. Everything after this point runs WITHOUT pausing.

Build `MOVE_SPEC` from the selected `move:` options (space-separated entry names, matching `wrap.sh
--move`'s interface). `REPOS_SPEC` is NOT built here — greenfield computes it itself, after the move,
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
  ${PROFILE_FULL:+--profile full} \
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

Identical finalization to W4: the same block, hook loop under `bash -c` (sub-repo commit hooks via
`githooks.sh`, `doctor.sh`), then the interview's extras (install + doctor), then continue to the normal
**Phase 4** starter-ticket step and **Phase Z** report. The new sub-repo is already gitignored at root
and was NOT swept into the root commit — wrap.sh asserts both before removing the undo script, same
as wrap mode.

## Interview content shared by BOTH modes

These live INSIDE the single interview (W1 / Phase 1) — never as separate later questions:

1. **More repos** — invited via the defaults-table note. For each: `git clone <url>` into the root,
   add to `REPOS` (fresh: before scaffold; an existing repo, beside or wrapped: after W2, at the
   workspace root, then re-run `--component workspace-sh --yes`). One repo is a fine workspace.
2. **Autonomy rung (`GOVERN_AUTONOMY`)**:
   - **observe** — workers (each a trim, single-item session) do the work and open a DRAFT PR;
     nothing merges. Watch-only.
   - **pr-only** (default) — normal ready-for-review PRs; governor never auto-merges. You review.
   - **auto** — allowlisted repos auto-merge on green-or-no-checks CI (three-factor guard still gates).
   Scaffold seeds `pr-only`. To set another rung AFTER scaffold:
   `sed -i.bak -E 's/(GOVERN_AUTONOMY=.\$\{GOVERN_AUTONOMY:-)[a-z-]+/\1<rung>/' scripts/lib/workspace.sh && rm -f scripts/lib/workspace.sh.bak`.
3. **Auto-externalization** — only offered when a registered repo is PUBLIC. Enables
   `externalize-low-tickets.sh` (moves Low-severity tickets to public GitHub issues). **Off by
   default.**

## Phase 2 (fresh) — Invoke scaffold.sh

`--repos` = `name:port:cmd,name:port:cmd,…` (empty port allowed: `name::cmd`).

```bash
bash "$SCAFFOLD" \
  --workspace-dir "$(pwd)" \
  --pm "$ROOT_PM" \
  --org "$GITHUB_ORG" \
  --repos "$REPOS_SPEC" \
  --merge-allowlist "$GOVERN_MERGE_REPOS" \
  --worktree-base "$WORKTREE_BASE" \
  ${PROFILE_FULL:+--profile full} \
  --git-init \
  --verify \
  --yes
```

`PROFILE_FULL=1` when the interview's extras picked the full profile; without it scaffold writes
thin. The workspace is named after its one repo when there is exactly one (`--name` overrides).

Handles: `workspace.sh` placeholder fills (the profile among them), the bootstrap resolver, the
`.githooks` stubs and their activation, `.gitignore` synth, the package.json scripts block (the
profile's set), `.claude/settings.json` (env and worktree keys), the native path rules (thin), seed
files rendered with the repo names and commands (only if absent), the first-session marker, initial
commit. No mechanism file is copied: the plugin serves them. `--verify` runs `bash -n` over
`scripts/` and `.githooks` + sources `workspace.sh`.

## Phase 3 (fresh) — Sub-repo commit hooks (automatic)

`scaffold.sh` copies the plugin's `prepare-commit-msg` (attribution) and optional `pre-commit`
(lint-fix) hooks into every sub-repo at the end of Phase 2 — no hand-run loop; the
scaffold output shows `✓ <repo>: attribution hook` / `✓ <repo>: pre-commit hook`.

Pre-commit is a no-op until `WSP_LINT_FIX_CMD` is set in `workspace.sh`. Sub-repos with an existing
pre-commit hook (husky, lefthook, hand-rolled) are left untouched. `worktree/new.sh` re-runs both
installers per worktree. Only re-run by hand if doctor warns (`/shiploop:update` Phase 5).

## Phase 4 (fresh) — Initialize + report

If the interview's extras included it, run `<ROOT_PM> install` + `<ROOT_PM> run doctor` now and show
the output; else note it skipped in the Phase Z report.

**The first ten minutes.** The workspace's first session gets one `[ABILITY]` line from the plugin
(the ability-habit hook reads the first-session marker scaffold left): after the user's first
request, it offers to turn one action they repeat into a script or skill. Say so in the Phase Z
report, with the repo's detected test command as the thing to try first.

Mention optional next steps: hand-write `scripts/lib/worktree-bootstrap.sh` for per-worktree setup
(`worktree/new.sh` sources it when present; same for `session-cleanup.sh` and `doctor-extra.sh`);
customize `governor/preferences.md`; before the first named dispatch, from a
**plain terminal** run `claude -p "ping" --model sonnet --strict-mcp-config` to confirm worker auth.

### Starter ticket

After verification passes, look for ONE small guaranteed-tractable item surfaced during scaffold to
become ticket #1, so the first named dispatch has a real target instead of an empty queue. Priority
order:
1. A `doctor` warning the governor can fix (missing `.env.example` key, script alias
   gap, lint nit).
2. A missing `.env.example` entry for a referenced env var.
3. A genuinely small, self-contained `README`/`CLAUDE.md` `TODO`.

The interview's extras question already collected consent. If selected, file the best candidate now
and describe it in one line of the Phase Z report; if deselected, put the proposal + exact command in
the report instead — don't pause either way. File via `file-ticket.sh`:

```bash
printf 'Where: <sub-repo>/<path>\nObserved: <the small gap>\nFix direction: <the obvious fix>\nDone when: <observable check>\n' \
  | bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh "<short starter title>" Low
```

Do NOT pin a model — the worker tier is chosen at dispatch. If nothing
tractable surfaced, skip — don't invent busywork; tell the operator the queue is empty.

---

## Phase B — BUMP an existing meta-repo

An existing workspace converges through `/shiploop:update`: follow `commands/update.md` from its
Phase 1. It checks the version and drift without writing, runs the one-time migration off copied
mechanism files when a workspace still holds them (dry run, then the operator's yes), runs
`scaffold.sh --component config-merge --yes`, re-asserts the sub-repo commit hooks, and verifies.

Before it, re-run Phase 1 detection (sub-repos, ports, dev commands, org), source
`scripts/lib/workspace.sh` and compare. A sub-repo added or removed since the interview is a
`workspace.sh` change: DIFF first, then edit it by hand or (with confirmation)
`bash "$SCAFFOLD" --workspace-dir "$(pwd)" --component workspace-sh --yes`. `package.json` and
`.claude/settings.json` are never regenerated without the operator's ask either; the merge tier adds
only what they lack.

---

## Phase Z — Report

```
── meta-repo workspace ready ──
Mode:        <fresh | beside | wrapped | bumped>   (beside: the workspace is <beside_dir>, the repo untouched
             at <path>; wrapped: the repo now lives at <path>/<name>/)
Profile:     <thin | full>   (switch a component with one line in scripts/lib/workspace.sh; doctor lists what is on)
Sub-repos:   <name (port)>, dev `<cmd>`, test `<cmd>` …
Installed:   config · resolver · git hook stubs · seeds · README · <thin: native rules>
Decisions:   autonomy=<rung> · allowlist=<repos|none> · remote=<created|skipped> ·
             starter ticket=<filed #N|proposed below|none> · externalization=<on|off>
             (everything above came from the single interview — one recap, no re-asks)
Try:
  beside: cd <beside_dir> && claude      (open Claude in the workspace from now on, and accept its trust dialog:
                                         it lists the repo's folder, granted so the session can read and edit it)
  <ROOT_PM> test                         (the repo's tests from the root, when one test command was found)
  cd <repo> && <its test command>        (the first session offers to make a repeated action an ability)
  <ROOT_PM> run worktree:new -- try-it && cd <worktree-base>/try-it
Still needs you:
  - per-sub-repo .env files (see <repo>/.env.example)
  - enable optional hooks: write scripts/lib/{worktree-bootstrap,session-cleanup,doctor-extra}.sh
  - set GOVERN_MERGE_REPOS in scripts/lib/workspace.sh + customize governor/preferences.md
  - confirm worker auth (plain terminal): claude -p "ping" --model sonnet --strict-mcp-config
```
Stop. Do not proactively build further features unless asked.
