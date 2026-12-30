---
description: Bring this workspace up to the installed plugin: seeds, config, git hook stubs, and the one-time move off copied scripts. Opposite of /push.
allowed-tools: Bash, Read
---

# /shiploop:update

The plugin serves every mechanism script, hook, agent and command itself (`hooks/hooks.json`,
`templates/lib/hub-resolve.sh`), so a plugin update reaches the workspace the moment it installs.
What lives in the workspace, and what this command converges, is: the seeds, the config the merge
tier adds (`package.json` keys, `workspace.sh` knobs, `settings.json` env and worktree keys), the
bootstrap resolver `scripts/lib/hub-resolve.sh`, the one-line `.githooks` stubs, the workflows, and
the sub-repo commit hooks. A workspace scaffolded before the plugin served its files also gets the
one-time migration that retires the copies (Phase 3).

## Procedure
1. **Locate the hub** (same priority as `/setup`, see "Locate the plugin" there).
2. **Verify preconditions**: meta-repo workspace, harness paths not dirty, no dispatched ticket in flight.
3. **Version + drift check** (writes nothing).
3b. **Baseline the workspace's offline tests** (if it has any) BEFORE touching anything.
4. **One-time migration**, only when the check reports copied mechanism files: dry run, the
   operator's yes, then the real run.
5. **Converge the config** via `scaffold.sh --component config-merge --yes`.
6. **Re-assert the sub-repo commit hooks.**
7. **Run the no-auth verifiers** (`npm run doctor`, `--verify`) and re-run the offline tests.
8. **Report.**

## Phase 0: Locate the hub

Resolve `HUB` in priority order:
1. `${CLAUDE_PLUGIN_ROOT}` (plugin run)
2. `${GOVERN_UPSTREAM_HARNESS_DIR}` from `scripts/lib/workspace.sh` (operator's local fork clone)
3. `~/.claude/skills/shiploop/` (legacy clone-into-skills)
4. Glob `~/.claude/plugins/**/shiploop/VERSION` (plugin-cache install)

If none resolve, STOP and print:
```
Cannot locate the shiploop hub.

Options:
  - Install as a plugin (recommended):
      /plugin marketplace add anshss/shiploop
      /plugin install shiploop@shiploop
  - Point at a local clone by exporting one of:
      CLAUDE_PLUGIN_ROOT=/path/to/shiploop   (env)
      GOVERN_UPSTREAM_HARNESS_DIR=/path/to/shiploop   (workspace.sh)
```

`SCAFFOLD=$HUB/scaffold.sh`, `MIGRATE=$HUB/templates/migration/migrate.sh`. Confirm
`bash "$SCAFFOLD" --version` prints a version and `$HUB/templates` is a directory; either check
failing means the hub is unresolvable, so print the same guidance.

## Phase 0.5: Hub freshness probe (network, best-effort)

`/update` is otherwise a no-network LOCAL reconcile against the hub on disk, which can itself be
behind GitHub. Only when `$HUB` is a git clone (`git -C "$HUB" rev-parse --git-dir` succeeds), do a
best-effort upstream check that degrades gracefully with no network and never blocks the update:

```bash
if git -C "$HUB" rev-parse --git-dir >/dev/null 2>&1; then
  if git -C "$HUB" fetch -q origin 2>/dev/null; then
    behind="$(git -C "$HUB" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)"
    if [ "${behind:-0}" -gt 0 ]; then
      echo "⚠ hub clone is $behind commit(s) BEHIND origin/main ($HUB)."
      echo "  Refresh it first (recommended):  git -C \"$HUB\" pull --ff-only origin main"
    fi
  else
    echo "── /update: offline or no 'origin' remote — skipping hub freshness probe (local reconcile only) ──"
  fi
fi
```

If behind, WARN with the count and OFFER to pull `--ff-only`; do NOT auto-pull (the operator may
be pinned on purpose). If declined, proceed and note in the report that the hub may be stale.

## Phase 1: Workspace preconditions

Must be a meta-repo workspace (`scripts/lib/workspace.sh` exists), else STOP and tell the operator to
run `/shiploop:setup` first.

**Branch guard.** Root must be on its default branch (`main`), same rationale as setup.md Phase 0.5.

**Dirty-tree guard.** Every path this run can write must be clean, else STOP and print the paths:
the migration and the merge tier rewrite them, and the operator's review of this run is a diff.

```bash
git status --porcelain -- scripts .githooks governor package.json .gitignore README.md \
  CLAUDE.md CLAUDE-APPENDIX.md learnings.md queue/tickets.md queue/tickets-parked.md queue/focus.md \
  .claude/settings.json .claude/settings.local.json .claude/commands .claude/agents \
  .claude/workflows .claude/skills .claude/rules .claude/shiploop .shiploop .worktrees/.gitkeep
```

## Phase 2: Version + drift check (no writes)

```bash
HUB_V="$(bash "$SCAFFOLD" --version)"
STAMP_V="$(sed -nE '/^[[:space:]]*(#|$)/d; s/^[[:space:]]*([^[:space:]]+).*/\1/p' scripts/lib/.harness-version 2>/dev/null | head -n 1)"
STAMP_V="${STAMP_V:-unknown}"
echo "hub:    $HUB_V"
echo "stamp:  $STAMP_V"
bash "$SCAFFOLD" --workspace-dir "$(pwd)" --diff-only    # exit 3 = behind, 0 = clean
```

`--diff-only` reports whether the resolver, the `.githooks` stubs and the workflows match the
plugin's, whether copied mechanism files still await the migration, and what config the merge tier
would add. Exit 0 and the stamps match: print `── /update: workspace is up to date (hub=$HUB_V) ──`
and stop.

## Phase 2b: Baseline the offline tests

If the workspace has an offline test runner (`npm run test-harness`, or `scripts/tests/`), run it NOW
and save the per-test pass/fail list. A workspace test that reaches a harness script by its old
workspace path (`scripts/govern/<x>.sh`) goes red once the migration removes the copy; this is how
that shows up. No runner: say so in the report and skip this phase and Phase 6b.

## Phase 3: The one-time migration (copied mechanism files)

Only when Phase 2 printed `copied mechanism files: migration pending ...`. Through 1.20.53 a scaffold
copied every mechanism file into the workspace and registered shiploop's hooks in `settings.json` by
workspace path; the plugin now serves them, and the copies only shadow it or go stale.
`templates/migration/migrate.sh` retires them once:

```bash
bash "$MIGRATE" --workspace-dir "$(pwd)" --dry-run     # the full plan; writes nothing
```

Show the operator the whole dry-run output and ask before the real run. It lists, per section:

| Section | What happens |
|---|---|
| Copied files deleted | a copy whose bytes are a version the hub shipped (frozen `templates/migration/mechanism-hashes.txt`, `retired-paths.txt`), with the release that shipped it |
| Edited copies parked | any other copy moves to `.shiploop/overrides-pending/<path>`, which nothing serves; one-line diff summary against the closest shipped version |
| `.githooks` stubs | `pre-commit`, `pre-push`, `prepare-commit-msg` become one-line stubs that run the resolver (git needs a file on disk) |
| `package.json` | a harness key calling `bash scripts/<x>.sh` runs `bash scripts/lib/hub-resolve.sh --run <x>.sh`; a harness key whose script the hub retired is removed; every other key untouched |
| Settings hook entries | shiploop's entries leave `settings.json` and `settings.local.json` (the plugin registers them); every other entry is kept and listed |
| `workspace.sh` helpers | a helper that is an unedited shipped version (frozen `helper-hashes.txt`) is stripped; the plugin's `workspace-lib.sh` defines it. Every other function stays and is listed, and a workspace script calling a stripped helper is named |
| Cleanups | `governor/index/`, a validation `flows.md` that registers no flow, `.gitignore-applied`, `.templates-synced-at`, `*.shiploop-new` |
| Untouched | every workspace-owned file under the scanned paths |

On the operator's yes:

```bash
bash "$MIGRATE" --workspace-dir "$(pwd)"
```

It writes the record `.shiploop/migrated` (first line: the hub version; then the counts, then each
parked file's full diff against its closest shipped version), which doctor reads. A second run is a
no-op that says so.

**Parked files are not served.** For each one, read its diff in `.shiploop/migrated` with the
operator and let them pick: move it to `.shiploop/overrides/<path>` (served from then on, and
`/shiploop:push` can send it upstream), or delete it (the plugin's file runs). Never promote one
without the operator's call: a stale copy edited against an older release can undo a newer fix.

## Phase 4: Converge the config

```bash
bash "$SCAFFOLD" --workspace-dir "$(pwd)" --component config-merge --yes
```

`config-merge` refreshes the bootstrap resolver, the `.githooks` stubs, the workflows, shipped
skills and (thin) rule copies, then runs the merge tier. Every part is additive and idempotent: a second run is a byte-level no-op. It follows
the workspace's install profile (`SHIPLOOP_PROFILE` in `workspace.sh`; none written = full) and never
writes or changes that line.

| Component | Converges | Never does |
|---|---|---|
| `bootstrap` | `scripts/lib/hub-resolve.sh` to the plugin's copy | anything else under `scripts/` |
| `githooks` | the three `.githooks` stubs, an edited stub parked first; `core.hooksPath` | overwrite a full (copied) hook: that is the migration's job |
| `workflows` | `.claude/workflows/*.js`, `.claude/skills/<name>/SKILL.md`, an edited copy parked first | |
| `rules` | thin only: `.claude/rules/shiploop-*.md`, the path-scoped rule packs, kept identical to the plugin's, an edited copy parked first | touch any other rule file |
| `seeds` | fills an absent seed (the profile's CLAUDE.md, rendered with the repo names; the appendix in full only); upgrades one that is **byte-identical to a version shiploop shipped** (`templates/lib/seed-hashes.txt`) | modify a seed with even one byte of local content |
| `readme` | writes `README.md` when absent | overwrite an existing README |
| `gitignore` | writes `.gitignore` when absent; otherwise appends the runtime patterns it lacks (files only shiploop writes) and names every other template pattern it lacks | append any other pattern, which may have been removed on purpose, or reorder an existing `.gitignore` |
| `package-json-merge` | adds harness script keys this `package.json` lacks, plus `dev:<repo>` per sub-repo | overwrite a key you defined, remove a key, reorder yours |
| `workspace-sh-merge` | appends `GOVERN_*` knobs added to the hub seed since you scaffolded, with their doc comments | touch an existing knob, your values, or the identity fields |
| `settings-merge` | adds the env keys `settings.json` lacks; keeps this machine's paths (the worktree base, each linked repo, the duplicate-`CLAUDE.md` exclude) in the untracked `.claude/settings.local.json`, moving them out of `settings.json` when they are exactly those paths; registers each hook declared in `scripts/hooks/` (one entry each, through `$CLAUDE_PROJECT_DIR`) and removes a registry entry whose file is gone | write or touch a hook entry it did not register, or move any other path |

**Edits are parked, not lost.** A stub, workflow, shipped skill or rule copy that differs from the
plugin's is first copied to `.shiploop/overrides-pending/<path>`, with its diff in
`<path>.diff`, then replaced. No list of earlier shipped versions exists for these files, so an
unedited copy from an older release is parked too: read the diff to tell them apart. These are not
script overrides, so never move one to `.shiploop/overrides/`. To keep a local change, put it in a
file of the workspace's own (a workflow or skill under another name, a separate rule file, a hook in
`scripts/hooks/`), then delete the parked copy and its diff. If a different copy is already parked
at that path, the installed file is left as it is and named.

The seed rule is the load-bearing one: a real workspace's `CLAUDE.md` accumulates every promoted
lesson, so an upgrade is gated on a sha256 hit against `seed-hashes.txt`. Byte-identity is the
whole safety argument; anything else is left untouched and silent.

**Never run a WHOLE-FILE writer without the operator's explicit ask**: `workspace-sh`,
`package-json` and `settings` regenerate rather than merge. Force one with e.g.
`bash "$HUB/scaffold.sh" --workspace-dir . --component workspace-sh --yes` after saving your edits.

A `workspace.sh` knob append can change runtime behavior (`GOVERN_AUTONOMY` decides whether PRs
auto-merge): call each one out in the report so the operator tunes it.

## Phase 5: Re-assert sub-repo commit hooks

Each sub-repo is an INDEPENDENT git repo that does not inherit `core.hooksPath`, and a framework
reinstall (husky's `prepare`) silently wipes the attribution and pre-commit hooks installed there.
Re-run the installers, which copy the plugin's hooks:

```bash
HUB="$HUB" bash -s <<'EOF'
source scripts/lib/workspace.sh
source "$HUB/templates/lib/githooks.sh"
for repo in "${REPOS[@]}"; do
  [ -d "$repo/.git" ] || [ -f "$repo/.git" ] || continue
  install_subrepo_attribution_hook "$(pwd)" "$(pwd)/$repo"
  install_subrepo_pre_commit_hook "$(pwd)" "$(pwd)/$repo"
done
EOF
```
Run it under bash, as written, whatever the session's own shell: the lib finds the hooks it copies
through `BASH_SOURCE`, which zsh does not set. From zsh it finds only the workspace's one-line
`.githooks` stubs, and the installers refuse to copy those (a stub in a sub-repo's `.git/hooks/`
fails every commit there).
The pre-commit installer is chain-safe (leaves a non-ours pre-commit in place) and a no-op unless
`WSP_LINT_FIX_CMD` is set.

## Phase 6: Verify (no auth needed)

```bash
npm run doctor                                                      # cheap no-auth smoke, reads the migration record
bash "$SCAFFOLD" --workspace-dir "$(pwd)" --verify                  # bash -n over scripts/ and .githooks
```

## Phase 6b: Re-run the offline tests

Run the same runner as Phase 2b and compare per test. Report EVERY test that went green to red by
name, next to the migration's parked and deleted lists: a red test usually reaches a deleted copy
by its old path (point it at `bash scripts/lib/hub-resolve.sh --run <path>`) or depended on a local
edit that is now parked. If any test regressed, DO NOT leave the workspace stamped as converged:
write the pre-run value back into `scripts/lib/.harness-version` and say so.

## Phase 7: Report

```
── /shiploop:update ──
Hub:         $HUB_V   ($HUB)
Stamp:       $STAMP_V → $HUB_V
Migration:   done this run (N deleted, M parked, K settings hooks, J npm keys, H helpers) | already done | not needed
Parked:      <each .shiploop/overrides-pending/<path> with its diff summary, migration and config merge>, or "none"
Config:
  resolver       refreshed | in-sync
  .githooks      3 stubs | in-sync
  package.json   +govern:trim
  workspace.sh   +GOVERN_VERIFY_FILTER      ← review the default, it changes gate behavior
  settings.json  +BASH_MAX_TIMEOUT_MS · workspace hooks: N declared, registered | in-sync
  seeds          CLAUDE.md left as-is (customized) · CLAUDE-APPENDIX.md upgraded (was unedited)
  .gitignore     lacks 1 template pattern (named), left for the operator
Tests:       <runner> before P pass / after Q pass, green->red: <names or "none">
Preserved:   every operator-defined package.json script, every existing workspace.sh knob value,
             every hook entry of the workspace's own, every seed carrying local edits
Verifiers:   doctor ok · bash -n ok
Next:        review the diff, commit it explicitly (the commands below)
```

The commit adds only paths that exist (or that git still tracks, so a removal is staged):

```bash
for p in scripts .githooks governor package.json .gitignore README.md CLAUDE.md CLAUDE-APPENDIX.md \
  learnings.md queue/tickets.md queue/tickets-parked.md queue/focus.md .claude/settings.json \
  .claude/settings.local.json .claude/commands .claude/agents .claude/workflows .claude/skills \
  .claude/rules .claude/shiploop .shiploop .worktrees/.gitkeep; do
  if [ -n "$(git ls-files -- "$p")" ] || { [ -e "$p" ] && ! git check-ignore -q "$p"; }; then
    git add -A -- "$p"
  fi
done
git commit -m "chore(harness): converge to shiploop v$HUB_V"
```
Stop. Do not push, do not commit: the operator reviews the diff and commits.

## Guarantees
- **Idempotent.** Re-running when in sync prints "up to date" and exits. The migration is a no-op
  once done, and every merge-tier component is a byte-level no-op on a second run.
- **`workspace.sh` values preserved.** Existing knobs are never rewritten; only absent ones are
  appended. The migration only strips a helper that is byte-identical to a shipped version.
- **Operator content is never lost.** An edited copy (script, stub, workflow, shipped skill, rule
  copy) is parked with its diff, never deleted; no
  `package.json` key you defined is overwritten; no hook entry of yours is touched; no seed carrying
  local edits is modified.
- **No network required.** Runs against the local hub clone or plugin install.
- **Fail-closed on a dirty tree.** Refuses rather than clobbers your work.

## Pair with the push direction

A local change to a mechanism file lives in `.shiploop/overrides/<path>`, served in place of the
plugin's file. `/shiploop:push` sends it upstream as a PR against the hub; once the plugin ships it,
the override equals the plugin's file and the SessionStart reconcile deletes it.
