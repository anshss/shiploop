<!--
Thanks for the PR. A few things worth knowing before you check the boxes below:

- This repo's CI runs: shell-script lint (bash -n + conflict-marker scan), manifest validation
  (the two .claude-plugin/*.json and the version agreement), the seed-hash manifest guard, the
  hub-context tests (run from the checkout), the hook tests (templates/hooks/test-*.sh), the govern
  suite sharded over a throwaway scaffolded workspace, and release parity. The govern suite is the
  load-bearing gate — please make sure it is green locally before opening the PR (see
  CONTRIBUTING.md, "Developing").

- External PRs are always human-reviewed. The governor never auto-merges a PR from a
  contributor: the three-factor guard in templates/govern/lib/common.sh checks author, head-branch
  pattern, and same-owner base/head, and only the maintainer's governor login passes all three.
-->

## What this changes

One or two sentences on the outcome. Not the diff — the user-visible or maintainer-visible effect.

## Why

Motivation: which behavior was wrong, missing, or awkward. Link the issue if there is one.

## How (only if non-obvious)

Skip if the diff speaks for itself. Include a note if you changed anything load-bearing:

- The auto-merge guard (`templates/govern/lib/common.sh` `govern::pr_automerge_allowed`).
- `scaffold.sh` scaffolding order or component boundaries.
- `templates/lib/workspace.sh` variable semantics (new variable, changed default, changed meaning).
- The govern test harness idiom (`</dev/null >/tmp/out.log 2>&1 & wait $!`).

## Checklist

- [ ] The full govern suite is **green locally** against a freshly-scaffolded workspace (the loop in `CONTRIBUTING.md` → "Developing"). Paste the passed/failed/total line if convenient.
- [ ] Any new test uses the **safe-redirect + `wait`** idiom (`</dev/null >/tmp/out.log 2>&1 &` + `wait $!`). No inherited TTY, no unbounded blocking.
- [ ] `bash -n` clean on every touched `*.sh` (the CI lint job will re-run this repo-wide).
- [ ] **No workspace-identity strings** in added lines: no private workspace names, no fleet org handles, no internal ticket numbers, no personal tokens or emails. `grep -rn` your own workspace's name over the diff before pushing.
- [ ] **Template-only feature discipline preserved.** A new component has a switch in `templates/lib/profile.sh` with its thin and full defaults, or a new knob ships off. The plugin serves every mechanism file, so every workspace gets a mechanism change with the plugin update; a config or seed change reaches existing workspaces through `/shiploop:update`'s merge tier, and a workspace with no profile line (full) behaves as before.
- [ ] `CHANGELOG.md` updated for anything a user of the harness would see — new opt-in variable, behavior change under an existing flag, new template file, new test. Pure refactors with no user-visible change do not need a line.
- [ ] If this touches the auto-merge guard, a hermetic test under `templates/govern/test/` locks the new invariant.
- [ ] If this touches `scaffold.sh`, `bash scaffold.sh --verify` still passes against a fresh workspace.

## Anything reviewers should know

Trade-offs you considered and rejected, related PRs, follow-up tickets. Optional.
