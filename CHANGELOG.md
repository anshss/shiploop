# Changelog

## 1.20.86 - 2026-12-30

**After updating**

- Run `/shiploop:update` in each workspace. It moves this machine's worktree and linked-repo paths from `.claude/settings.json` to the untracked `.claude/settings.local.json`, adds missing runtime lines to `.gitignore`, and reinstalls the attribution hook, whose comment changed (doctor calls the old copies stale until then).
- If your repo has `eval/labs/select.js`, set `GOVERN_POST_MERGE_SELECT=eval/labs/select.js` in `workspace.sh`. The file is no longer found on its own, and without the setting the full check runs.
- `GOVERN_POST_MERGE_CMD` now needs git 2.38 or newer.

### Added

- **Priorities that last.** `queue/focus.md` keeps lasting leanings beside the current focus, and a session that is already open hears about a change on its next message. `npm run govern:focus` shows the focus, the leanings and the picks behind them. A guessed leaning is saved only after you say yes. `govern:dispatch` records each pick (`--over`, `--why`, `--suggested`), and `govern:status` shows the focus area.
- **Partly finished tickets stay open.** A ticket whose worker graded a Done-when clause "not met" stays in the queue with only those clauses. `npm run govern:resolve -- <N> --accept-unmet` closes it anyway.
- Dispatch skips a ticket whose worker was active in the last 45 minutes. `--again` dispatches it anyway. Starting a worker also says when another one is already on the ticket, or when its packet could not be prepared.
- A hook that crashes is recorded in `governor/hook-errors.log`, and `npm run doctor` reports it.
- `npm run worktree:rm -- --landed <name>` removes a finished worktree only if nothing in it would be lost, and names everything that keeps it.
- `SHIPLOOP_WORKTREE_HOME` puts every workspace's worktrees under one folder.
- `git config shiploop.hooks false` in a repo leaves shiploop's two git hooks out of it, everywhere.
- `land-resolution.sh` takes `--keep-unmet` and `--new-tickets-only`.

### Changed

- **Setup asks one question.** It works out the rest from your repo, shows it in one summary, and applies any change you type. Who uses the project, how changes reach main and how it is tested go into a "This project" section of `CLAUDE.md`, which later updates keep. The autonomy rung is picked with `--autonomy`, and doctor shows it. On `auto`, those notes tell a session to push finished, tested work without asking first. A repo with no remote or no port works. New workspaces start with working rules for deciding, following up and checking results.
- **Resolving checks everything before it merges anything.** If one PR of a multi-repo ticket is red, none of its PRs merge. If a merge fails partway, resolve lists what merged and what did not, and running it again picks up from there. `GOVERN_POST_MERGE_CMD` runs before the merge, on main plus the PR, and a recorded pass no longer expires by default (`GOVERN_POST_MERGE_CACHE_TTL` is 0).
- A ticket that needs a prod migration is refused before its code merges. Apply the migration, then re-run with `--migration-applied`.
- Filing, editing, resolving or landing a ticket is refused with exit 18 when the workspace is not on `main`. It used to push that branch to main. From inside a worktree, these commands work on the main checkout.
- A failed or parked worker report is recorded, so a ticket that fails twice in a row stops being dispatched until you look at it or override the limit.
- `npm run dev` starts repos with no port configured, and exits 1 when nothing started. `npm run sync` exits 1 when a fetch fails, skips repos with no remote, and reports a branch it could not delete.
- Approving externalization files only the tickets the question listed. `--approve` takes ticket ids.
- `/shiploop:compress` audits the worktree that holds the change, refuses an untouched folder, and also checks short rules and rules directly under a heading.
- Releases are refused unless CI is green on the commit being released (`--no-ci-check` overrides), and main and the tag are pushed together or not at all.
- New workspaces' operator preferences forbid testing on production data. An existing workspace keeps its `governor/preferences.md` and `governor/escalations.md`, so it does not get the new text.

### Fixed

- **Work is no longer lost.** Landing a ticket keeps a worktree that still holds uncommitted files or unpushed commits. `worktree:rm`, `--sweep` and `worktree:reap` keep a branch with commits you have not pushed or landed. `/shiploop:push` ports in a worktree of its own and never touches your hub clone's checkout. `/shiploop:update` parks your edits to git hook stubs, workflows, shipped skills and rule copies in `.shiploop/overrides-pending/` with a diff (an unedited copy from an older release is parked too). Setup adds to an existing `package.json`, `settings.json`, `.gitignore`, `CLAUDE.md` or pre-commit hook and never replaces it.
- A commit made after your PR was merged gets a PR of its own instead of being silently left unpushed, and `govern:ship --add` accepts file names with spaces.
- A commit that git refuses is reported as a failure with exit 19, not as a filed or landed ticket. A malformed follow-up ticket in a worker's report is refused before the queue is touched.
- Every worker and subagent gets each rule the first time it touches a matching file, not only the first one in the session, and the session gets the rules again after a compaction. A commit message that mentions a command no longer triggers that command's rules, and a command inside `$(...)` or after a here-document now does.
- Ending a session no longer kills a browser or test run connected to your dev server, a server another open session is using, or anything at all on `/clear`.
- The end-of-turn ticket check finishes within its time limit on large ticket files, no longer goes to the network, counts only commands that ran, and works under macOS's own bash 3.2.
- Files added to the plugin show up in workspaces that use overrides without clearing the temp folder, and a permission rule that names a hook file no longer switches that hook off.
- In a group, a parked or failed ticket keeps its worktree, notes and records, and its history is written under its own number. `govern:spend` counts a worker shared by several tickets once, and shows work done in the session itself as "time on the session".
- Making room for a lesson in `CLAUDE.md` removes one paragraph or bullet, never a whole section.
- `file-ticket.sh` and `ticket-set.sh` stop waiting on an input that never sends anything.
- A verification command interrupted by a signal reports a failure with its output. Saved validation records are no longer shown as current when their commit is not in the checked-out history. Recording a validation with an environment and no commit sha no longer fails on macOS.
- `/shiploop:push` compares your overrides with the published hub, never overwrites a port you finished by hand, and catches workspace names next to an underscore or in a commit message.
- Stuck-worker alerts past the rate limit are listed by name in one line instead of being dropped.
- A repo with no CI is remembered, so later PRs on it no longer wait to confirm that again.
- `worktree:reap -- --yes --strip` works when there is nothing to reap, never deletes a build folder that holds tracked files, and stops if a process has entered the worktree.
- `govern:trim --apply` keeps a rule's indented exceptions and examples with it. Saved verdicts for those blocks are asked again once.
- New workspaces get seed files that only mention files and commands they have, and doctor no longer asks you to install dependencies for a repo that declares none.

## 1.20.85 - 2026-12-22

### Fixed

- Session spend reads a session's start and end from the first and last transcript lines whose own top-level `timestamp` is set. A transcript that opens with a `file-history-snapshot` (its timestamp text sits inside a nested object) no longer leaves the row's `durationMs` and `startTs` empty, so the session line and `govern:spend` show its hours.

## 1.20.84 - 2026-12-22

### Changed

- Session spend is counted in tokens per model, read only from the session's transcripts and its subagent transcripts. The Stop-hook row in `governor/session-spend.jsonl`, `npm run govern:spend -- --session-line` and `npm run govern:spend` show tokens (with a per-model split when more than one model ran) and no dollar figure. Claude Code's `cost-state` entry is no longer read, so a row can no longer freeze on an old entry, and a delta is never computed between rows of two different shapes. Session hours run from a session's first to its last transcript entry.

## 1.20.83 - 2026-12-22

### Added

- The `claude` model profile lists Anthropic's published per-model prices (`PRICES_READ` and a `PRICE_` line per `PICKER` model), so under `SHIPLOOP_MODEL_PROFILE=claude` the session-start model line shows each Claude model's cost relative to the top model, as it does for GLM. Haiku's figure is its price for prompts up to 100,000 tokens.

## 1.20.82 - 2026-12-21

### Added

- New hook `focus-digest.sh` and seed `queue/focus.md`: the file records the operator's current focus (Set, Area, In play, Out), and every session start prints it with the ranking rule: tickets in play first, then work in the focus area, then severity, with the rest marked off-focus. A seeded empty file prints one line saying no focus is recorded; with no file the hook prints nothing. `/shiploop:update` installs the seed in an existing workspace.

## 1.20.81 - 2026-12-20

### Fixed

- `govern:trim --loaded` counts the `CLAUDE.md` files `claudemd-on-touch.sh` delivered in a worktree: the worktree line now reads `<n> (<native> native, <delivered> delivered by claudemd-on-touch)`, and the gap is named only when neither kind of load happened. Before, it named a gap even while the hook was delivering.

## 1.20.80 - 2026-12-20

### Added

- `govern:trim --loaded [--days N]` reports what recent sessions actually loaded: nested `CLAUDE.md` files by path, hook context by hook (and how many crossed 10,000 chars), and how many `CLAUDE.md` loads came from a worktree, naming the gap when a worktree base outside the root loaded none.
- `govern:trim --audit <repo> [--base <ref>] [--allow <file>]` proves a compression lost no rule: every paragraph of the old `CLAUDE.md` must still exist verbatim in a tracked `CLAUDE.md` or appendix unless allowed, and every `Long form:` summary may cite only identifiers its long form holds.
- `govern:trim --preflight <path>` lists what a new `CLAUDE.md` at that path would trip: workflow path filters, `go:embed` patterns, Next.js page config, and change-detection scripts that do not exclude markdown.
- New hook `claudemd-on-touch.sh`: in a worktree outside the workspace root, where Claude Code loads no `CLAUDE.md`, reading or editing a file delivers that repo's sub-repo and directory `CLAUDE.md` files once per session, and again when the branch changed one. A file over 9,500 chars arrives as a pointer to read it.
- `templates/compress/contract.md`, the one text every child gets when `/shiploop:compress` fans out across repos.

### Changed

- `/shiploop:compress` is rewritten around how each file reaches a session. A sub-repo or directory `CLAUDE.md` is compressed into directory `CLAUDE.md` files next to their code plus root summaries that point at their verbatim originals, with a `## Directory rules` index; rule packs stay for command-triggered root rules, each at or under 4,500 chars. The `**Paths:**` lever, which nothing read, is removed.
- `govern:trim --targets` lists every file a session can load, with chars, budget, state and load class: root and local `CLAUDE.md`, `.claude/rules`, `MEMORY.md` and the user-global `CLAUDE.md` (report-only), each sub-repo `CLAUDE.md` (15,000), nested `CLAUDE.md` files and path-scoped rules (8,000), appendices, and every rule pack (4,500). `--sections` and `--file` accept a path addressed through a worktree.
- `doctor` warns for each loaded file over its budget; the root file check still fails.
- `scaffold.sh`'s `claudeMdExcludes` comment says when a worktree's sub-repo `CLAUDE.md` loads natively and when the hook delivers it.

## 1.20.79 - 2026-12-20

### Changed

- `/shiploop:compress` now covers the root `CLAUDE.md`, each sub-repo's `CLAUDE.md` and the appendix, with a per-kind method and a check that a rule's mechanism still exists.
- `govern:trim` gains `--targets`, `--sections` and `--file`; it now flags `npm run` citations whose script is gone and knobs only a doc still names.
- The seed `CLAUDE-APPENDIX.md` no longer contradicts the hub (budget, trim behaviour, removed knobs, restated pack text) and now ships at about 10.6 KB, so a new workspace has room for its own lessons.

### Fixed

- `/shiploop:update` and `/shiploop:setup` snippets no longer break when the command is invoked with arguments.

## 1.20.78 - 2026-12-18

### Fixed

- The dispatch packet's Sub-repo CLAUDE.md line now appears when a ticket's Where or Files names a repo-relative path that exists inside one of the worktree's sub-repos, not only when the path starts with the repo name. Paths that exist in no repo add nothing.

## 1.20.77 - 2026-12-18

### Fixed

- PR hygiene scrub keeps the body intact: removing the internal ticket reference no longer strips markdown bullets, indentation or repeated spaces from the PR body.

## 1.20.76 - 2026-12-18

### Changed

- CI: every govern shard uploads its per-test logs as a `suite-logs-shard-N` artifact, kept 3 days, so a red run carries its full logs.
- CI: a newer push to a pull request cancels that pull request's superseded run. Runs on main and the daily schedule each get their own group, so they never wait on or cancel each other.

## 1.20.75 - 2026-12-18

### Changed

- Contributor flow: `tools/hub-context-pre-push.sh --run-all` runs every hub-context test from a hub checkout with CI's semantics. A hub-root `CLAUDE.md` and `CONTRIBUTING.md` now say a PR does not touch `VERSION`, the manifests or `CHANGELOG.md`; the release is cut after merge.

## 1.20.74 - 2026-12-18

### Removed

**The starter packs (incident-response, why-failed, deploy-drift) and their `SHIPLOOP_PACK_*` switches.**

- `templates/packs/`, the `packs` scaffold component and the three switch rows are gone, with their docs and test.
- A workspace that had switched one on loses the pack's unedited files and its npm scripts on the next `/shiploop:update`. An edited copy stays, and so does an npm script whose command differs from the one the pack installed.
- The purge manifest (`templates/lib/purge.txt`) gains two entry forms for this: `<path> sha256:<hex>` (removes a file only on those exact bytes, then its emptied directories) and `npm:<key> <command>` (removes a `package.json` script only on an exact command match).

## 1.20.73 - 2026-12-18

### Fixed

**The sub-repo hook installers never copy the workspace's one-line `.githooks` stub.**

- `lib/githooks.sh` finds the full hooks it copies through `BASH_SOURCE`. Sourced from zsh, it fell back to the workspace's `.githooks/`, which holds one-line stubs, and copied a stub into each sub-repo's `.git/hooks/`, where it fails every commit. The installers now refuse a stub, name it, and leave the sub-repo's hook as it was; doctor's audit reports `skip` for it.
- `/shiploop:update` runs its sub-repo hook step under bash (`bash -s "$HUB" <<'EOF'`), whatever the session's shell.

## 1.20.72 - 2026-12-18

### Fixed

**Session hours are labeled as time open, which is what they measure.**

- A session row read from Claude Code's cost-state entry now says `durationKind: "wall"`: its duration is the time the session was open, idle time included, not the model's own time. `govern:spend` prints session hours as `Nh open` and says that sessions running side by side each count their own hours; the on-demand session line says `open` too.

## 1.20.71 - 2026-12-18

### Fixed

**The session-spend Stop hook no longer starts an extra model turn at every Stop.**

- `session-spend.sh` printed the session's spend line at Stop as added context, and Claude Code answers added context at Stop with a new model turn that re-sends the whole conversation, so every stop cost at least one more full turn. The hook now writes its row to `governor/session-spend.jsonl` and prints nothing; the line is available on demand as `npm run govern:spend -- --session-line`. The resolve line is unchanged.

## 1.20.70 - 2026-12-18

### Added

**`CONFIGURATION.md` gains one "Specialize" section listing every seam a workspace extends shiploop through.**

- Three words for what a workspace builds: a kit (a domain a session enters), an adapter (a script that calls something and returns facts), and a workspace-owned skill, command, agent or adapter, which the hub never serves and does not aim to promote. A heavy integration is a user-level Claude Code plugin.
- Every seam with what the workspace writes and the file that implements it: `workspace.sh` and its overridable repo helpers, the hooks directory, the dispatch gate, the session-scoped hook helpers, rules on touch, agents, commands, skills and rules, the run probe, the post-merge check, and the harness as a product sub-repo; one-line recipes for a hook, a gate, a Stop guard and a kit; aquanode's seo kit as the worked example.
- `SKILL.md` and the "Harness workspaces" paragraph point at the section instead of restating it.

## 1.20.69 - 2026-12-18

### Added

**Session hooks share one payload reader and one session-marker check.**

- `lib/session-state.sh` gains `govern::hook_payload_once`, which reads a hook's payload from stdin once and exports `session_id`, `transcript_path`, `stop_hook_active` and the whole payload, with or without jq, and `govern::session_marker <dir> <session_id> [<hours>] [--touch]`, which prints `seen` when a marker for the session is younger than the window (default 12 hours) and `new` otherwise, writing the marker only with `--touch`. Both are pure functions a Stop hook of any shape can source.
- `ticket-sweep-reminder.sh` reads its payload and its `GOVERN_SESSION_OPTOUT_DIR` marker through them, with unchanged behavior.

## 1.20.68 - 2026-12-18

### Added

**A workspace gets one dispatch gate of its own, `wsp_pre_dispatch_gate`.**

- When a workspace's `workspace.sh` defines `wsp_pre_dispatch_gate`, `pre-dispatch-check.sh` calls it with the ticket number after every hub gate has passed and folds its verdict into its own line: return 0 to proceed, 1 to skip or 2 to refuse, with the reason on stdout. Any other exit, or a skip or refuse with no reason, proceeds and prints the function's stderr as information, so a broken gate never drops work. In a plan, a refused member leaves its batch and the rest proceed.
- `govern:dispatch` prints no spawn call on a skip or refuse; a worker spawned directly receives the verdict as context. The function is documented in the `workspace.sh` template beside `wsp_post_merge_cmd`, and in `CONFIGURATION.md`, with an example that reads the ticket through `govern::ticket_block`.

## 1.20.67 - 2026-12-18

### Added

**A workspace's own hooks declare themselves in `scripts/hooks/`, and `settings-merge` registers them.**

- A workspace hook is a file `scripts/hooks/<name>.sh` whose header declares it: `# event:`, and optionally `# matcher:`, `# timeout:`, `# component:` and `# what:`. `scaffold.sh --component settings-merge` (run by `/shiploop:update`) gives each declared hook one entry in `.claude/settings.json` under its event, `bash "${CLAUDE_PROJECT_DIR}/scripts/lib/hub-resolve.sh" --hook scripts/hooks/<name>.sh`, so the same entry runs from the main checkout and every worktree, and removes such an entry when its file is gone. An entry the workspace wrote by hand is never touched.
- The hook runner switches a workspace hook by the component its header names, the same way it switches the plugin's own hooks (a name outside the profile table is read from the environment, then from `workspace.sh`), and runs the workspace's file with the plugin hook contract. A hook with no `# component:` always runs.
- `doctor` gains a "workspace hooks" section: each declared hook with its event, matcher and component, and each settings entry the registry does not own, listed as undeclared. A hook's declared component is not reported as an unread knob.

## 1.20.66 - 2026-12-18

### Added

**Doctor lists the workspace knobs nothing in the hub reads.**

- A new `doctor` section, "knobs nothing reads", prints one information line for each `GOVERN_*` or `SHIPLOOP_*` name the workspace's `scripts/lib/workspace.sh` sets that no template, hook, command, tool, `scaffold.sh`, `SKILL.md` or `CONFIGURATION.md` of the hub mentions. The list is computed from the hub at run time and prints nothing when every name is read.

## 1.20.65 - 2026-12-18

### Added

**The Stop and resolve moments carry one fact line each about spend.**

- At Stop, `session-spend.sh` adds one line of context after writing its row: the session's cost and hours and the change since its previous Stop (the first Stop of a session has no change clause).
- `resolve-ticket.sh` prints one line beside its landed line: the ticket's tokens, worker minutes, CI-wait minutes and retries.
- Both lines come from the functions `govern:spend --session-line` and `--ticket-line` call, are omitted when their data is absent, carry no threshold or verdict, and are switched by `SHIPLOOP_SPEND_AWARENESS`.

## 1.20.64 - 2026-12-18

### Added

**`npm run govern:spend` reads what sessions and tickets have cost.**

- New `govern:spend` (`templates/govern/spend.sh`): the last 7 and 30 days, session dollars, hours and tokens from the workspace's own transcripts (so it needs no shiploop file) and older sessions from `governor/session-spend.jsonl`, ticket tokens, worker minutes, CI-wait minutes and retries from the ticket history, and the five most expensive tickets by tokens. Two ratios print with their inputs: CI wait share (CI wait over elapsed, per ticket and the mean) and retry rate (attempts per resolved ticket, per repo and per model). Every aggregate names its window and source, and the output carries no verdict.
- `-- --ticket <N>` prints one ticket's row, `-- --json` the same data as one object, and `--ticket-line` and `--session-line` print the one-line facts for a ticket and a session.

## 1.20.63 - 2026-12-18

### Added

**Each session's spend is recorded at Stop, and a resolved ticket's history row carries its own time.**

- New Stop hook `session-spend.sh` (component `SHIPLOOP_SPEND_AWARENESS`, on in both profiles, `GOVERN_SESSION_SPEND=0` to silence) appends one row per Stop to `governor/session-spend.jsonl`: the session's tokens, cost and duration, and the change since its previous Stop. The cost is the transcript's reported total when it carries one, else the summed usage priced through the active model profile; a model the profile does not price carries no cost.
- The ticket history row `resolve-ticket.sh` writes gains `elapsedMs`, `turns`, `pr`, `prCreatedAt` and `prMergedAt`, derived at resolve from the worker transcripts and the PR.

## 1.20.62 - 2026-12-18

### Removed

**The model-ladder helpers with no production caller are gone.**

`govern::model_ceiling`, `govern::model_rank` and `govern::session_model` are deleted along with their memo variables, the `GOVERN_SESSION_MODEL` / `GOVERN_SESSION_MODEL_TAIL` test seam, and the test section that exercised them. No shipped script called them once the model clamp was removed. Model routing is unchanged: the router still caps a spawn against the profile's `PICKER` order, and the `SESSION_MODEL` profile knob that `launcher-setup.sh` reads is untouched. CONFIGURATION.md's ladder description now states that behavior without naming the deleted functions.

## 1.20.61 - 2026-12-18

### Fixed

**Every GOVERN_* name is now classified, and the public docs match the code.**

- CONFIGURATION.md carries a full GOVERN_* census: operator knobs documented with defaults, cross-script internal contracts listed tersely in a new section, and test-harness seams renamed off the GOVERN_ prefix (`SUITE_*`), shrinking the namespace to names a human might actually set. The dead model-ceiling pair (`govern::model_clamp`, `GOVERN_MODEL_CEILING`, `test-model-ceiling.sh`) is deleted. `WORKTREE_BASE` has its own row.
- README and SKILL.md no longer advertise commands that do not exist (`/shiploop:flows extract`, `npm run tail`, `npm run govern:context-budgets`) and now document the ones that do (`validation:record`, `validation:find`, `/shiploop:validated`). The merge-guard sentence states the real defaults (author/fork checks, branch-pattern check opt-in via `GOVERN_MERGE_BRANCH_GUARD=1`), the "every knob in one file" claim now points at CONFIGURATION.md for script-level and pre-source knobs, and the hooks list matches `hooks/hooks.json`.

**The steer count is per worker, and the resolve nudge stays silent while the resolve runs.**

- `advisor-steer-guard.sh` keeps one counter per worker instead of one per session, so "Steer N to <worker>" names that worker's own count; retry agents share their base worker's counter, cap semantics unchanged.
- `ticket-sweep-reminder.sh` withholds the "worker reported resolved, run govern:resolve" nudge while a resolve for that ticket is running (transcript form or live process) and reports it once the resolve has ended without landing the ticket, instead of nudging the operator to start a resolve that is already in flight.

## 1.20.60 - 2026-12-18

### Added

**Validation records can be found and weighed before re-running a live verification.**

A validation record carries structured fields: per-repo verified sha, environment, covered paths, date and what was proved, written by `validation-record.sh` (new `--sha`, `--env`, `--paths`, `--proved`) and filled in by the resolve path from the worker report's `validatedShas`, `environment` and `measured`. Existing records are never rewritten.
New `npm run validation:find -- <path|word>...` lists records covering those paths, each marked `current` or `stale` against HEAD (stale names the commits since), older records as `unstructured`, plus records related by word.
The dispatch packet lists, in one line, the records overlapping the ticket's Where.
Worker doctrine says to check before a live verification that costs a deploy, a billable run or a long job; a path match never substitutes for the worker's judgment.

## 1.20.59 - 2026-12-18

### Fixed

**Leftovers from the rework are gone, and doctor names workspace scripts that still call a deleted copy.**

- `doctor` has a new information section, "scripts naming a deleted copy": each tracked workspace file that names a `scripts/govern/`, `scripts/worktree/` or `scripts/hooks/` path that exists neither at the workspace root nor under a declared repo, with file:line. Comment lines in shell scripts and `.gitignore` entries are skipped. A workspace script that sourced a copied library before the migration fails silently without this.
- CONFIGURATION.md shows how a workspace's own script sources a plugin library (export `GOVERN_WS_ROOT` and `SHIPLOOP_PLUGIN_ROOT`, source `scripts/lib/hub-resolve.sh`, then `shiploop_resolve`), checked by a test that runs the snippet from the doc.
- Removed the leftover flow-registry seed; the seed appendix no longer lists `govern:validations`; the `workspace.sh` template and `preferences.md` no longer point at `govern:health` or `decisions-log.md`; worker doctrine no longer names a `Type:` ticket field.

## 1.20.58 - 2026-12-18

### Fixed

**The migration no longer mistakes an older released resolver for an edited copy.**

- `scripts/lib/hub-resolve.sh` in a migrated workspace that matches any released resolver is treated as an older release: the migration plans nothing for it and `doctor` no longer reports `migration pending: ... 1 to park` after a resolver change. `/shiploop:update` refreshes it as before. A resolver that matches no release still parks.
- `templates/migration/resolver-hashes.txt` lists every resolver released after the frozen migration inputs; a test fails when the current resolver's hash is missing from it, and CONTRIBUTING says to append it in the same PR.

## 1.20.57 - 2026-12-18

### Changed

**Install beside an existing repo without moving it.**

- `/shiploop:setup` on an existing single repo creates a sibling `<repo>-workspace/` folder by default, with the repo linked in by symlink, so the repo's path, `.git` and history stay where they were. Wrapping (moving the repo's contents into a subfolder of a new workspace root) stays available as an explicit choice.
- The workspace's `.claude/settings.json` lists each linked repo's real path under `permissions.additionalDirectories`, so a session opened in the workspace can read and edit the repo. A merge into existing settings adds only missing entries.
- A session opened inside the linked repo itself gets one SessionStart line naming the workspace to open Claude in; shiploop's hooks stay off there.
- The workspace `.gitignore` lists each sub-repo without a trailing slash, so a symlinked repo is ignored like a directory.
- Fixes: a single-repo scaffold gets a root `npm test` (plus `test:<repo>` for each repo with a detected test command) and never overwrites an existing `test` key; setup's hook-install step runs under bash, so it works when the session shell is zsh; SECURITY.md names the plugin install.

## 1.20.56 - 2026-12-17

### Changed

**Thin by default: install profiles, the ability habit, native path rules, starter packs.**

- Install profiles: `SHIPLOOP_PROFILE=thin|full` in `workspace.sh` sets each component's default, and each component has its own switch (`SHIPLOOP_<NAME>=0|1`, or its existing `GOVERN_*` knob) that overrides it; the hook runner skips a hook whose component is off. A new install writes `thin`: worktrees, the learnings digest, the ability habit, workers (queue, dispatch, packets, resolve, worker agents), model profiles and the background-task hold, with the router posture, Stop bookkeeping, rule packs, steer report, escalations, lesson pipeline and main-checkout check off. A workspace with no profile line is `full` and runs as before.
- The ability habit: when a session runs the same command or edits the same file repeatedly, one context line suggests turning it into a script, skill or rule; it never blocks or creates anything. `doctor` also lists the workspace's own scripts, skills and commands that nothing calls and no transcript shows in use, as information.
- The thin seed `CLAUDE.md` says what is installed, how to switch each piece on, and the ability habit, with no advisor-posture prohibition; repo and workspace names come from the repo, not the outer folder. Path-scoped guidance ships as native `.claude/rules/*.md` with `paths:`.
- Three opt-in starter packs, off in both profiles: incident response, a failure-diagnosis command, and a deploy-drift check.
- Fixes: `dev.sh` fails when one repo's dev command dies; `worktree:new` without a bootstrap prints how to install dependencies; in a thin install doctor reports missing `gh` auth, `gh` or a remote as information. Setup states that wrapping moves the repo's contents into a subfolder of the folder, which becomes the workspace root. The legacy commands-only `install.sh` is gone; the README describes the thin default, each switch and pack, and the real install paths.

## 1.20.55 - 2026-12-17

### Changed

**verify-filter says when a PASS came from the last stage of a pipe.**

- When the wrapped command contains a pipe and passes, `verify-filter.sh` prints one caution line: the exit code is the last stage's, so a failing first stage can read as PASS (`head`, `tail` and `grep` exit 0 on output they produced). It names how to check the first stage (re-run without the pipe, or with `set -o pipefail`). The exit code is unchanged, nothing is blocked, and an unpiped or failed run prints nothing extra.

## 1.20.54 - 2026-12-17

### Changed

**Serve every mechanism file from the plugin; retire workspace copies once.**

- Scaffold installs no mechanism file and writes no shiploop hook entry into `settings.json`. A workspace holds its config (`scripts/lib/workspace.sh`), the bootstrap `scripts/lib/hub-resolve.sh` that every npm script runs through, one-line `.githooks` stubs, seeds, and its own scripts and hooks; a mechanism change reaches every workspace with the plugin update.
- `/shiploop:update` shrinks to seeds and config, plus a one-time migration (`templates/migration/migrate.sh`) for a workspace an older scaffold filled with copies. It deletes each copy whose bytes match a version shiploop shipped, parks any edited copy in `.shiploop/overrides-pending/` (not served, so the plugin's current file runs; promote one to `.shiploop/overrides/` or drop it), rewrites `package.json` harness keys to run through the resolver, removes shiploop's own hook entries from settings while keeping the workspace's, strips `workspace.sh` helpers that match a shipped version, and clears leftovers such as `governor/index/` and an empty flows registry. `--dry-run` prints the whole plan and writes nothing, `--check` reports whether work remains, and a second run is a no-op.
- The machinery that kept copies honest is gone: the generated hash manifest (kept only as the migration's frozen input), its generator and CI check, keep-local-edit logic, mechanism entries in the purge and relocation lists, copy-drift reporting, and the per-version shims for workspaces older than 1.20.36. `/validated` is served from one place.
- Shipped agent and command texts name scripts through the resolver, so they work in a migrated workspace.

## 1.20.53 - 2026-12-16

### Changed

**Send workspace overrides upstream through a subagent porter.**

- A workspace improves a plugin file by writing its own version at `.shiploop/overrides/<path>`, and `/push` takes that folder as its input: `sync-port.sh --dry-run` lists the overrides that differ from the hub's file, `--prepare` cuts a branch in the hub clone and writes the porter's instructions, the `/push` session spawns the porter as a subagent to genericize each override, and `--finish` validates and opens the PR. It needs no hash history or sync marker, and the PR contains only the overrides' own files.
- No headless `claude -p` spawn remains in the shipped scripts: the porter's spawn, its model, permission and timeout knobs and the parse probes that served only it are gone. `govern::claude_flag_parses` stays for the next CLI flag.
- Override lifecycle at SessionStart: an override identical to the plugin's file is deleted, and an override that shadows a newer upstream version, or that has not been pushed, is reported as context.
- A session outside the hub never edits the plugin directory; a local improvement is written as an override.

## 1.20.52 - 2026-12-16

### Changed

**Serve hooks, scripts and agents from the plugin.**

- The plugin registers every shiploop hook in its `hooks/hooks.json` (16 entries, with the events, matchers and timeouts the scaffolded settings use). Each runs through one runner, `templates/lib/hub-resolve.sh --hook`, which exits at once and silently outside a shiploop workspace, and stays silent in a workspace whose `settings.json` still registers its own copy of that hook, so no hook fires twice before a workspace drops its copies. Outside a workspace a hook costs about 13 ms per call against a 6 ms bare shell.
- One resolver finds the plugin at run time (`SHIPLOOP_PLUGIN_ROOT` first, then the plugin root Claude Code passes, the installed-plugin records, the skills link) and serves `<workspace>/.shiploop/overrides/<path>` when it exists, else the plugin's file. New installs' npm scripts run through it; `SHIPLOOP_PLUGIN_ROOT` points a workspace at a hub checkout for testing.
- `workspace.sh` is config only. The helper functions live in `templates/lib/workspace-lib.sh` and fill in only what a workspace's config does not define, so a helper added to the plugin reaches every workspace, and `npm run dev` no longer fails on a missing `wsp_repo_portvar`.
- Agents are served as `shiploop:worker`, `shiploop:worker-retry`, `shiploop:lookup`, `shiploop:investigator` and `shiploop:investigator-retry`, and `govern:dispatch` prints `shiploop:worker`. Every check accepts the plugin-scoped and the bare name. Claude Code ignores `permissionMode` in plugin agents, so a worker runs in the permission mode of the session that dispatched it: run the advisor in bypassPermissions or auto mode for workers that do not stop to ask. `scaffold.sh --worker-max-turns` is gone.
- `worktree:rm` and `worktree:reap` require `facts.sh` and stop with an error without it, instead of proceeding with an empty process scan.

## 1.20.51 - 2026-12-16

### Changed

**One ticket parser: every reader of the queue goes through lib/tickets.sh, and lint uses the same one.**

- `templates/govern/lib/tickets.sh` owns the `tickets.md` format: one heading rule (fence-aware), one field rule (a bold, bulleted or plain `Label:` form for the known field names; a value runs to the next field, rule or heading), one dependency field (`**Depends on:**`), paths (`**Files:**`, then `**Where:**`), numbering, and the dispatch prompt line. Every reader in the govern scripts and hooks calls it, and `lint-tickets.sh` reports what the same parser sees; 85 inline matchers became 0, and a test fails on a new one. The on-disk format does not change.
- One locked field writer: `npm run govern:ticket-set -- <N> <Label>` (value on stdin) rewrites only that field of that ticket under the bookkeep lock, aborts when the line delta is not the field's own, then commits and pushes the way filing does.
- A failed push makes `file-ticket.sh` and `ticket-set.sh` exit non-zero and say the change is unpublished; filing prints no number.
- Numbering is max(highest heading, `.ticket-seq`) + 1; the commit-subject scan is gone, and landing raises `.ticket-seq` before it deletes a block, so a resolved number never comes back.
- The "possible duplicate" note goes to the filer on stderr and is no longer written into the ticket body. `govern::ticket_precision`, the last reader of the retired `**Precision:**` field, is deleted, and the bullet-prefixed-field lint fault is gone now that readers read a bulleted field.

## 1.20.50 - 2026-12-16

### Changed

**One owner per PR, CI and worktree fact, one lock, and a ticket-worktree-PR record written at dispatch.**

- `templates/govern/lib/facts.sh` owns every fact the harness reads about a PR, its CI, a worktree or a ticket: `pr_state` (squash-aware, so a squash-merged PR reads merged everywhere), `pr_head_is`, `pr_base_is`, `branch_prs`, `ci_state`, `worktree_busy`, `ticket_resolved` and the record readers. merge-pr, ship, status, escalations, landing, reap and `worktree:rm` read through it; no `gh pr view --json state` call remains outside it, and `find_pr` is gone.
- CI: a pending check whose check run already carries a conclusion counts as finished with that conclusion, and a failed job that ran zero steps and left no log reads `refused` (an account-side refusal such as billing). Resolve parks on a refusal instead of treating it as red CI.
- Dispatch records: `dispatch-packet.sh` writes one record per ticket (worktree, branch, base, PRs) into `.worktrees/registry.json`, and resolve, merge-pr, rm, reap and status read it. `governor/dispatch-worktrees/` is no longer written; existing stamp files are converted into records on first use, so worktrees in flight keep their link.
- merge-pr refuses a PR whose base is not the expected branch (exit 8) or whose head is not the worker's branch head (exit 7), and squash-merges with an explicit empty body, so no branch commit message reaches the public merge commit. Resolve keeps a worktree that still has a process running in it and names the process; `worktree:rm --sweep` removes it once idle.
- One lock primitive in `templates/govern/lib/lock.sh`, sourced by common.sh and the worktree registry. No caller proceeds unlocked: a lock still held after 60s makes the caller refuse and name the holder, and a landing push that fails every retry exits non-zero.

## 1.20.49 - 2026-12-16

### Changed

**Hooks report facts to the advisor instead of blocking it; only a worker spawning a worker stays a deny.**

- `router-posture-guard.sh` keeps one deny, a worker spawning a worker, decided from the payload. The VERIFY-FILTER deny and its command rewrite, the proposal-gate, dispatch-gate and ticket-route denies are gone. The unwrapped-runner advisory now reads the command word of each pipeline stage, so quoted text, heredoc bodies and `echo`/`printf` payloads never match, `npm run [-s|--prefix <dir>] vf` counts as wrapped, and output already bounded by `tail`/`head`/`grep`/`wc` or redirected to a file is silent. On a worker spawn the hook reuses or cuts a packet whatever the verdict and puts the verdict and packet path in context, without the ticket blocks.
- `advisor-steer-guard.sh` never denies; it reports how many steers a worker has had this session. `GOVERN_STEER_CAP` is gone.
- The Stop checkpoint in `ticket-sweep-reminder.sh` blocks only on facts in the session's own transcript (a `tickets.md` write, `file-ticket.sh`, `govern:resolve`, `govern:ship`, `gh pr create`, or a resolved report for a worker this session spawned whose ticket is still open), once per fact, judged by a state key and by the transcript itself so a resumed session does not repeat it. Lint faults and validation notes ride in that block only when present and only for tickets the session touched. Another session's commit or a pull no longer trips it: the shared-workspace fingerprint and `session-snapshot.sh` are deleted.
- `agent-progress-guard.sh` keeps only the background-wait hold; the STALL/LOOP/ERRORS block, `govern::early_abort_*` and their knobs are deleted.
- `pre-dispatch-check.sh`: a ticket missing from origin/main and hub-ahead drift are warnings and dispatch proceeds; a verdict the spawn hook recomputes records nothing a second time.
- `rules-on-touch.sh` decides search-only per command segment, so a compound read-only command fires no pack.
- `govern::is_operator_prompt` (in `lib/common.sh`, for workspace-local routers too) keeps prompt routers silent on task-notification turns. The inline-work warning no longer fires inside subagents. When a model profile's role model is capped by the session model, the child-usage line says so.
- The seed `tickets.md` has no numbered example ticket; the field list is an HTML comment. The reminder banner names the one dispatch procedure.

## 1.20.48 - 2026-12-16

### Changed

**Workers can message the advisor again, operator rules reach every packet, worker doctrine lives in worker.md, and every doc gives one dispatch procedure.**

- Workers ask the advisor directly: a worker that needs an answer only the advisor has sends one scoped `SendMessage` to the session that dispatched it and waits. `advisor-consult.sh`, its ledger in `lib/common.sh`, the `GOVERN_ADVISOR*` knobs and the packet's budget line are gone; the consult gate was off by default, so every claim had answered "disabled".
- Operator rules from answered escalations reach every worker: `dispatch-packet.sh` appends an "## Operator rules" section with `governor/preferences.md` when it holds a rule line. Nothing had read that file since the headless launcher was retired.
- One worker doctrine: `worker-prompt.md` is deleted, and what a worker needed from it (the stop valve, the report schema) lives in `.claude/agents/worker.md`. The packet carries per-ticket data and the operator rules only, without the `Created:`, `Role:`/`Model:` and budget lines. worker.md says what the packet provides, and adds a rule that one worker at a time drives a shared browser profile and a stated exception for gitignored files that exist only in the main checkout.
- Retry agents are generated: `tools/gen-retry-agents.sh` writes `worker-retry.md` and `investigator-retry.md` from their bases, changing only name, description and model, and `test-retry-agents-generated.sh` fails on drift.
- Reports: one `prs` array of `{repo,number,url}` objects, read everywhere through `govern::report_prs`, which still accepts older reports that carry `pr`. `crossRefs`, `validation.required` and `notes` are gone. Resolve prints a report's `doneWhen` entries (one per Done-when clause, with evidence), its `mainCheckout` paths and a parked or failed report's `escalation`, and refuses nothing on them.
- One dispatch procedure in every doc: `npm run govern:dispatch -- <N>[,<N>] [--model <id>]` is the front door, `govern:pre-dispatch` and `govern:dispatch-packet` are its internal steps, and the spawn hook cuts a packet as the fallback; advisor docs say to run `govern:resolve` in the background. Claims that were no longer true (PR reuse, headless MCP tokens, watchdog resume, deleted subsystems) are fixed in SKILL.md, README.md, `governor/README.md` and the seeds.

## 1.20.47 - 2026-12-15

### Changed

**One doctor, a documented knob set, and workspace state that cleans up after itself.**

- One health command: `doctor.sh` folds in config-check and context-budgets (both deleted, added to purge.txt), adds the escalations-awaiting-answer count, and drops the "CLAUDE.md over budget" line from the SessionStart digest; the npm scripts list is generated once in scaffold.sh and `setup.md` points at doctor.
- Knobs: dead and path-seam `GOVERN_*` names are gone (243 → 228 distinct in the hub tree); every workspace-relative path in `govern/lib/common.sh` derives from `GOVERN_WS_ROOT`, so tests point it at a fixture instead of setting per-file overrides; remaining knobs are documented in CONFIGURATION.md (new "Doctor and health" section); assert.sh's forced-off list is trimmed to what exists and its comment now cites the narrowed rule 12. The kept features' knobs (externalize, lesson pipeline, escalations, /shiploop:compress, post-merge gate, batches, port slots, fleet monitor and worker alerts, tokenjam-era features, GOVERN_SESSION_OPTOUT_DIR, GOVERN_ALLOW_EMPTY_RESOLVE) are untouched.
- Session state cleans up after itself: per-session hook state lives under `$TMPDIR/shiploop-<session_id>/` and is removed at SessionEnd; landing a ticket removes its `governor/reports/N.json`, `governor/agents/N/` and `.bg-ledger` entries; gitignore lines for markers nothing writes are gone; the dead state files in the ticket are added to purge.txt; `governor/decisions-log.md` and `governor/improvements.md` are no longer seeded.
- Latent bug fixed on the way: `govern::pull_rebase_autostash` inspected the index from the caller's subdirectory, so a co-tenant conflict could ship undetected and wedge the shared checkout; it now inspects repo-wide from the toplevel. The suite runner also binds /dev/null to each test's stdin so no test can consume the shard order file (found via a CI red this release fixes: a session-end test swallowed the next test's name).

## 1.20.46 - 2026-12-15

### Changed

**Internals: dead functions deleted, lesson routing split out with a visible failure, one migration refusal.**

- Five functions with no non-test caller are deleted (`govern::otel_attrs`, `govern::severity_rank`, `govern::sync_port_collision_tickets`, `govern::cumulative_tokens`, `govern::model_max` in `lib/common.sh`; `wt_registry_alloc_slot` and `wt_registry_add` in the worktree registry, whose atomic path `wt_registry_alloc_and_register` covers). `claude_flag_parses` stays: it is the parse probe the next new CLI flag needs.
- LessonPatch routing moves out of `land-resolution.sh` into `templates/govern/lesson-route.sh`, which resolve calls after landing; a lesson failure now prints at resolve level instead of only a log line, and the lesson commits separately under the booking lock with a CAS-retry push. The ladder-only fields are trimmed; `claudemd-trim.sh` stays manual-only and the dead `--enforce-budgets` mention is gone.
- Migrations: `GOVERN_MIGRATE_CMD` and the apply path are deleted; one refusal covers any needed migration ("needs a prod migration (<name>): apply it by hand, then re-run with --no-merge"). The local-first carve-out keeps destructive migrations refusing.
- `retryClass` had no writer and no doc mention left, so the history schema needed no edit.

## 1.20.45 - 2026-12-15

### Removed

**Delete what nothing uses: validation jobs and flows, event log and statusline, codebase index, staleness gate, five unused commands, five dead ticket fields.**

- The validation-job and flows machinery (~1,700 lines: `run-validation.sh`, `govern-validations.sh`, `validations-pending-apply.sh`, `lint-validation-refs.sh`, the flows scripts, `lib/flows.sh`, `lib/valjob.sh`, `lib/valpending.sh`, the SessionStart validations hook, `/flows`) is gone, with the flows advisory in `ticket-sweep-reminder.sh`, the `Flow:` read on the escalation kill path, the flow stamp in `land-resolution.sh` and `--flow` in `file-ticket.sh`. `validation-record.sh` and its call on the resolve path stay.
- The event log and statusline are gone: `worker-event-emit.sh` and its hook wiring, `govern::event`, the statusline scripts and `/shiploop:statusline`, the event parts of `status.sh` and `fleet-monitor.sh` (the worker-alerts path stays), and `GOVERN_EVENTS*` / `GOVERN_STATUSLINE*`.
- The codebase index is gone: `codebase-index.sh`, the build call in resolve, `GOVERN_INDEX*`, and the `governor/index/` pointer in `worker-prompt.md`.
- The staleness gate is gone: its call in `pre-dispatch-check.sh`, `GOVERN_STALENESS_*` and its tests.
- Five dead ticket fields (`Fix-Files-Contain`, `Precision`, `Test`, `Blocks`, inert `Model`/`Effort`) and five unused commands (`npm run tail`, `worktree:exec`, the `npm run worktree` alias, `govern:health`, `govern:dry-run`, plus `resolve-labs-select.sh` and `GOVERN_POST_MERGE_LABS_SELECT`) are deleted, with `install-semaphore.sh`, the never-set knobs listed in the ticket, and the tests for everything removed.

## 1.20.44 - 2026-12-15

### Changed

**Every model name a session reads is true under the active family, and the session-start line gives the family's price ratios.**

- Under `SHIPLOOP_MODEL_PROFILE`, the once-per-session banner and the router-posture guard texts name the profile's own models for `lookup` and `investigator`, each marked capped at your model, and say that any other agent type runs on your own model and that a `Model: <id>` first prompt line picks any family model, up or down. With no profile the text is unchanged.
- A profile may carry `PRICE_<model>` lines (the vendor's list price, USD per 1M tokens: input, cached input, output) and `PRICES_READ`. `model-family-line.sh` prints each priced model's cost relative to the top model and the date the prices were read; `glm.conf` carries the z.ai list prices (glm-5.3 at 1x, glm-5.3-flash at 0.11x of glm-5.4).
- `glm.conf` states why no role uses glm-5.3: it is listed at glm-5.4's price.
- The seed `CLAUDE.md`, `governor/README.md`, `README.md`, `dispatch-packet.sh` usage, `dispatch.sh`, `file-ticket.sh` and the seed `tickets.md` say what holds with no profile and what holds under one. The seed `CLAUDE.md` also says a fan-out of similar children rarely needs the session's own model and a child past about 100 turns re-reads its whole context every turn.
- `govern::model_family` and its test are removed (nothing called it); an update deletes the test from a workspace through `purge.txt`.
- Comments and descriptions in `router-posture-reminder.sh`, `deep-research.js`, `staleness-gate.sh` and `SKILL.md` state the mechanism instead of a claimed saving.

### Added

**Each finished subagent comes back with one line naming its model, turn count and whole-run token totals.**

- A foreground child's return (PostToolUse on `Agent`) carries the line, with input, cache read, cache write and output tokens summed from its transcript.
- A background child gets a line naming its model at launch, and the usage line on the turn its report arrives (UserPromptSubmit).
- `GOVERN_CHILD_USAGE_LINE=0` turns it off. The hook is `templates/hooks/child-usage-line.sh`.

## 1.20.43 - 2026-12-15

### Changed

**A worker goes only when the operator asks, and a chat running a harness keeps to the run.**

- The seed `CLAUDE.md` now reads: lookups and investigations need no permission, a worker goes only when the operator names the ticket or says go, filing a ticket needs no permission and a ticket existing is not an ask, and in a chat that is running a harness the run is the job (note problems, stop and tell the operator if a harness defect blocks the run, the fix lands between runs). The routing row and the start-of-chat reminder say the same, so a `## #N` block existing no longer reads as a reason to send a worker. Existing workspaces carry their own `CLAUDE.md`, which an update never rewrites: copy the paragraph over by hand.
- New `GOVERN_HARNESS_AGENT_TYPES` (comma list, default empty): saved subagent types a workspace defines itself. `router-posture-guard.sh` lets them through where it lets `lookup`, `investigator` and `investigator-retry` through, so a workspace no longer hand-edits the hook to add its own type. Nothing else reads it, and unset behaves as before.
- `CONFIGURATION.md` gains a "Harness workspaces" section: who decides what may change during a run, when to set `GOVERN_RUN_PROBE` with `GOVERN_POST_MERGE_SYNC=1`, and where a workspace's own subagent types go.

## 1.20.42 - 2026-12-15

### Changed

**sync-port opens its PR and stops there unless asked to merge, and pieces nothing calls are gone.**

- Behavior change: `sync-port.sh` defaults `GOVERN_SYNC_PORT_NO_MERGE` to `1`, so a direct run ports, validates and opens the PR for review. Merging takes an explicit `--merge` (or `GOVERN_SYNC_PORT_NO_MERGE=0`). `/shiploop:push` is unchanged.
- `select-ticket.sh` and `deterministic-apply.sh` had no caller and are removed with their tests; an update deletes them from a workspace through `purge.txt`. The `GOVERN_DETERMINISTIC` rows are gone from `CONFIGURATION.md`.
- `GOVERN_PARALLEL_DEFAULT`, `GOVERN_WORKER_MODEL` and `GOVERN_WORKER_ESCALATION_MODEL` are gone from the template `workspace.sh`, and nothing read them. A workspace's existing copies stay in place and do nothing.
- `file-ticket.sh` no longer waits on a run lock nothing creates, and `common.sh` no longer reads a `.run-id` file nothing writes.

### Fixed

- Docs and code comments (`workspace.sh`, `CONFIGURATION.md`, `SKILL.md`, the setup, update, statusline, flows and push commands, hooks and govern scripts) describe what runs today: a session dispatches the tickets the operator names, and nothing runs on its own.

## 1.20.41 - 2026-12-15

### Fixed

**Filing a ticket flags a possible duplicate that names the same file as an open ticket, even when the titles share no words.**

- `file-ticket.sh` keeps its title check and also compares file paths (a token with a slash and an extension) in the new ticket's `**Where:**` field against each open ticket's Where field, bullet lists included. A shared path prepends the same advisory `⚠ possible duplicate of #M` marker, naming the shared path. It never blocks a filing.

## 1.20.40 - 2026-12-15

### Changed

**An update keeps only the files you edited locally; every other file of their group upgrades.**

- Behavior change: `mechanism_install_component` decides the keep per file, not per component. A file with local edits is kept with its `<file>.shiploop-new`, exactly as before; every other file of the same component upgrades normally (an absent file is copied, an identical one skipped, a shipped version overwritten). The workspace still does not stamp `.harness-version` while any file is kept, and the KEPT summary names only the edited files. `--overwrite-local-edits` is unchanged.

### Fixed

- The plugin and marketplace descriptions say a worker's model comes from the session's model family (`sonnet` on a plain Claude session) and that the advisor names another for one dispatch when the work needs it. They no longer describe automatic escalation, and `backlog` and `ticket-queue` are gone from the keywords and tags.
- The rule-pack docs (seed `CLAUDE.md` and `CLAUDE-APPENDIX.md`, `SKILL.md`, `/shiploop:compress`) say a worker loads the main checkout's root `CLAUDE.md` but not the appendix or a sub-repo's `CLAUDE.md`, and that a pack carries text that lives outside the root file. They no longer say a delegate never loads the root file.
- The `deep-research-tiered` skill description has no em dash.

## 1.20.39 - 2026-12-15

### Changed

**The advisor is told about a stuck subagent, and elapsed time no longer denies a subagent's tool calls.**

- The fleet monitor now prints one line per episode when a running subagent of the session, of any type and depth, is silent (inside one tool call past that call's timeout plus `GOVERN_WORKER_SILENCE_GRACE_S`, or nothing written for `GOVERN_WORKER_SILENCE_S`) or repeats the same failing Bash command `GOVERN_WORKER_REPEAT_N` times. The checks live in `tools/worker-alerts.sh`. The alerts are on by default, work only inside a shiploop workspace, do not depend on `GOVERN_EVENTS`, and `GOVERN_WORKER_ALERTS=0` turns off only them.
- Behavior change: the wall-clock cap is gone. `agent-watchdog-guard.sh` and `agent-resume-credit.sh` are deleted, a scaffold or update run removes their `settings.json` entries (an edited copy included), and `GOVERN_AGENT_WALLCLOCK` and `GOVERN_AGENT_RESUME_CREDIT` no longer do anything. The dispatch packet carries no `Wall-clock cap:` line.
- `lookup` ships `maxTurns: 50`, and `investigator` and `investigator-retry` ship `maxTurns: 150`.
- `worktree/rm.sh --sweep` ages against the new `GOVERN_SWEEP_MIN_AGE` (default 86400).
- Workers wait inside one bounded call, never with separate repeated polls.
- Workers and tests never kill a process by name or pattern (`pkill`, `killall`, `pgrep ... | xargs kill`): every Claude session on a machine runs the same monitor and hook scripts, so they kill only PIDs they started.

## 1.20.38 - 2026-12-15

### Fixed

**A checkout held during a live run catches itself up once the run ends, with no manual sync.**

- New `wsp_pending_sync_drain` in `lib/run-probe.sh`. For each pending-sync marker it fast-forwards the main checkout to the marker's sha with `merge --ff-only`, local git only, once the run probe reports no live run, the checkout is on its default branch and its tree is clean. Otherwise it keeps the marker and moves nothing. A caught-up checkout prints `<repo>: caught up to <sha7> after a held sync`.
- The SessionStart hook drains before it prints, so only markers it could not drain still print. The Stop hook drains at the end of every turn, so a run that ends inside a session catches up without a new session. With no markers it returns before it reads the probe.
- `GOVERN_PENDING_SYNC_DRAIN=0` turns the drain off.

## 1.20.37 - 2026-12-15

### Fixed

**The run-probe docs say a probe reads an open-run marker, not the process table.**

- `GOVERN_RUN_PROBE` in CONFIGURATION.md: live means a run is open, not that a process is running. A run a session drives between driver invocations has no process to find, so a probe that only greps the process table answers not-live mid-run and the post-merge sync moves code under it. Read a durable marker the product writes when a run opens and closes, and treat a marker that names a missing run record as live.
- `GOVERN_POST_MERGE_SYNC` in CONFIGURATION.md and the seed CLAUDE-APPENDIX name both shapes of work a probe must cover: a long-lived process, or a run a session drives.

## 1.20.36 - 2026-12-08

### Fixed

**Under a model profile every subagent runs on its family's models, capped at the session's own model, and the advisor raises one by naming a family model.**

- The model router decides every subagent's model under an active profile and ignores the Agent call's `model` alias. A role type gets its profile model, capped at the session's model. `worker-retry` and the new `investigator-retry` run on their own model whatever the session is. Every other type (`general-purpose`, `Explore`, a custom agent, a spawn with no type) runs on the session's model, and a session switched with `/model` keeps its children on the new model.
- The advisor raises a child's model by naming a family model: `govern:dispatch -- <N> --model <id>` for a worker, a `Model: <id>` first prompt line for any other child. Under a profile `--model` takes a family model and refuses an alias. The dispatch packet records the choice, and the posture guard, the dispatch preparer and report capture all read a prompt that opens with that line.
- New `investigator-retry` agent: the read-only retry for an investigator that came back short, on the family's top model. The progress guard treats it as read-only, like `investigator`.
- The router rewrites `deep-research-tiered` workflow calls so each stage runs on a family model it names or on the session's model. A workflow agent runs on its script's own model, which a spawn hook cannot change.
- `govern::model_rank` ranks by the profile's `PICKER` order, so every family model ranks and a session on a model no role runs is its own ceiling.
- `tools/launcher-setup.sh` pins no `opus` or `sonnet` slot. The family's settings file names its start model, `ANTHROPIC_DEFAULT_MODEL` points the `/model` Default row at it, and only the haiku slot stays, on the family's cheapest model, for Claude Code's own background calls. `sync-port.sh` names a family model under a profile.
- A new SessionStart line names the active family and its models, and tells the operator to switch with `/model` and `s` so the choice stays out of plain `claude` sessions.
- `tools/model-router-probe.sh --all` proves the routing against the real engine, offline.

## 1.20.35 - 2026-12-07

### Fixed

**A wall-clock cap raised at dispatch reaches the worker, a resumed worker gets its paused time back, and a capped worker can still leave its handoff.**

- `GOVERN_AGENT_WALLCLOCK=<seconds> npm run govern:dispatch -- <N>` raises that worker's cap. The guard runs as a hook in the parent session, so it only ever saw the session's startup env and a value set on the dispatch command never reached it. `dispatch-packet.sh` now records the cap in the packet header as `Wall-clock cap: <seconds>`. The guard reads it from the packet named on line 1 of the child's own transcript, from the header only so a quoted ticket line cannot set it, caches it per child, and falls back to the session's `GOVERN_AGENT_WALLCLOCK` for a child with no packet. `dispatch.sh` prints the cap under each batch's packet line, the deny text names where the cap came from, and `worktree:rm --sweep` reads the packet's cap for its age gate.
- A worker that stopped below the cap and is resumed by SendMessage gets the stopped time back instead of being denied at once. The new `agent-resume-credit.sh` PostToolUse(SendMessage) hook, registered by the scaffold, credits the time since the child's last call when the result names `resumedAgentId`; the clock file holds `<first> <last>`. A child already past the cap stays past it, so a capped worker is still re-dispatched, never resumed. `GOVERN_AGENT_RESUME_CREDIT=0` turns the credit off.
- Past the cap, a Write or Edit of `.governor-notes.md` still passes, so a capped worker can leave the handoff the next attempt starts from. worker-prompt.md tells workers to keep that handoff current once real work sits on disk.
- A `**Pre-approvals:**` ticket field carries decisions the advisor already made, written as "if X, do Y". It reaches the worker inside the packet, worker-prompt.md says to act on it without asking, and `dispatch.sh` prints it next to the proposal.
- The seed CLAUDE.md and appendix add the dispatch checks: confirm the proposal's premise against the code, raise the cap for that dispatch or split the ticket when the work plausibly runs past about 50 minutes, and write pre-approvals for decisions the worker would otherwise stop to ask about. `seed-hashes.txt` carries the new seeds, which reach a fleet only where its copy is byte-identical to a shipped version.

Validation: every PR check passed, including all eight govern suite shards and the hook tests. Cap resolution, the header-only read, the line-1-only read, the per-child cache, the sweep age gate and the resume credit are covered by hermetic suite cases; no live capped worker was run.

## 1.20.34 - 2026-12-01

### Fixed

**The suite guard stops blaming bystander tests, the idle guard unblocks stopped teammates, and six more harness fixes land.**

- `tools/run-suite.sh`'s no-orphans guard stops attributing other runs' strays to whichever test finished last: orphans are scoped to the runner's own process group (the pgid survives parent death, while a sibling suite gets its own), a nested run registers in a stamp directory so the outer guard defers to the nested run's own guard, a candidate survives a bounded settle re-check before it is recorded, and every record carries pid, ppid and the full command line instead of a bare pid that is gone by the time anyone reads it. Regression tests cover the detached different-pgid sleeper (never counted) and the transient-reaped fixture (never recorded).
- The teammate idle-guard reads the teammate's own subagent transcript on the TeammateIdle path, so a background task the teammate itself stopped is seen as closed instead of pinning the idle-block forever; a Monitor ledger row with an empty output-file column also closes once the task is no longer in the live registry. The same fix is applied to the workspace root harness copy.
- `post-merge-check.sh` builds its env-strip once and runs BOTH lab-selector branches under it, so ambient `GOVERN_*`/`WSP_*` variables (including a `GOVERN_GATE_ENV_STRIP`-prefixed one) can no longer change which labs a merged ref is validated against.
- `dispatch.sh`'s worker-spawn summary reads the proposal with the pre-dispatch gate's own extractor, so a labelled proposal next to the placeholder no longer prints as empty; `file-ticket.sh` stops appending the placeholder when the body already carries its own proposal.
- The wall-clock deny names the real remedy: a capped agent cannot be resumed (its clock is keyed on its agent id and never resets), so the advisor re-dispatches the ticket, which adopts the preserved worktree, raising `GOVERN_AGENT_WALLCLOCK` for that dispatch if the task needs longer; the governor README and worker-prompt.md say the same.
- `worktree:new --adopt`'s refusal lists each holder as pid, ppid, elapsed time and full command line, with a line telling the operator to stop leftovers and re-run; nothing is killed automatically and the holder rule is unchanged.
- `make-release.sh --dry-run` copies the working-tree CHANGELOG into the clone, so the documented flow (new section staged uncommitted) can actually pass a dry run and a stale section still fails it.
- Four govern tests stop mis-reading host contention as failure: `test-bg-wait-guard`'s wall-clock bounds carry generous-but-bounded slack, and `test-lock-holder-pid`'s await polls until the holder file is non-empty (the claim writes the pid after creating the file) with a 15s ceiling.
- `templates/gitignore` ignores `governor/dispatch-worktrees/` (per-ticket worktree stamps the dispatch writes and resolve reads: runtime state).

Validation: the guard fix was driven by a 10-pair load reproduction (concurrent `--jobs 8` full suites, canonical plus reversed, each suite in its own process group): zero cross-suite events across 20 runs against 21 mis-attributions before the fix, every residual record one characterized transient shape, disclosed with counts in the PR. The idle-guard and selector fixes carry their own regression tests; the four-test de-timing was verified by three consecutive loaded full-suite runs with a parallel busy suite, zero failures across the scoped tests in both passes.

## 1.20.33 - 2026-11-30

### Fixed

**Docs catch up with the 1.20.2x releases: retired mechanisms leave the docs, live knobs are documented, and two dead knobs leave the seed.**

- README, SKILL.md, the setup command, the governor README and the seed appendix stop describing retired mechanisms as live: the manual audit (also removed from both how-it-works diagrams), a `supervise` script, the autonomous ticket loop and a forked `claude -p` driver. The appendix names the parse probe (`claude -p <flag> <value> </dev/null`, `govern::claude_flag_parses`) instead of a `--help` probe; `seed-hashes.txt` carries the new appendix, which reaches a fleet only where its appendix is byte-identical to a shipped version.
- The worker's wall-clock cap is documented as `GOVERN_AGENT_WALLCLOCK` (default 3600s: `agent-watchdog-guard.sh` denies further tool calls past it, while landing via `govern:ship` and the report write still pass) in SKILL.md, SECURITY.md, CONTRIBUTING.md, the governor README and worker-prompt.md. `GOVERN_WORKER_TIMEOUT` is documented as what it is: the budget `flows-file.sh` flags slow-provision flows against, not enforced and not exported to workers.
- The governor README's telemetry paragraph describes `govern:health` output (stdout, plus `--json`, `--run <id>` and `--last <N>`) and per-ticket `tokens` / `usageByModel` read from the worker's subagent transcript, with `model` on the ticket-history row; `worktree:new --adopt` is documented as handing back an existing worktree.
- `GOVERN_EARLY_ABORT` and `GOVERN_RUN_MAX_TOKENS` had no readers and leave the workspace.sh seed, config-check.sh's knob list and the docs; an existing fleet's export lines stay and are inert. `GOVERN_EARLY_ABORT_TURNS` / `_REPEATS` are documented under `GOVERN_AGENT_SUPERVISION`.
- CONFIGURATION.md gains rows for `GOVERN_POST_MERGE_LABS_SELECT`, `GOVERN_RM_CLEANUP_GATE`, `GOVERN_UPSTREAM_HARNESS_DIR` and `GOVERN_EXTERNALIZE_SUBREPO`, and the session opt-out rows (plus both reader hooks' comments) warn that settings `env` is inherited by every subprocess a session starts, so use a per-user absolute path rather than a shared `/tmp` one.
- SKILL.md's baseline-versus-reference table is replaced by what the templates install: monotonic ticket numbering, tolerant PR-head matching, tolerant report extraction and the `preflight-main.sh` reconcile.
- `common.sh` drops two helpers with no callers left: the `--tools` flag probe and the real-log-write guard.
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: both PRs landed green on CI. The resolve-time post-merge gate passed all 213 tests on the docs PR's merged ref, then its no-orphans guard killed a leaked fixture process from test-agent-progress-finished under parallel load; a full rerun of the gate (forward and reversed order) on the same ref was clean.

## 1.20.32 - 2026-11-30

### Fixed

**Review fixes for the model-profile releases: worker-retry bookkeeping, a post-merge cache keyed on what actually runs, launcher refusals, and validation evidence that outlives its worktree.**

- `governor/agents/` is gitignored by the template, so per-worker usage records stop showing up as untracked files after every worker stop (`t2026-11-30-a`).
- The dispatch packet records the model a bare `worker-retry` spawn actually runs (its definition's `model:` line) instead of sonnet, and `worker-retry` carries its own retry-only description so a first attempt is never routed to it by description (`t2026-11-30-a`).
- The post-merge PASS cache decides reuse after lab selection and keys on the selected lab set (or `full`), so a forced-full gate never reuses a subset PASS; the suite pins `GOVERN_POST_MERGE_CACHE=0`. `GOVERN_GATE_ENV_STRIP` drops empty entries and refuses a malformed one (exit 8) instead of silently stripping nothing (`t2026-11-30-a`).
- `tools/launcher-setup.sh` refuses the `claude` family (a plain claude launch needs no launcher) and refuses, before writing anything, when the rc already defines `<family>()` outside its markers (`t2026-11-30-a`).
- `scaffold.sh --worker-max-turns 150` passed explicitly restores 150 on both worker definitions after an earlier custom value; with no flag the installed value is kept (`t2026-11-30-a`).
- `govern:ship` stages a named new file inside a brand-new directory (the untracked scan runs with `--untracked-files=all`), and an unnamed sibling is refused by its own path (`t2026-11-30-a`).
- Validation records keep their evidence: `validation-record.sh` copies the untracked files its evidence cites into `.claude/shiploop/validation/ticket-<N>-<slug>/` and lists them under Attachments; resolve passes the ticket's worktree as `--evidence-root` before teardown and force-stages the copies. Only paths physically inside the evidence root are copied, secret-shaped names and symlinks never are, and a missing `logs/investigations/` citation or a copy over `GOVERN_VALIDATION_ATTACH_MAX_MB` (default 20) is marked NOT PRESERVED (`t2026-11-30-a`).
- Hub docs and comments drop fleet-specific vocabulary, and the 1.20.29 entry's investigator note no longer quotes vendor pricing.
- `lint-tickets.sh` flags a live `## #N` numbered above `governor/.ticket-seq` as a hand-minted filing (`SEQ #N`), the ticket sweep routes it to the allocator, and the numbering rule says to file through `file-ticket.sh`.
- `post-merge-check.sh` gains an optional per-repo `wsp_post_merge_cmd()`, strips `GOVERN_*`, `WSP_*` and `GOVERN_GATE_ENV_STRIP` prefixes from the check's child environment, and reuses a recorded PASS for the same repo, merged sha and check key younger than `GOVERN_POST_MERGE_CACHE_TTL` (`GOVERN_POST_MERGE_CACHE`, on by default). `governor/.post-merge-cache/` is gitignored and the workspace.sh seed carries `GOVERN_GATE_ENV_STRIP`.
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: every train PR landed green on CI. The resolve-time post-merge gate (213 tests, forward and reversed order) passed on the merged ref of three of the four train PRs; the fourth's run tripped on a leaked fixture process in test-resolve-ticket-ci-log under parallel load, which is clean when run alone, and every later gate on a main containing it passed.

## 1.20.31 - 2026-11-27

### Fixed

**`govern::subagent_usage` names the model of the chronologically last request, not the one whose message id sorts last.**

- The function groups a worker transcript's assistant lines by `message.id` (one API response is several lines) and read `model` from the last group `group_by` yielded. `group_by` orders its groups by the key, so on a transcript whose ids did not sort in the order they were written, `model` was the response whose id sorted last, not the last request the function's own contract names. Two-line repro: `msg_z_early` on model-EARLY written first, `msg_a_late` on model-LATE written second, and the function returned model-EARLY.
- `model` is now read from the response placed last by its `timestamp` when the transcript carries one (the ISO-8601 parse `status.sh` already applies, fractional seconds accepted), else by its place in the file. A stamped response always beats an unstamped one, so a partly stamped transcript is still decided by the stamps it has, and a timestamp that does not parse is no timestamp: the line keeps its place and its tokens (`try/catch`, where jq's `?` would have dropped the whole object and undercounted). A response's model is taken from its last line, the one that carries the usage.
- Token totals, `usageByModel` and the `none` shape are unchanged: on three fixture transcripts shaped like real ones (26 responses, chronologically sorted ids, multi-line responses with the usage on the last line, two sessions switching models mid-run) the output is byte-identical before and after.
- `templates/govern/test/test-subagent-usage.sh` gains section 10: the repro above (which fails on the previous function with exactly `model-EARLY`), a stamp-decided case that contradicts both file order and id order, a stamped-over-unstamped case, and the unparseable-timestamp fallback.
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated (the regeneration also records three blobs the 1.20.30 run could not see in history yet: its own `common.sh`, and `test-model-router.sh` and `test-launcher-setup.sh` under the retired `scripts/govern/test/` path).

Validation: `tools/run-suite.sh --suite-dir templates/govern/test --hub-context tools/hub-context-tests.txt` from the hub checkout: 213 passed, 0 failed, 0 skipped, order check clean (the same selection reversed gives every verdict identical). `test-subagent-usage.sh` run against the previous `common.sh` fails section 10 with exactly `expected model-LATE, actual model-EARLY`, and passes against this one. The three-fixture before/after comparison ran through `govern::subagent_usage` sourced the way the test sources it. No model endpoint was called.

## 1.20.30 - 2026-11-27

### Added

**A launcher installer wires a model family into Claude Code on any machine, from its profile.**

- `tools/launcher-setup.sh <family>`, run from a hub checkout, writes what had to be written by hand on each machine: `~/.claude/settings-<family>.json` (a `modelPicker` row per `PICKER` id with a label derived from the id and `replaceBuiltInOptions: true`, plus an `autoCompactWindow` per bare id when the profile has `WINDOW`), `~/.shiploop/launchers/<family>.conf` (created only when absent, mode 600, `BASE_URL` and `AUTH_TOKEN` as placeholders; never read, printed or overwritten) and one marked block in `$SHELL_RC` (default `~/.zshrc`) defining `<family>()`. Re-running regenerates the settings file and replaces only the block, in place, keeping the rc's inode and mode, so a symlinked rc stays a symlink. The row's description names the highest `TIER_ORDER` role that runs the id, or says that no shiploop role does.
- `<family>()` runs in a subshell, refuses to launch while either conf value is still a placeholder (naming the file, never its contents), and otherwise exports the endpoint, the token, `API_TIMEOUT_MS`, the three slot aliases from `ROLE_advisor`, `ROLE_investigator` and `ROLE_worker`, `SHIPLOOP_MODEL_PROFILE`, the two context window exports when `WINDOW` is set, then runs `claude --settings <file> --plugin-dir <hub checkout> "$@"`. A `claude()` wrapper already in the rc still runs; the `claude` family goes through `command claude` so its function does not call itself.
- `glm.conf` gains `WINDOW="1000000"`. `claude.conf` carries no `WINDOW`: Claude Code meters its own model names, so that launcher sets no window and its settings file has no `modelSettings` block.
- A run is validated before anything is written: an unknown family, a profile without the three slot roles, a `WINDOW` that is not a whole number, an id that is not a plain model name, or rc markers that are missing on one side, duplicated or out of order leaves every file untouched. One finding does not block: a `<family>()` defined outside the block draws a single warning.
- `GOVERN_MODEL_PROFILE_DIR` redirects the installer's profile lookup as well.
- `CONFIGURATION.md` documents `WINDOW` and the installer.

Validation: `templates/govern/test/test-launcher-setup.sh`, listed in `tools/hub-context-tests.txt`, covers a fresh install, the byte-exact settings file, byte-identical re-runs, the rc outside the block, in-place replacement beside a sibling family's block, a missing final newline and a symlinked rc's inode, a pre-populated conf kept byte for byte and never printed, the WINDOW-less branch on the shipped `claude.conf` and on a fixture profile, every refusal, and the launcher's refuse and launch paths under bash and zsh against a stub `claude`, all in a fixture HOME. `tools/run-suite.sh` from the hub checkout: 213 passed, 0 failed, 0 skipped, order check clean. Against a freshly scaffolded workspace: 189 passed, 0 failed, 24 skipped (the hub-context list), order check clean; the 24 hub-context tests ok run one by one as CI runs them. The installer and its test also pass under macOS's stock bash 3.2. `tools/check-version-consistency.sh`, `tools/check-manifests.sh` and `tools/check-release-parity.sh --pre`: ok. `claude plugin validate .` and `claude plugin test` on Claude Code 2.1.296. No model endpoint was called, and the installer was never run against a real HOME.

## 1.20.29 - 2026-11-26

### Fixed

**The GLM profile carries the 1M context suffix on every id, and the investigator leaves glm-5.3.**

- `glm.conf`: `PICKER` listed a bare `glm-5.3` between two suffixed entries and `ROLE_investigator` was the same bare id. The CLI meters a bare id against a 200k window and auto-compacts there, so an investigator spawned on it compacted early on a model that serves 1M. The `PICKER` entry is now `glm-5.3[1m]`, and every id in the file carries `[1m]`.
- `ROLE_investigator` is `glm-5.4[1m]`. No role names glm-5.3. The investigator now shares the top model with `advisor` and `worker-retry` and ranks on the ladder's top tier, as `worker-retry` already did.
- `claude.conf` is unchanged: Opus 5.5, Sonnet 5.5 and Haiku 5.5 each serve a 1M window on their bare id.
- `test-model-router.sh` and `hooks/model-router.test.ts` pin the investigator's new model.
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated. The regeneration also records the 1.20.28 blobs of six files under the retired `scripts/govern/test/` path: that section of the manifest is read from committed history, so the run made before the 1.20.28 commit could not see them.

Validation: the full govern suite against a freshly scaffolded workspace (189 passed, 0 failed, 23 skipped, order check clean), and the 23 hub-context tests run from the checkout, all ok; `claude plugin validate .` and `claude plugin test` on Claude Code 2.1.296; `tools/model-router-probe.sh` PASS for `investigator`, `worker`, `worker-retry` and `lookup` on the `glm` profile, with the spawned investigator's transcript recording `requestedModel=glm-5.4[1m]`.

## 1.20.28 - 2026-11-26

### Added

**Model profiles and roles: shiploop's own spawns run on the launched family's models, by name, and a ticket records what it spent.**

- One profile per model family, `scripts/lib/model-profiles/<family>.conf` (`glm.conf` and `claude.conf` ship; adding a family is adding one file): the session model, one model per shiploop role and the role ladder `TIER_ORDER`. `SHIPLOOP_MODEL_PROFILE=<family>` selects one. Unset, no profile is read and every path below behaves exactly as before.
- The shiploop plugin carries a mod, `hooks/model-router.js`. Its `agent.spawn` hook hands each spawn the profile's model for its role, so an advisor running on another model family reaches that family's models by name instead of through Claude's slot aliases. The advisor never passes `model`: it picks a type, and the type is the role. An agent type the profile holds no role for, a resumed run and a fork are left alone and inherit the session's model. The mod needs Claude Code 2.1.287 or later and a session that has the plugin loaded (`/plugin install shiploop@shiploop`, or `claude --plugin-dir <a hub checkout>`); a session without it resolves models as it always did.
- `worker-retry`: the worker on its one retry, the worker definition under another name, on the family's top model. With no profile it pins `opus`, the model a retry was dispatched with before.
- Under a profile `npm run govern:dispatch` takes `--role <worker|worker-retry>` and refuses `--model` (an alias would name another family's model); the dispatch packet records `Role:`; `router-posture-guard.sh` writes the call's agent type into that line. `GOVERN_WORKER_ROLE` sets the default role.
- `govern::model_rank` places a model by its first position on the profile's `TIER_ORDER`, and the session ceiling reads the same ladder, so "never spawn above your own tier" holds for the family without a Claude name anywhere.
- A worker dispatched in-session now records its token usage per ticket. Its transcript is summed into the ticket-history row as `tokens`, `model` (what answered the last request), `usageByModel` (the same figures per model) and `agentIds`; a first attempt and a retry both count. `costUsd` stays null for such a row: a transcript carries no price.
- `tools/model-router-probe.sh` runs a real `claude -p` session against a loopback stand-in endpoint and prints the model each request carried on the wire. No model is called. It is the one check that sees the engine's real event shape; run it after touching the mod, the profiles or the agent definitions, and after a Claude Code update.
- `CONFIGURATION.md` documents `SHIPLOOP_MODEL_PROFILE`, `GOVERN_MODEL_PROFILE_DIR` and `GOVERN_WORKER_ROLE`, and the profile format.

Validation: the full govern suite against a freshly scaffolded workspace; `claude plugin validate` and `claude plugin test` on Claude Code 2.1.296; `tools/model-router-probe.sh` PASS for `worker`, `worker-retry`, `investigator` and `lookup` on the `glm` profile and `lookup` on the `claude` profile, with the no-profile control running each spawn on its definition's model.

## 1.20.27 - 2026-11-25

### Fixed

**The bullet-prefixed field check stops flagging prose.**

- `GOVERN_FIELD_MARKER_BULLET_RE` matches only labels a strict line-anchored reader consumes (`GOVERN_STRICT_FIELD_LABELS`, plus `GOVERN_STRICT_FIELD_LABELS_SUFFIXED` for readers that accept a qualifier). Before, it matched any bold label on a list item, so `lint-tickets.sh` and the Stop hook flagged evidence lists in a live queue (`- **Live sitemap:** ...`), and `file-ticket.sh` de-bulleted them at file time, which truncates a proposal because `govern::ticket_proposal` ends its capture at the next line-anchored bold label (`t2026-11-25-e`).
- New `test-bullet-field-labels.sh` sizes the label list by the readers: every `^\*\*<Label>` reader in the governor scripts must have its bullet form caught, so a new strict reader cannot ship unregistered (`t2026-11-25-e`).
- `test-file-ticket-guards.sh` counts its last two cases: `assert_done` sat before cases 10 and 11, so a failure there was never counted (`t2026-11-25-e`).
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: the train PR (#296) landed with a full local suite run and green CI on its head; parity runs at full strength on this commit.

## 1.20.26 - 2026-11-25

### Fixed

**Ticket numbering stops over-scanning, the worktree lifecycle gains a cleanup contract, and the parallel-load test family gets its first fix.**

- `ticket_logmax`'s verb match anchors to the START of the commit subject (conventional-commit prefixes accepted), so mid-subject ticket references ("as #N", "renumber #N to #M") stop retroactively burning ticket numbers while genuine `file/resolve/delete #N` subjects still count (`t2026-11-25-d`).
- `land-resolution` includes the ticket being resolved in the next-number floor, so auto-filing during a resolve can never re-mint the number it just resolved (`t2026-11-26-a`).
- The sync-auto port flow regenerates `mechanism-hashes.txt` when a port touches a mechanism file — auto-port PRs stop being born red on Manifest guards (`t2026-11-26-a`).
- The suite sweeps an inherited `META_ROOT` out of the test environment, fixing the parallel-jobs failures in test-sync-run-probe, test-update-run-probe, test-validation-resolve-gate and test-post-merge-sync-probe (`t2026-11-26-a`).
- `govern::lesson_placement` honors the report's `rung` field (appendix-routed lessons land in CLAUDE-APPENDIX.md, not always-on root), and an over-budget destination without `evicts` refuses with the budget numbers (`t2026-11-26-a`).
- The resolved-skip mirror probe's PR discovery is guarded by a queue-generation check: an ancient merged PR on a reused branch can no longer burn a live ticket out of a dispatch wave; an explicit PR reference in the block overrides (`t2026-11-26-a`).
- `worktree:rm` gains a documented cleanup-hook seam: a workspace `session-cleanup.sh` runs before teardown; a failed cleanup refuses teardown (overridable), "nothing to clean" is silent, and no-hook fleets are unchanged — the default is best-effort quiet, with strictness as the fleet opt-in (`t2026-11-26-a`).
- The capability parse probes land: `claude -p <flag> <value> </dev/null` replaces the `--help` grep, so hidden-but-supported flags report correctly (`t2026-11-25-c`).
- CONFIGURATION.md documents the worktree knobs (WORKTREE_DRIFT_GUARD, STACK_KILL_NAMES, WT_MAX_SLOT) with commented seed examples (`t2026-11-26-a`).
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: every train PR landed with its own full-suite validation and green CI on its head; parity runs at full strength on this commit.

## 1.20.25 - 2026-11-25

### Fixed

- The merge vocabulary de-leaks: "frontend"/"backend" becomes human-merge/allowlisted across comments, log lines, the disposition string, and docs, with a grep guard blocking the old aquanode-shaped terms from returning; repos outside the merge allowlist are human-merge repos, not frontends.
- `test-config-check.sh` copies the workspace root `.gitignore` instead of a `scripts/gitignore` path fresh scaffolds never have, fixing the CI-only red that shipped with v1.20.24 (`t2026-11-25-c`).

Validation: both PRs landed green on their heads; parity runs at full strength on this commit.

## 1.20.24 - 2026-11-25

### Fixed

**Six fixes from one train: filing, doctrine, guards, and the gitignore merge.**

- `file-ticket.sh` rejects any unrecognized leading `--flag` with a non-zero exit and nothing filed, naming the positional usage and the `--title`/`--body-file` near-misses; `--model`/`--effort` still degrade with a log (`t2026-11-25-b`).
- `pre-dispatch`'s resolved-skip keys on the ticket block's presence on origin/main by exact heading anchor, refuses a gone block as "resolved-unverified" when no trunk fingerprint confirms the fix, and flags open blocks whose PR already merged on origin (`t2026-11-25-b`).
- `merge-pr.sh` books an already-MERGED PR as success (exit 0, logged), so a plain resolve re-run books it (`t2026-11-25-b`).
- `resolve-ticket.sh` validates the report's `tickets[]` shape at pre-flight, refusing before any merge when an entry is not an object carrying a numeric `.ticket` and a string `.status` (`t2026-11-25-b`).
- `worker-prompt.md` doctrine instructs `command grep -r` for searches crossing into sub-repos (the injected grep shim honors the root gitignore and silently skips them), with a new hub-context test asserting the guidance (`t2026-11-25-b`).
- `router-posture-guard.sh` retries a failed emit once and emits a fail-closed compact deny on a second failure; fact-gate resolution retries once before the documented degrade-to-advisory (`t2026-11-25-b`).
- The gitignore merge distinguishes removed from never-received via the workspace's recorded stamp, and the governor runtime caches (`.repo-visibility`, capability probes) are gitignored in the hub templates (`t2026-11-25-b`).
- The wrap.sh SIGINT rollback completes once entered (INT/TERM ignored during restore), fixing the residue-under-parallel-loads signature (`t2026-11-25-b`).
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: every train PR landed with its own full-suite validation and green CI on its head; parity runs at full strength on this commit.

## 1.20.23 - 2026-11-25

### Fixed

**The resolve-time gate arms with selected validation, the release ceremony becomes one command, and the govern suite turns hermetic.**

- `post-merge-check.sh` gains a fleet-selectable validation subset: a selector (the conventional `eval/labs/select.js`, or `GOVERN_POST_MERGE_LABS_SELECT`) maps the merged first-parent changed files to a lab/test list handed to the post-merge command via `GOVERN_LABS_FILE`; a missing or failing selector falls back to the full suite (`t2026-11-25-a`).
- `tools/resolve-labs-select.sh` is the hub's own selector, mapping changed paths to the govern-suite tests that cover them and over-selecting on anything unrecognized (`t2026-11-25-a`).
- `tools/run-suite.sh` consumes `GOVERN_LABS_FILE` as a test subset with a `FULL` escape line, keeping the no-orphans guard (`t2026-11-25-a`).
- `pre-dispatch`'s resolved-skip keys on the ticket block's presence on origin/main by exact heading anchor, refuses a gone block as "resolved-unverified" when no trunk fingerprint confirms the fix, and flags open blocks whose PR already merged on origin (`t2026-11-25-a`).
- `tools/make-release.sh` performs the whole release ceremony as one verified step: fetch-first version/manifest/hash mutations, pre-commit consistency and parity checks, tag and push, and a GitHub release body generated from the exact CHANGELOG section with a parity self-heal (`t2026-11-25-a`).
- The govern suite turns hermetic: the harness sandboxes each test's HOME, TMPDIR and git config behind an escape canary, `run-suite` gains an order-check pass that fails on verdict flips, seventeen fixture leaks were fixed, and the fixture git-identity gap the sandbox surfaced is fixed at the harness layer (`t2026-11-25-a`).
- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: every train PR landed with its own full-suite validation and 14/14 green CI on its head; parity runs at full strength on this commit.

## 1.20.22 - 2026-11-24

### Fixed

**Resolve, dispatch and the suite: six release trains close in one release.**

- `resolve-ticket.sh` tries the dispatch-recorded worktree name first, then rootScope.worktree, ticket-N, t-N, and the PR head branch, so a packet-dispatched ticket's worktree tears down instead of orphaning with its registry slot held (`t2026-11-24-f`).
- `resolve-ticket.sh` classifies the report's group shape before landing: bare numbers equal to the invoked ticket take the single-ticket path, a non-empty unparseable array refuses without bookkeeping, and the "landed" line plus the resolved history row fire only after a landing actually succeeded (`t2026-11-24-f`).
- `ticket_proposal` and `ticket_precision` return a distinct stale signal when a worker worktree's queue file predates main's proposal-appending commit, instead of the same empty return a genuinely missing proposal gives (`t2026-11-24-g`).
- `file-ticket.sh` strips a `- ` bullet prefix from field markers at file time, and lint-tickets refuses stored bullet-prefixed markers the line-anchored extractors cannot read (`t2026-11-24-g`).
- `ticket_deps`'s Blocks branch anchors the marker to the start of the line and ignores backticked examples, so a prose mention can no longer park a ticket with phantom dependencies (`t2026-11-24-g`).
- The govern suite reaps its fixture processes: a shared trap-based reap helper in assert.sh kills every spawned background PID on test exit, the events-monitor test execs the real monitor so its kills land on it, fleet-monitor traps TERM and takes its tail child down, and run-suite fails a run that leaves orphans behind (`t2026-11-24-h`).
- The three hub-context lock tests run against a stub workspace.sh so they pass from the hub checkout, and the two load-flaky tests pin their state paths per run and drain their producer pipelines pipefail-safe (`t2026-11-24-i`).
- `govern::date_to_epoch`'s BSD branch parses midnight explicitly, so a clock tick between the now-capture and the parse can no longer floor a staleness age one day short (`t2026-11-24-i`).
- The pre-push hook runs the hub-context test list when a push targets shiploop main with template, test or doc changes, refusing a push that would land a red main; kill switch GOVERN_PRE_PUSH_HUB_TESTS=0 (`t2026-11-24-j`).
- `ship.sh` skips a sub-repo whose branch has no content diff against the default branch or whose PR already merged, sharing reap.sh's landed-branch check, so re-shipping a multi-repo ticket no longer re-opens merged PRs; the worktree:rm half of the squash-ancestry report was verified already fixed and left alone (`t2026-11-24-j`).
- `wrap.sh`'s single-filesystem preflight probes st_dev GNU-first, so preflight stops refusing every clean Linux repo, and test-wrap-in-place is un-quarantined (`t2026-11-24-k`).

- VERSION, both manifests and CHANGELOG bumped; `mechanism-hashes.txt` regenerated.

Validation: every train PR landed with its own full scaffolded-suite validation and green CI (14 checks per PR head), and release parity runs at full strength on this commit.

## 1.20.21 - 2026-11-24

### Fixed

**`file-ticket.sh` commits a filing whose seq file sits outside the tickets repo.**
The filing commit names the tickets file and the seq file as pathspecs, and a pathspec git cannot
match fails the whole commit, with the error swallowed. With `GOVERN_TICKET_SEQ_FILE` outside the
tickets repo, or on a file that repo ignores, a filing was appended and staged but never committed,
so the next filing's foreign-changes guard refused it with exit 12. The commit now names the seq
file only when git tracks it there; a tracked seq file is committed with the ticket as before. New
test: `test-file-ticket-seq-outside-repo.sh`.

**No producer-into-`head` pipeline is left on the shape-guard allowlist.**
`sync-port.sh`'s two escalation samples read `head` from a here-string, and `codebase-index.sh`
takes its ten most-depended-on modules with an `awk` that drains all of `sort`'s output, so none of
them can SIGPIPE its producer under `pipefail` as the output grows. Their allowlist rows are gone,
so the shape guard now enforces those lines, and every remaining row is a test fixture. The affected
messages read `strand: porter incomplete`, `GATE FAIL: ported template ADDED lines ...` and
`` `<module>`: N dependent(s) ``.

**The staleness gate's STALE verdict says `(deleted, not renamed)`**, so a deletion verdict reads
apart from the rename verdict on its own.

## 1.20.20 - 2026-11-24

### Fixed

**`npm run sync` pushes a dirty workspace root's committed work (release train t2026-11-24-d).**
`sync_root` skipped a root with any uncommitted change before reaching its push, so commits already
on the root's `main` stayed local whenever coordination files were left modified. A dirty root on
`main` with an `origin` now fetches and, when ahead and not behind, pushes `main` without touching
the working tree; behind or diverged prints both counts and moves nothing. A clean root is
unchanged, and no origin, a root off `main`, or `GOVERN_NO_PUSH=1` stay silent skips.

### Changed

**Ported from the fleet: keep a pr-only ticket until its PR merges, and two queue diagnostics (release train t2026-11-24-d).**
`GOVERN_KEEP_BLOCK_UNTIL_MERGE=1` (off by default, so behavior is unchanged) makes resolve report a
PR that `pr-only` or `observe` autonomy left open as still unmerged and land nothing, so the ticket
block stays until a resolve after the merge. The duplicate-heading check ignores `## #N` headings
inside fenced code blocks, so a ticket that quotes another ticket is not reported as a number
collision, and resolve warns on stderr when a PR row names a repo that is neither a configured
sub-repo nor a known harness slug, instead of leaving it out of the merge set silently.

## 1.20.19 - 2026-11-24

### Fixed

**The drift check no longer counts old update commits as unported local work (release train t2026-11-24-c).**
`sync-templates --check` compared each mirrored file against today's template, so a commit that
had written an older shipped version during an update read as a local edit as soon as the hub
changed that file again, and the count only ever grew. A file now counts as drift only when its
content is no version the hub ever shipped: its hash in `templates/lib/mechanism-hashes.txt` or
`templates/lib/seed-hashes.txt`, or, for a mirrored file neither covers, a match against the
template's history on the hub's main and release tags.

### Changed

**Ported from the fleet: clearer dispatch refusals, a review follow-up rule, a local pre-commit seam (release train t2026-11-24-c).**
`pre-dispatch-check.sh` now says when a ticket is folded into parts (or carries several proposals)
and names `GOVERN_TICKET_PART=<letter>`, instead of reporting "no proposed solution". The worker
doctrine adds that a review follow-up commits and re-runs `govern:ship`, never a bare `git push`.
`.githooks/pre-commit` runs every executable file in `.githooks/pre-commit.d/` after its own checks,
so a workspace keeps its own commit checks without editing the hub-owned hook. The auto-merge guard
gains an opt-in branch-pattern check (`GOVERN_MERGE_BRANCH_GUARD=1`; off by default, so the author
and fork checks stay the default guard): when on, a PR head must be a governor-named branch
(`ticket-<N>`, `sync-auto-*`, or `sl-<12hex>` on a public repo). `sync-templates` says the marker
lives only in the main checkout when none is found, and the seed appendix notes that advisor commits
made inside a worker's worktree get shipped with it.

## 1.20.18 - 2026-11-24

### Fixed

**A train-close release no longer fails parity when a squash commit repeats the train trailer.**
A squash merge copies every branch commit message into the squash body, so one train commit can
carry the same `Release-Train:` trailer several times. The coverage check counted each trailer line
as a train commit and demanded that many CHANGELOG.md lines naming the id. It now counts each id once
per commit, matching one entry per train PR.

## 1.20.17 - 2026-11-24

### Changed

**A worker that waits on its own background task is no longer stranded (release train t2026-11-24-b).**
A worker that ended its turn while its own background Bash or Monitor ran was never woken when the
task finished. The scaffold now writes `BASH_DEFAULT_TIMEOUT_MS=1800000`,
`BASH_MAX_TIMEOUT_MS=3600000` and `GOVERN_BG_WAIT_GUARD=1` into `.claude/settings.json` `env`
(existing keys are kept), so a long command stays in the worker's turn instead of moving to the
background at two minutes. A new PostToolUse hook, `bg-task-ledger.sh`, records each background
launch as it happens. The agent-progress guard, now on by default, holds a stopping worker until each
pending task's output file ends in Claude Code's `[exited with code N]` or `[killed]` line, for up to
`GOVERN_BG_WAIT_MAX_S` (default 1740), then blocks with the task's status and last lines so the worker
continues with the result; a task still running past the budget, or `GOVERN_BG_WAIT_HOLD=0`,
re-blocks with the foreground re-run instead. The STALL signal no longer fires on a worker that ended
on a valid report, a worker past its wall-clock cap can still run `govern:ship` and write its report,
and an agent whose type starts with `ro-` is exempt from the stall signal. Two workspace switches,
both off by default: `GOVERN_SESSION_OPTOUT_DIR` silences the posture and ticket-sweep reminders for
a marked session, and `GOVERN_SYNC_PUSH_AHEAD=1` lets `sync.sh` push a local main that is ahead of
origin and not behind.

**Worker spawns are prepared, not gated; reports and live state move through files (release train t2026-11-24-b).**
New `govern:dispatch -- <N>[,<N>...] [--model <alias>]` runs the pre-dispatch gates, cuts the
packet, prints the ticket's Proposed solution and Done when, and prints the ready `Agent` call. A
worker spawn with no fresh packet gets one cut by the router-posture guard, which returns the ticket's
Proposed solution and Done when to the advisor as context; a gate verdict is the only refusal, and the
model the advisor passes (sonnet by default) is recorded in the packet, never refused
(`GOVERN_DISPATCH_GATE`, `GOVERN_DISPATCH_FRESH_HOURS`). A SubagentStop hook,
`worker-report-capture.sh`, saves the worker's final report to `governor/reports/<N>.json`, and
`govern:resolve -- <N>` reads it when nothing is piped in. New `govern:status` lists each live worker
with its dispatch time, last tool call, idle time, pending background tasks and PR state.

**The prose matches the scripts, and a stale copy of the queue file cannot land (release train t2026-11-24-b).**
The worker runs sonnet by default and the advisor raises it for one dispatch with
`govern:dispatch --model`; no doc claims automatic escalation. Queue-deletion wording, model and
scout claims, and the seed's procedure text now agree with what the scripts do. The seed appendix
gains three lessons: `cmd &` inside a background call detaches with no completion notification, the
sync-templates marker lives only in the main checkout, and an operator-only step gets a numbered
how-to. A new stale-copy guard (`GOVERN_QUEUE_STALE_GUARD`, default on) makes every govern writer of
`queue/tickets.md` refuse a working-tree copy that deletes a live ticket or brings back a resolved
one, and SessionStart warns about it.

## 1.20.16 - 2026-11-24

### Changed

**Ticket tooling: filing is verified, duplicates are caught, severity is a value ranking.**
`file-ticket.sh` verifies its append landed by read-back, strips a body `Severity:` line that would
fight the ticket's own header, and runs a duplicate scan over the parked file and the git ledger
before writing; `select-ticket` ranks by severity value (Critical > High > Medium > Low), not
alphabetically; multi-part tickets parse, with `ticket_proposal` gating each part on its
`**Proposed solution:**` + `**Precision:**` pair (rc 2 when missing); the staleness gate treats a
git-renamed path as inconclusive (exit 0) instead of missing; the ticket-sweep hook routes on lint
tags (HEADING, SEVERITY) instead of prose matching.

**resolve/merge hardening.** `resolve-ticket.sh` refuses a report naming a PR that merged nothing
(exit 13, before any bookkeeping, `queue/tickets.md` byte-identical); `merge-pr.sh --subject` takes
the squash subject explicitly, so a single-commit squash can no longer inherit the branch commit's
subject; `land-resolution.sh` commits only the paths it staged, so unrelated already-staged files
cannot ride a `resolve` commit; `dev.sh` exports each repo's `<REPO>_PORT` before running its dev
command and refuses a non-numeric port; new `govern::pending_bg_tasks` and
`govern::canonical_repo_name` helpers, with `.pr`/`.prs[]` canonicalization in
`govern::normalize_pr_field`; the agent-progress guard can fail a worker that goes quiet holding an
open background wait (`GOVERN_BG_WAIT_GUARD`, ships OFF: a behavior change, not a defect fix).

**pipefail sweep: `producer | grep -q` and `producer | head -1` cannot come back.** 28 template
scripts rewrote the early-exit-consumer shapes as here-strings or full-drain `sed` slices: under
`set -o pipefail`, those shapes SIGPIPE the producer once its output exceeds the pipe buffer,
turning a match into a false failure. A repo-wide guard test plus an allowlist (every remaining
occurrence justified in place) keep the shape from returning.

## 1.20.15 - 2026-11-24

### Added

**Release trains: several bare PRs can share one version bump.** A PR that joins a train with a
`Release-Train: <train-id>` line in its commit message skips release parity (`--pre` on the PR
run, `--post` on the push-to-main run) and merges with no release files touched, so independent
small changes stop conflicting on VERSION, manifests and CHANGELOG. The train closes with one
ordinary release commit that bumps VERSION and the manifests, adds one CHANGELOG entry per train
PR (each naming the train id), and passes full-strength parity including a coverage check: a
train PR whose CHANGELOG entry never lands fails the train-close parity. With no trailer commits
in play, parity behaves exactly as before. When to train and when never: `CONTRIBUTING.md`,
"Release trains".

## 1.20.14 - 2026-11-24

### Changed

**Worker contract: never end a turn parked on a background task's completion notification.** A
completed background task reaches a worker only while that worker is mid-turn; an idle worker is
never re-invoked by its own completed task, and a `run_in_background` Bash call and a Monitor
stall identically, so switching between them is not a fix. `templates/.claude/agents/worker.md`
(new self-service delta) and the headless `templates/governor/worker-prompt.md` (capability
posture bullet) now require any wait to be a foreground bounded poll (repeated short calls under
a total-wait cap set before starting), or an ending that reports what shipped plus what is
pending and stops.

## 1.20.13 - 2026-11-24

### Added

**`tools/run-suite.sh`: one local runner with the suite's run order.** The shard
semantics lived only inline in the CI workflow YAML: a local full-suite run was a
hand-rolled sequential loop (CONTRIBUTING carried the loop verbatim), several
minutes of wall clock, and nothing local could even state, let alone verify, the
packing-order rule. The runner builds the order from `tools/slow-tests-first.txt`
(stale entries skipped, every unlisted test completed in the alphabetical tail),
asserts that order covers every `test-*.sh` exactly once, selects `--shard i/n`,
and adds `--jobs N` concurrent mode with per-test logs captured to files and a
fail summary at the end. `ci.yml` now invokes the runner instead of embedding the
logic, so CI and a local full run share one definition of the order; a full local
run with `--jobs 8` lands near CI's sharded wall clock. New hub-context test
`test-run-suite.sh` covers the order build, the coverage assertion (negative
controls: dropped and duplicated test file), shard-partition completeness, and
`--jobs` reporting the same pass/fail set as sequential on a deliberately broken
fixture test. CONTRIBUTING's dev loop now ends with `tools/run-suite.sh` and
scopes negative controls to the new test file only, never the whole suite.

## 1.20.12 - 2026-11-24

### Fixed

**`worktree:new` no longer prints a success banner over a half-built tree.** A sub-repo
`git worktree add` piped through `sed` reported the FILTER's exit status, so a rejected add
(branch already checked out elsewhere, `-b` refused) looked like success while the repo was
never checked out and the ports banner still named it. Each add now runs through a `wt_add`
helper that reports the real status: a failed checkout is a hard failure (exit 1, every
failed repo named, the banner built only from repos actually confirmed checked out), and a
`-b` rejection whose branch now exists (created concurrently or left by a prior partial run)
is retried as a plain checkout instead of a hard failure. A commit-hook install failure
(`install_subrepo_attribution_hook` / `install_subrepo_pre_commit_hook`) was swallowed by
`|| true`, leaving a tree whose format guard silently never runs; failures are now
accumulated and fatal (exit 4), both in the per-repo loop and in the post-bootstrap
re-assert. A leftover branch that is behind origin/main with real diverged commits can
still produce a plausible tree that only conflicts at PR time; healing that is a new
BEHAVIOR, so it ships OFF behind `WORKTREE_DRIFT_GUARD=1` (documented in the `new.sh`
header): enabled, a merely-stale branch is fast-forwarded and a diverged one refuses
creation with exit 5; the default (`0`) keeps today's behavior exactly. New tests:
`scripts/govern/test/test-worktree-new-exit-codes.sh`,
`scripts/govern/test/test-worktree-new-drift-guard.sh`.

**`worktree:rm` refuses to delete a worktree while a dev-stack process still runs inside
it, and kills the processes the port pass cannot see.** The existing kill pass only sees a
process that is LISTENING on a port `worktree.env` declares; a node child of a watcher
outlives its parent holding nothing a port scan can find, and once the directory is removed
the cwd string is the only identification left. A second kill pass sweeps by cwd, scoped to
this worktree and to a generic dev-stack allowlist (`STACK_KILL_NAMES`, env-overridable), so
the operator's shell sitting in the directory is never touched. After both passes the run
re-measures and REFUSES the removal while an allowlisted process survives (a teardown that
returns 0 under a live process produced exactly the ownerless port-squatting orphan this
prevents); `--force-clean-fail` waives the gate, and it is a SEPARATE flag from `--force`
because the governor's automated teardown always passes `--force` and must not silently
waive a live-process gate. New test:
`scripts/govern/test/test-worktree-rm-cwd-kill.sh`.

**The worktree registry gc and the slot allocator's reclaim are one shared implementation,
and the allocator reclaims orphaned slots instead of refusing on a wedged registry.**
Orphan detection lived inline in `worktree:status --gc`, so the allocator's "no free slot"
refusal could not reuse it and slot allocation stayed wedged until an operator ran gc by
hand. `wt_registry_gc` (backed by `wt_registry_find_orphans`) is now the single gc: status
`--gc` delegates to it, and the allocator calls it inside its existing critical section
when the registry looks full, before refusing with the live/orphan split named instead of a
bare threshold. The allocatable ceiling is a documented knob (`WT_MAX_SLOT`, default 99, no
behavior change). New test: `scripts/govern/test/test-worktree-registry-gc.sh`.

**The worktree reaper stops holding resolved-and-deleted tickets' worktrees forever.** A
squash-merge severs SHA ancestry: the commit `worktree:new` branched off is never an
ancestor of the squashed merge commit origin/main gains, so a resolved ticket's worktree
reported "unmerged" against every repo it touched for as long as it existed. The unmerged
blocker is now downgraded ONLY when both signals agree: the ticket named by the `t<N>` slug
is gone from tickets.md, AND the repo's committed tree is byte-identical to origin/main
(`git diff --quiet`), which together prove the content landed and the ahead commits are a
squash-merge ancestry artifact, not unlanded work. Either signal alone, or a tree with real
unlanded work, still blocks the reap. New test:
`scripts/govern/test/test-worktree-reap-ticket-gone.sh`.

## 1.20.11 - 2026-11-24

### Fixed

**A lock or install slot held by a subshell is now reclaimable when that subshell dies.** All three
claim primitives (`govern::_lock_claim`, `sem_claim`, `wt_lock_claim`) stamped the holder file with
`$$`, which keeps the top-level ancestor's pid inside a subshell, so a claim taken by a subshell (a
backgrounded install under the concurrency cap, a killed worker) recorded its still-living ancestor;
pid-liveness reclaim then saw the slot as alive for as long as the ancestor ran, and the slot could
never be reclaimed. The holder file now records the claiming shell's own pid via the noclobber
subshell exec'ing `sh -c 'echo $PPID'` (bash 3.2, the system bash on macOS, has no `$BASHPID`).
A claim taken in a parent and released in the same parent stamps the same pid as before and behaves
identically; every current caller acquires and releases inside the same shell, so no existing
behavior changes except that a dead subshell's slot becomes reclaimable, which is the defect. The
reclaimable stamp is a defect fix, so it ships ON with no opt-in knob. New test:
`scripts/govern/test/test-lock-holder-pid.sh`.

## 1.20.10 - 2026-11-24

### Fixed

**The live-run probe now works in existing workspaces, not only fresh installs.** The probe helpers
(`wsp_run_live`, `wsp_pending_sync_mark`, `wsp_pending_sync_clear`) shipped inside the `workspace.sh`
template, the one file `/shiploop:update` never regenerates, so every workspace scaffolded before
1.20.7 kept treating a declared `GOVERN_RUN_PROBE` as live forever: `npm run sync` and the
post-merge sync skipped the checkout, and no pending-sync marker was ever written or shown. They now
live in `scripts/lib/run-probe.sh`, a mechanism lib the update installs and refreshes through the
same keep machinery as every other mechanism script; `workspace.sh` keeps only the knob values. A
workspace whose `workspace.sh` predates the helpers gets a working probe on its next update, with no
configuration change; a workspace whose update has not run yet keeps the documented fail-safe
(declared probe counts as live).

## 1.20.9 - 2026-11-24

### Fixed

**`/shiploop:update` keeps locally edited githooks, project commands and agent definitions.** The
`githooks`, `commands` and `agents` components now install through the same keep machinery as the
mechanism scripts: a file that differs from the hub and is not a version shiploop shipped is left
alone, the hub copy lands beside it as `<file>.shiploop-new`, the run ends with the KEPT block, and
the stamp is held. An unedited older shipped version still upgrades. Their files are in
`--list-mechanism-files` and `templates/lib/mechanism-hashes.txt`. A `worker.md` that differs only in
the operator's `maxTurns` is not treated as edited.

**`/shiploop:update` no longer re-adds a template `.gitignore` line a workspace removed.** The update
records the template patterns it has offered in `scripts/lib/.gitignore-applied` and appends only
patterns not yet recorded; a recorded pattern missing from `.gitignore` is a deliberate removal. On the
first run with no record, an absent pattern that shipped before the record existed
(`templates/lib/gitignore-baseline.txt`, frozen) or that is derived from the workspace's repos and
package manager counts as removed; only a static pattern the baseline never listed is appended. Skipped
removals are reported in one line.

## 1.20.8 - 2026-11-24

### Docs

**CONTRIBUTING: never treat `mkdir`'s exit status as a lock.** Some coreutils builds let two racers both succeed, so new locks claim through the existing helpers (or the same `O_EXCL` holder-file idiom).

## 1.20.7 - 2026-11-23

### Fixed

**The governor no longer commits queue edits it did not make.** `land-resolution.sh` and
`file-ticket.sh` stage the whole on-disk `queue/tickets.md`, so an uncommitted block written by an
operator or by a product's own runtime was published under a resolve or filing commit. Every script
that commits the file (`land-resolution.sh`, `file-ticket.sh` in commit mode,
`escalations-apply-answers.sh`, `externalize-low-tickets.sh`, `govern::cas_edit` on the queue) now
calls `govern::queue_foreign_changes` after taking the bookkeep lock and before its pre-edit sync, and
on any uncommitted change lists it and exits `12` without stashing, discarding or committing.
`resolve-ticket.sh` runs the same check before any merge, so a PR is never merged when its booking
would be refused; a refusal after a merge says "PR merged; queue not booked" and the recovery is
`resolve-ticket.sh <N> --no-merge`.

**Behavior change on update (the guard is on by default).** Resolve and filing now refuse, with exit
`12`, when `queue/tickets.md` has uncommitted edits they did not make, for example another session's
unfinished hand edit in the main checkout. The refusal names the changes. To proceed: commit them if
they are yours, discard them if not, then re-run. `GOVERN_QUEUE_FOREIGN_GUARD=0` turns the check off.

**The allocator never reissues a number.** `govern::next_ticket_number` also takes the highest number
named by a `file #N`, `resolve #N` or `delete #N` commit subject in the queue repo's history, so a
ticket filed by hand and later resolved and deleted can no longer be handed out again. A PR
reference such as `repo#12` never counts.

### Added

**An opt-in live-run probe with a durable deferral.** `GOVERN_RUN_PROBE` names an executable (relative
to the workspace root, called as `<probe> <repo> <checkout-dir>`) whose exit 0 means a product run is
live in that checkout. `wsp_run_live` in `lib/workspace.sh` wraps it with a 5s bound, and a probe that
is missing, not executable or too slow counts as live. `npm run sync` skips a live checkout, and
`resolve-ticket.sh`'s post-merge fast-forward (`GOVERN_POST_MERGE_SYNC=1`) does too. Every skip or
failed fast-forward writes `governor/.pending-sync/<repo>` (now in the gitignore template), and a
successful fast-forward by either path deletes it. The SessionStart hook `check-main-on-main.sh`
prints one non-blocking line per marker, deleting silently one whose sha the checkout already contains.
Unset by default, so nothing changes on bump. New tests: `test-queue-foreign-guard`,
`test-ticket-numbering-log`, `test-post-merge-sync-probe`, `test-sync-run-probe`, `test-pending-sync-hook`.

## 1.20.6 - 2026-11-23

### Changed

**`/shiploop:update` no longer silently overwrites a workspace-local fix to a mechanism script.**
`core-scripts`, `worktrees` and `govern` installed every script with a bare `cp`, so a
converge replaced local edits with the hub's version and said nothing; a workspace's own fixes to
many scripts could vanish unnoticed. They now install through
`mechanism_install_component`, the same idea seeds already used: an absent file is copied, a byte-identical one
is skipped, and a file whose sha256 is a version shiploop ever shipped
(`templates/lib/mechanism-hashes.txt`, built by `tools/gen-mechanism-hashes.sh` from git history) is
provably unedited and upgraded. Any other file carries local edits, and the keep is per component: when any file of a component has
local edits, every file of that component that differs from the hub is KEPT (a sibling equal to an
older shipped version is kept with them, so a component is never half hub, half local). Each kept file gets the hub's version
written beside it as `<file>.shiploop-new` (same mode; `*.shiploop-new` is in the gitignore
template), and the run ends with one `KEPT N file(s) with LOCAL EDITS` block naming each. While any
file is kept, `.harness-version` is not stamped, so the workspace keeps reading as behind. Merge the
`.shiploop-new` by hand or port the fix upstream with `/shiploop:push`.

**The purge of retired files keeps what carries local edits.** `purge_removed` deleted every path in
`templates/lib/purge.txt` blindly, including a retired script a workspace had fixed and still calls from
`package.json`. It now deletes a retired path only when its sha256 is a version the hub shipped
(`mechanism-hashes.txt` also records every historical hash of every `purge.txt` path, keyed by installed
path; a directory entry is walked per file). Anything else is kept and named in the KEPT block as
"retired by the hub, kept because it carries local edits", and the stamp is held back. `check-manifests`
fails when a `purge.txt` path has no recorded hash.

**`--overwrite-local-edits`** (new `scaffold.sh` flag, off by default) restores the old
overwrite-everything behaviour, purge included for an operator who wants their local edits gone.

**`/shiploop:update` runs the workspace's offline tests around the bump.** When the workspace has
`npm run test-harness` or `scripts/tests/`, the command runs it before and after, reports every test
that went green to red, and does not leave the workspace stamped as converged if any did.

### Added

`scaffold.sh --list-mechanism-files` (the single list the installer, the generator and the check all
read), the `mechanism-hashes-current` check in `tools/check-manifests.sh` (every currently-shipped
mechanism script's hash must be in the manifest; run `bash tools/gen-mechanism-hashes.sh >
templates/lib/mechanism-hashes.txt` after changing one), and `test-mechanism-local-edits` (hub-context).

## 1.20.5 - 2026-11-23

### Fixed

**The install semaphore and the worktree registry lock now claim exclusively.** Both still trusted
`mkdir`'s exit status alone, so on a runner whose `mkdir` is a Rust coreutils build (two racers on one
path both exit 0) the install semaphore admitted more concurrent installs than its cap, and two
`worktree:new` calls could hold the slot-allocation lock together. Each slot, the semaphore's
`.reclaim` mutex and the registry lock are now claimed the way the govern locks are: create the
directory, then create its `holder` file with noclobber (an `O_EXCL` open), and a claimer whose
holder create fails has not claimed. The idiom is mirrored in `install-semaphore.sh` and
`worktree/lib/registry.sh` rather than sourced, because each installs under a different `scripts/`
directory. The registry lock is now released with `rm -rf` since it holds a `holder` file.

**Two waiters can no longer both reclaim one stale lock.** Each judged the lock stale independently,
so the second waiter's removal could delete the fresh lock the first waiter's successor had just
claimed. Reclaim in `govern::lock_acquire`, `govern::lock_try` and the registry lock is now
serialized behind a short-lived `<lock>.reclaim` claim, with the dead-holder and age checks repeated
inside it; a waiter that cannot take it returns to its normal retry. A `.reclaim` older than 60s (a
reclaimer that died) is removed. The semaphore applies the same 60s rule to its `.reclaim` mutex.

### Added

`test-lock-exclusive-sites.sh` shims a `mkdir` that always exits 0 and asserts exactly one winner per
claim primitive, the semaphore cap, single-holder registry sections, and the stale-reclaim ordering.

## 1.20.4 - 2026-11-23

### Fixed

**Concurrent governors could lose a queue edit when a lock was released mid-check.** A waiter whose
`mkdir` on a lock failed, and whose holder then released the lock before the staleness check, read no
holder and an unavailable mtime (0), which `govern::_lock_age` turned into an age of decades. The
waiter judged the lock stale and removed the path, which by then could be a fresh lock another actor
had just taken: two holders, one lost update. An unavailable mtime now reads as age 0, so a vanished
lock is retried with `mkdir` and never reclaimed. Covers both `govern::lock_acquire` and
`govern::lock_try`.

**A non-exclusive `mkdir` no longer lets two actors hold one lock.** The lock helpers trusted
`mkdir`'s exit status as the only exclusion point. On a CI runner whose `mkdir` is a Rust coreutils
build, two racers' `mkdir` of one path both exited 0, so both entered the critical section (a double
apply of one validation result). A claim now also creates the lock's
`holder` file with noclobber (an `O_EXCL` open), which only one racer can do; the loser sees a held
lock and waits or gives up.
The install semaphore and the worktree registry lock still claim with `mkdir` alone.

## 1.20.3 - 2026-11-23

### Added

**A post-merge check gates "landed".** After `resolve-ticket.sh` merges a PR, the new
`post-merge-check.sh` runs `GOVERN_POST_MERGE_CMD` in a throwaway checkout of the freshly fetched
merged `origin/main`. A failing check, or a merged ref that cannot be checked out, refuses to book the
ticket as landed and reports the PR as merged but blocked. Worktree-green is not merged-green when PRs
stack, because each PR's CI ran on its own branch base. The command is empty by default, which leaves
the gate inert; `GOVERN_POST_MERGE_GATE=0` is the kill switch.

**Opt-in local sync after a merge.** `GOVERN_POST_MERGE_SYNC=1` fast-forwards (ff-only) the sub-repo's
local checkout after a merge, only when the post-merge check passed and the checkout is on its default
branch; otherwise it skips and names the branch on stderr. Default `0`: the checkout is never touched.

**`worktree:rm --sweep` also reclaims directories the registry never recorded.** A second pass walks
the worktree base for unregistered directories and removes the ones that are real git worktrees, old
enough, free of live sessions, clean and without commits beyond their base. `worktree:status` lists
such directories too.

**Rules-on-touch hook lines for tickets and PRs.** Touching the queue now delivers a numbering rule
(next number is one plus the highest heading and git history), and touching a pull request delivers
the REST recipe for patching an open PR body instead of `gh pr edit`.

### Changed

**Worktree creation fetches before it picks a base, and refuses when the fetch fails.** A base taken
from an origin ref that was never refreshed is how a later merge drops an earlier PR's lines, so a
repo with an origin whose fetch fails now aborts the worktree instead of branching off stale local
main. `GOVERN_BASE_FETCH_GATE=0` restores the best-effort fallback; a repo with no origin keeps using
local main. On by default.

**`ship.sh` refuses to run from the primary checkout** (it would stage and push that checkout's stale
sub-repo HEAD instead of the worker's work), and resolves ticket headings from the primary checkout's
queue even when run from a worktree (`GOVERN_TICKETS_FILE` overrides). `GOVERN_SHIP_PRIMARY_GUARD=0`
disables the guard. On by default.

**`await-ci.sh` tells a PR with no checks from a failed `gh` call.** A genuinely checkless PR (empty
status rollup) is reported as such after a verification pass; any other failure still fails closed.

**The worktree registry library refuses to run inside a linked worktree and ignores an inherited
`WT_ROOT`.** `wt_registry_write` also refuses any write that moves or drops the main-checkout slot.
`doctor.sh`, `worktree:status` and `worktree:rm` read the registry only through the library, so a
refusal is loud instead of rendering an empty list.

### Fixed

**`pre-dispatch-check.sh` no longer corrupts the verdict or writes a stray file.** The overlap nudge
prints to stderr again; a mangled redirect had made it write a file named `govern::overlap_nudge` into
the working directory. A nudge printed on stdout would also have glued onto the verdict and dropped a
proceeding ticket from its batch.

**A multi-batch plan no longer aborts between batches.** `plan.sh` counted measured files with
`grep -c .`, which exits 1 on empty input and killed the run under `set -e` plus `pipefail`; a refusing
batch could cost the next batch its verdict.

**`worktree:rm --sweep` reads directory mtimes on GNU systems.** It tried the BSD `stat -f` form
first, which on GNU prints a multi-line filesystem block and aborted the age arithmetic. It now reads
GNU first, strips non-digits, and treats an unreadable mtime as unmeasurable (the directory is kept).

**The post-merge local pull is no longer unconditional.** The merge path used to fast-forward the
local checkout after every merge, even when the post-merge check had failed and on whatever branch was
checked out. It now happens only under `GOVERN_POST_MERGE_SYNC=1` as described above.

**`workspace.sh` seeds `GOVERN_POST_MERGE_GATE`, `GOVERN_POST_MERGE_CMD` and `GOVERN_POST_MERGE_SYNC`**,
and `CONFIGURATION.md` documents them along with `GOVERN_BASE_FETCH_GATE` and
`GOVERN_SHIP_PRIMARY_GUARD`. A doc comment in `resolve-ticket.sh` that an insertion had cut in half is
whole again, and comments that carried provenance now state the mechanism.

### Removed

**`test-worktree-reopen.sh`.** It relied on overriding `WT_ROOT` from the environment, which the
registry library no longer honors; `test-worktree-registry-guard.sh` and
`test-worktree-unregistered-sweep.sh` replace it.

## 1.20.2 - 2026-10-08

### Fixed

**The README defines "worker" again on first use.** A rewrite of the "How it works" list dropped the
appositive, so the vocabulary test failed on every push to main. The first mention now reads
"a fresh worker, a single-ticket session in its own Git worktree".

**The post-merge release-parity check waits for the release to be cut.** A release here is cut after
the merge, so the push-to-main run could start before the tag existed and fail on a release that was
seconds from published. `tools/check-release-parity.sh --post` now honors
`RELEASE_PARITY_POST_WAIT` (seconds, default 0) and `RELEASE_PARITY_POST_POLL` (seconds, default 20):
on failure it refetches tags and re-runs the whole check until it passes or the wait elapses, and only
the final attempt's result counts. The push run waits up to 300 seconds; the daily schedule does not
wait, since a missing tag by then is real drift.

## 1.20.1 - 2026-10-07

### Changed

**A turn that needs the operator now ends with the whole ask.** The Stop-hook ticket sweep used to
tell the agent "nothing to file, say so in one line and stop", so a hook-forced bookkeeping turn
became the last message the operator read and buried the decision the session was waiting on. The
sweep now requires the full ask at the end of that reply whenever anything is still pending, and the
seed `CLAUDE.md` (How to operate, rule 5) defines its shape: what got done, each decision numbered
with what yes and no change and the agent's pick, what happens next with dates, and how to answer.
An unedited workspace `CLAUDE.md` picks the rule up on `/shiploop:update`; a customized one keeps
its own text, so add rule 5 by hand there.

## 1.20.0 - 2026-10-03

### Removed

**The manual supervisor audit is gone: `govern-supervise.sh`, `npm run govern:audit`, and
`governor/supervisor-prompt.md`.** Nothing called it: no hook, dispatch step or resolve path ran
the audit, and nothing read its halt verdict. The `GOVERN_SUPERVISOR_MODEL` knob and the
`supervisorConcerns` field of `pending-escalations.json` go with it. Both removed files are listed in
the purge manifest, so `/shiploop:update` deletes them from an existing workspace. Neither holds
operator data.

### Changed

**The README glossary matches the shipped code.** The governor row no longer claims the script layer
never calls a model (only the gate, resolve and land path is model-free), the scout row no longer
describes a deleted pass, the subagent and worker rows no longer contradict each other, the driver
row names its advisor role, and the worker row names no model and no tier escalation. The command
table drops `govern:audit`, `govern:context-budgets` and `govern:trim`.

## 1.19.13 - 2026-09-24

### Added

**Worktrees default inside the workspace, so no manual trust step is needed to start.**
`WORKTREE_BASE` now defaults to `<workspace>/.wt` (gitignored), inside the working-directory grant a
worker already has. A fleet that configures a base outside the workspace root gets it written into
`permissions.additionalDirectories` in `.claude/settings.json`, plus a trust line from `doctor.sh`
reporting whether the workspace is trusted. Existing fleets with an explicit base are unchanged.

**`govern:dispatch-packet` and `govern:ship` give a worker everything it needs to start and land, in
one command each.** `govern:dispatch-packet -- <N>[,<N>...]` creates the worktree and writes a packet
(the ticket text, recorded gotchas, budget, paths, and test command) plus the one-line dispatch
prompt. `govern:ship -- <N>[,<N>...]` stages tracked changes, commits, pushes, and opens or reuses the
PR, refusing any untracked file that was not named explicitly.

**`pre-dispatch-check.sh` accepts a batch plan, not just a single item.** A plan like `12,14 17`
(comma groups one worker, space separates parallel workers) runs every existing gate per item, then
checks each batch for a shared sub-repo and a size at or under the new `GOVERN_GROUP_MAX` (default
6), printing the reason for anything it drops. `GOVERN_BATCH_MEMBER_TURNS` (default 60) caps turns per
member inside a batch.

**`worktree:rm -- --sweep` clears orphaned worktrees on its own.** A packet-created worktree older
than the wall-clock watchdog window, clean and holding no commit beyond its base branch, is removed;
anything else is reported and left alone.

### Changed

**Workers carry a fixed `maxTurns: 150`, never `git stash`, and can't spawn another worker.** The
router-posture guard enforces the last rule directly: an `Agent(subagent_type: "worker")` call whose
own caller is itself a worker is denied.

**verify-filter rewrites a plain, unwrapped test command instead of only denying it.** In a
`bypassPermissions` session, a matching command is now allowed with an `updatedInput` that wraps it
for verification; every other session keeps the deny path, with a wrap instruction in the denial.

**The validation gate blocks only on structure, never on prose.** It now looks solely at the heading
marker and the `Type` field, so a ticket that merely discusses validation in its body text no longer
trips it.

**The dispatch-routing guard denies only for an item that actually exists.** It checks a referenced
number against the queue file and denies only when that item is really there, rather than reacting to
any number-shaped mention.

**The LOOP check keys on the full command and is windowed.** A repeated multi-line command counts as
one record instead of fragmenting on its own embedded newlines, and the repeat count is windowed over
a fixed number of recent commands instead of accumulating for the whole session.

**The proposal gate checks every item in a batch dispatch.** A `Resolve <a>, <b>.` dispatch prompt now
gates every number it names, not just the first.

## 1.19.12 - 2026-09-23

### Changed

README.md, the plugin manifest and marketplace descriptions, and SKILL.md now describe what the
harness does: model tiering, a scripted codebase index, deterministic fixes for mechanical changes,
output suppression in the transcript, a wall-clock watchdog, and ticket batching.

`deterministic-apply.sh`, `verify-filter.sh` and `agent-watchdog-guard.sh` no longer write a per-run
event log, and `common.sh` drops three CLI flag probes (`--max-turns`, `--max-budget-usd`,
`--settings`) that nothing calls.

## 1.19.11 - 2026-09-15

### Added

**`deterministic-apply.sh` applies an advisor-authored patch with no model call at all.** A ticket the
advisor has already judged mechanical (a config bump, a stale line deleted, a known rename) takes
`--patch <file>|-`, applies it, verifies it and opens the PR without ever invoking `claude`, so a
purely mechanical change no longer costs a full worker spawn.

Every guard resolves doubt to a fall-through rather than trying to recover: it rejects rename and
binary patches, caps the file count, requires every patched path inside the ticket's measured
**Files:** paths, resolves to exactly one owning sub-repo (refusing a patch spanning two or touching a
root-level path), requires a clean tree on the default branch, refuses a live worktree collision, runs
`git apply --check` before applying, and reverts on a failed operator-supplied verify command run
through `verify-filter.sh`. `GOVERN_DETERMINISTIC=0` is the emergency disable; the path defaults on,
since the advisor only reaches for it once it has already decided the ticket is mechanical.

**A worker can land a named group of tickets from one PR.** Tickets sharing measured file paths can be
dispatched as one group: one worker, one worktree, one branch, one PR, one report. `worker-prompt.md`'s
new "Ticket groups" section states the hard rule first, that the branch only carries work for tickets
the report marks resolved, and a ticket the worker cannot finish never lands on it.

`resolve-ticket.sh`'s landing step reads a report's `tickets` array when present: it lands each
resolved entry through `land-resolution.sh`, records parked or failed entries in ticket history, and
leaves anything the array does not name untouched in the queue. A single-ticket report with no array
lands exactly as before. Whether to group tickets is the dispatching session's call per name, not
configuration: a `GOVERN_BATCH_MAX` knob was dropped in the same change, since a default-off knob
leaves the mechanism unused.

**A retry can adopt a worktree a prior attempt left behind instead of erroring.** `worktree/new.sh`
gains `--adopt`: by default an existing path at that name still errors, but with the flag, a registry
match on the exact name and branch, and no live holder, it hands the tree back with its dirty state
reported rather than checking out fresh or stashing. `pre-dispatch-check.sh` notes on stderr when a
preserved worktree exists for a ticket, and `worker-prompt.md` and `worker.md` tell a worker to treat a
prior attempt's own notes in an adopted tree as a starting point, never as fact.

### Changed

**Named-ticket dispatch runs workers adjacently instead of one at a time.** A worker spawned while
another is still running reads the shared cache prefix instead of paying a full write for it, so naming
several tickets now starts the next worker while the previous one's PR and resolution are still in
flight, rather than walking each fully through gate, worker, resolve before starting the next. The
per-ticket gate still runs individually before each worker starts, and a skip or refuse drops only that
ticket, not the group; resolution stays sequential, and worktree isolation is stated alongside the
doctrine so concurrency is never permission to share a tree. `templates/governor/README.md`, the seed
`CLAUDE.md`, and both router-posture hooks describe adjacency in place of "one at a time".

### Fixed

**Worker lifecycle now shows up in status and the fleet monitor.** A worker subagent has no pid of its
own, so nothing wrote `worker_spawned` or `worker_done`, and `status.sh`, the statusline segment and
`fleet-monitor.sh` could never show a worker that was actually running. `worker-event-emit.sh` binds
`SubagentStart` (with a `PreToolUse` fallback, made idempotent via a per-agent spawn marker) to emit
`worker_spawned`, and `SubagentStop` to emit `worker_done`. Every row carries `agent_id` and
`agent_type` where a pid used to sit; `status.sh` and the statusline fold and reap by that identity and
by spawn-event age (`GOVERN_WORKER_STALE_S`) rather than `kill -0`. Driver liveness, a real forked
`claude -p` process, still polls by pid since it has one.

**`resolve-ticket.sh`'s red-CI refusal shows the failing excerpt instead of just saying no.** The rc=3
branch (CI red or pending) was silent about which job failed or what it printed, leaving the reader
holding a red PR with no evidence. `ci-log.sh` already produced a bounded, `gh`-only excerpt of the
failing steps; it is now wired into that branch and printed on stderr alongside the refusal. The call is
fail-open and guarded so it can never abort the script under `set -euo pipefail`, and
`GOVERN_CI_LOG_MAX_LINES` is documented in CONFIGURATION.md.

### Removed

**The headless dispatch launcher, run-loop and scout machinery are deleted outright, not just
disabled.** Earlier releases stopped calling `spawn-worker.sh`, `run-loop.sh` and `scout-ticket.sh`;
this one removes the files along with everything that only existed to feed them: the `attempts.jsonl`
ledger and its readers (`resolve-ticket.sh`'s `rt_history_enrich()` now reads `worker.jsonl` only),
`measure-prefix.sh` and its request-capture proxy (`capture-proxy.mjs`, `capture-report.mjs`), and eight
environment knobs with zero code readers (`GOVERN_WARM`, `GOVERN_EXECUTE_ONLY`, `GOVERN_RETRY_CLASSIFY`,
`GOVERN_MAX_BAD_STREAK`, `GOVERN_MAX_RUNTIME`, `GOVERN_RESPEC_ON_CAPABILITY_FAIL`,
`GOVERN_TOKEN_POLL_S`, `GOVERN_WORKER_MAX_TOKENS`) that README.md, SECURITY.md and SKILL.md documented
as live despite no code backing them. `lib/common.sh` alone sheds 23 dead functions. Every comment and
doc still describing the launcher as a live second lane, across code comments, `worker-prompt.md`,
README.md, the seed `CLAUDE.md`, command docs and the plugin's asset diagrams, is rewritten
present-tense to name the single in-session worker-subagent lane that runs today.

## 1.19.10 - 2026-09-13

### Added

**`/shiploop:setup` can now start a project that has no git repo yet.** Fresh mode used to stop when
a folder contained zero sub-repos, printing `mkdir && git init` instructions for the operator to run
before re-running setup, so shiploop could only be applied to a folder that already held a repo.

Zero sub-repos now routes to a new Phase G, which creates the first sub-repo as part of setup:
`wrap.sh --greenfield` makes the directory, moves in whichever loose top-level entries the operator
selects, runs `git init` and the first commit, then scaffolds the workspace around it. Workspace-owned
paths (`.specs/`, `.omc/`, `.claude/`, `node_modules` and the scaffold's own directories) are
classified as reserved and stay at the root, never offered for the move.

Greenfield reuses wrap-in-place's transform machinery rather than duplicating it: the same staging
directory and rename, the same undo script written before the first move, the same rollback trap and
exit codes. Its undo differs in one way it has to, removing the sub-repo it created including the
`.git`, so a rollback cannot leave behind a repo the operator never made. `scaffold.sh` is unchanged,
because the greenfield path always hands it exactly one repo and the "at least one sub-repo"
invariant still holds.

## 1.19.9 - 2026-09-13

### Fixed

**Comments in the govern scripts, the watchdog hook and `CONFIGURATION.md` that cited documents now
state the rationale itself.**

## 1.19.8 - 2026-09-13

### Fixed

**`sync` stopped advertising a script that does not exist.** Its closing line told the operator to
run `<pm> run status`, but `scripts/status.sh` was deleted long ago, so the one command sync handed
you crashed with `Missing script: "status"`. The hint now points at `doctor`, which is the check that
actually reports whether the workspace is healthy.

## 1.19.7 - 2026-09-12

### Fixed

**The stall check asks the filesystem whether work happened, instead of guessing from tool names
(#192).** It reset its counter only on an `Edit`/`Write`/`NotebookEdit` tool_use, so a child told to
prefer the shell for file changes (heredocs, `cat >`, `sed -i`) mutated files on nearly every turn,
emitted none of those tool_uses, and read as stalled while it was converging. It now fingerprints the
working trees it can resolve, hashing `git status --porcelain --untracked-files=all` together with
each tree's HEAD, and treats any change as progress. Untracked files are included because a brand new
file is the most common shape of real progress; HEAD rides along so that COMMITTING registers as
progress rather than fingerprinting back to the pre-start value once the porcelain output empties. On
an agent's first check there is no baseline to compare against, so uncommitted work on disk is taken
as the evidence. An unresolvable tree, a missing `git`, or any `git` failure degrades to allow: a
check that cannot tell must never be the thing that denies a stop.

**A read-only child is never stalled (#192).** A `lookup` or an `investigator` is not supposed to
produce a diff, so no diff is what success looks like for it. The check fired on them anyway, and
twice in one day a read-only child spent its final message arguing it was not stuck instead of
delivering its findings, losing both reports. The exempt set is `GOVERN_READONLY_AGENT_TYPES`,
defaulting to `lookup,investigator`. The loop and tool-error-rate signatures are untouched for every
type: both are evidence of a child fighting its tools, which needs no filesystem to confirm.

**A watchdog denial ends a child's turn instead of deadlocking it (#192).** Once a cap tripped, the
watchdog denied every tool call ("stop now and report") while the stall check simultaneously refused
the stop ("land real progress"). The child was denied the tools that would produce a diff and denied
the exit, and burned its remaining budget cycling between the two. A watchdog denial is now terminal:
the stall path lets the child stop and file its report.

## 1.19.6 - 2026-09-12

### Added

**The scaffolded `CLAUDE.md` carries two rules about spawning (#190).** Ask before a sweep or a
fan-out, scoped deliberately to blast radius rather than to every dispatch: one worker on one ticket,
a lookup, an investigation feeding an answer all just go, because asking each time is noise the
operator has to clear. The rule fires on a sweep (many files, whole-tree, broad rewrite), a fan-out
(a child that will spawn its own children), or anything expensive or awkward to undo, and it fires
BEFORE the child runs, because a child already running reduces the operator's choice to kill or
allow. Alongside it: a child inherits none of its parent's instructions, so every constraint has to
be passed down explicitly. A dispatch carrying a tight scope (one worktree, no deletions, no git
writes) fanned out to four children that saw none of it, and files were deleted in a tree the parent
had been told not to touch.

## 1.19.5 - 2026-09-12

### Removed

**The per-agent token-volume rail is deleted (#189).** `GOVERN_AGENT_TOKEN_BUDGET` and the deny
path it fed are gone from `templates/hooks/agent-watchdog-guard.sh`. It counted
`input + output + cache_read + cache_creation`, and cache reads are re-paid every turn for the same
prefix, so the total grew with turn count rather than with spend and was dominated by the cheapest
token class. Worse, a volume cap cannot pay for itself: killing a warm subagent discards its cache
and forces a cold replacement to pay cache creation above input price plus full-price re-reads, so
firing costs more than not firing except against a worker that would never have finished. That case
is already covered by two rails that stay and that measure the real failure instead of a proxy: the
wall-clock ceiling in the same hook (`GOVERN_AGENT_WALLCLOCK`) and the stall, identical-command-loop
and tool-error-rate detection carried to in-session children by `agent-progress-guard.sh`. The
child's token count is still recorded as a field on the wall-clock kill event, so the measurement
survives without the enforcement. `govern::cumulative_tokens` is kept: the headless launcher still
calls it.

**A worker can no longer buy an advisor (#188).** The instruction telling a headless worker to spawn
an `Agent` at a capped opus model is deleted rather than softened, and the `advisorModel` field it
consumed is removed from the consult `claim` response. A worker that reaches a fork it cannot
resolve asks the advisor on the interactive lane, or reports an honest escalation. Nothing spawns
an advisor.

### Added

**The proposed-solution gate now fires on the interactive lane (#188).** `GOVERN_PROPOSAL_GATE`
already refused a headless dispatch on a ticket carrying no `**Proposed solution:**`, but nothing
invoked it when a session dispatched a worker subagent, so on the lane people actually use it was a
gate that read as configured and controlled nothing. `templates/hooks/router-posture-guard.sh` now
denies that `Agent` call under the same switch, reusing `govern::ticket_proposal` rather than
re-parsing the queue, and degrading to allow whenever it cannot resolve the ticket.

**Advisor steers are bounded (#188).** New `templates/hooks/advisor-steer-guard.sh` caps how many
messages an advisor sends down to workers it dispatched (`GOVERN_STEER_CAP`, default 12). Past the
cap the next message is denied with instructions to rewrite the ticket's proposal and dispatch
again, because turn-by-turn steering is the premium session implementing through a proxy. A worker
messaging up, a message to `main`, and read-only data-collection children are never counted.

### Changed

**The seed `CLAUDE.md` states the operating model and two rules against guessing (#188).** The
routing table no longer presents a second lane as a peer option. The session is the advisor: it
decides, it does not implement, nothing ever spawns an advisor, and the worker is a subagent
precisely so it can message back and be steered mid-run. Alongside it: never state how code behaves
without opening the file, and comments never cite documents, because a pointer that stops resolving
sends a reader off to invent the answer.

## 1.19.4 — 2026-09-10

### Added

**`config-check.sh` now detects a fleet's local govern config drifting from the hub template, and a
named-but-missing script.** Rail 12 gap: the smoke asserted plenty about internal consistency
(required knobs non-empty, worker-model floor/ceiling) but nothing about correspondence with the
hub, so a workspace could silently run a `GOVERN_WORKER_MODEL` the hub no longer defaults to, or
keep a `npm run <x>` / `package.json` script pointing at a file the hub renamed or removed, forever.
Two live instances the same session: `pre-dispatch-check.sh` was absent from an already-drifted
workspace while `CLAUDE.md` still instructed every session to run it, and `npm run govern` stayed
documented a release after the underlying script was deleted.

- A local knob whose value differs from the hub template's shipped default (currently
  `GOVERN_WORKER_MODEL` / `GOVERN_WORKER_ESCALATION_MODEL`, generically any self-referential
  `KNOB="${KNOB:-default}"` policy default in `templates/lib/workspace.sh`) is now a WARNING naming
  the knob and both values — a deliberate override is legitimate, unnoticed drift is the bug. Declare
  an intentional override with `GOVERN_CONFIG_DRIFT_ACK="KNOB_NAME ..."` in `workspace.sh` to silence
  it. Hub resolution follows `/shiploop:update`'s order (`CLAUDE_PLUGIN_ROOT` →
  `GOVERN_UPSTREAM_HARNESS_DIR` → `~/.claude/skills/shiploop` → plugin-cache glob); unresolvable hubs
  print one soft advisory line instead of erroring.
- A `package.json` script that runs `bash|sh|node <path>` where `<path>` does not exist on disk is
  now a HARD problem (nonzero exit) — the entry is wired to run something, and there is no
  legitimate reason for the target to be missing.
- A root `CLAUDE.md` that documents `npm run <key>` for a `<key>` no longer in `package.json` is also
  a HARD problem by default (tolerates trailing args, backticks, and markdown table cells — the
  actual shapes CLAUDE.md writes commands in), but this one is a weaker signal than a wired script:
  a fleet's CLAUDE.md may legitimately mention a command for a module it hasn't installed. Declare
  that with `GOVERN_CLAUDE_SCRIPT_IGNORE="key ..."` in `workspace.sh`, same shape as
  `GOVERN_CONFIG_DRIFT_ACK` above; it exempts only the CLAUDE.md-prose check, never a genuinely
  wired-but-missing `package.json` script.

`test-config-check.sh` gains eight regression cases (15-22), covering the parsing edge cases as well
as the happy path. Reuses `scaffold.sh --diff-only`'s
existing hub-vs-installed byte comparison philosophy but not its code; that mechanism already covers
whole-file mechanism-script drift (including "hub template exists, installed copy is a missing file"),
this adds VALUE-level knob drift and the specific rule/npm-script-names-a-missing-file case that
`--diff-only` doesn't reach on its own.

## 1.19.3 — 2026-09-10

### Fixed

**The ticket-route guard denied read-only and authoring work over a write verb inside a
prohibition, and never saw a custom-named dispatch child.** `router-posture-guard.sh` (#115), two
defects in the same two-signal matcher:

1. A write marker under a NEGATION ("do not open a PR", "do not create a worktree", "never merge")
   still counted as the write marker it was explicitly forbidding, defeating an otherwise-exempt
   read-only or authoring framing. A prior fix (1.18.4) special-cased only "do not (edit|commit)";
   the same defect reproduced twice more this session on other write verbs the enumerated pair
   didn't cover. The check is now generic: any write_re marker preceded, within a short filler
   window, by a negator (do/does/did not, will not, won't, cannot, can't, never, without) is
   stripped before the write check ever sees it, for every marker in the list.
2. A prompt that only QUOTES or DESCRIBES ticket text (drafting queue-entry prose for a scratchpad,
   quoting a `## #N` heading and a `Fix:` section header as reference material) read as dispatch,
   because the quoted material itself contains ticket references and dispatch-shaped words.
   Authoring now gets its own two-signal exemption, same shape as ticket-shaped itself: an
   authoring verb (draft/author) PLUS a content-artifact noun (prose, write-up, queue entr(y|ies))
   -- neither alone is safe ("draft" also reads "draft a fix", which is real dispatch).
3. The guard only ever scanned the Agent call's PROMPT for a ticket reference plus dispatch intent.
   A custom-NAMED child (`t1004`, `ticket-955`, `w973`) carries both signals in its `name` or
   `description` field alone, even when the prompt body never says "ticket" or a dispatch verb --
   measured across 95 sessions since 2026-09-04, item-named children outnumbered `worker`-typed
   ones roughly 4 to 1, and the prompt-only scan caught none of them. An item-shaped name/description
   (`t[0-9]{2,}`, `w[0-9]{2,}`, `ticket-?[0-9]+`, each with an optional `-<suffix>`) is now itself a
   ticket-shaped signal, still subject to the same read-only/authoring exemption.

Kill switch unchanged: `GOVERN_TICKET_ROUTE_GUARD=0`. `test-ticket-route-guard.sh` gains ten
regression cases across the three fixes, plus the mixed-intent and floor cases that keep a genuine
dispatch prompt denied.

### Breaking

Read this before upgrading. The version number is a patch bump because 1.19.2 was staged and never
published, not because this release is a drop-in. Three things change under you.

**1. `npm run govern` is gone.** The autonomous dispatch loop is retired: `run-loop.sh` (~2074
lines), `govern-improve.sh`, `govern-improve-triage.sh`, `govern-self-apply.sh`, `lock-release.sh`
and `lib/events.sh` are deleted. A workspace that scripts or aliases `npm run govern` breaks.
*Migration:* dispatch from the session you are already in. Run `npm run govern:pre-dispatch -- <N>`
for the pre-spawn gates and obey its one-line verdict (`proceed` / `skip:` / `refuse:`), spawn the
worker, then land it with `npm run govern:resolve -- <N>`. `npm run govern:dry-run` is unchanged.
The gates did not die with the loop: the dependency gate, cross-driver re-verify, the disk
pre-flight, the NA chronic-skip nudge, the overlap nudge, and the failure-streak breaker
(`GOVERN_MAX_TICKET_FAILS`, default 2) all moved into `pre-dispatch-check.sh`, reusing the same
implementations rather than reimplementations.

**2. `config-check.sh` now FAILS a run whose model floor is not strictly below its ceiling.** It
previously printed `GOVERN_WORKER_MODEL` as an informational knob and asserted nothing about it.
*Migration:* if your workspace sets `GOVERN_WORKER_MODEL` equal to (or above)
`GOVERN_WORKER_ESCALATION_MODEL`, fix it before upgrading, or config-check exits non-zero. This is
deliberate. A floor equal to the ceiling makes escalate-once a silent no-op that bills every first
attempt at ceiling rates, and it went unnoticed on one fleet for two months precisely because
nothing asserted it.

**3. No failure class buys a model tier automatically any more.** `GOVERN_ESCALATE_ONCE` and the
`.governor-escalated` stamp are removed. `GOVERN_WORKER_ESCALATION_MODEL` is no longer an automatic
destination; it is now only a cap on what an explicit ticket `Model:` field may request.
*Migration:* a capability failure now files a `Kind: respec` entry in `governor/escalations.md`
instead of silently re-running at a higher tier, so read your escalations. Infrastructure failures
still retry at the same tier, unchanged. **Stated plainly: this is a doctrine decision, not a
measured one.** The capability-failure rate that would justify or refute an automatic escalation
rail does not exist in any corpus we have, because the floor defect above meant a cheap first
attempt almost never happened.

### Fixed

**Retry status came from a directory existing.** `spawn-worker.sh` inferred a retry from
`[[ -d "$WORKTREE_BASE/$slug" ]]`. Worktrees are deliberately preserved on failure, watchdog kill
and interrupt, so any leftover directory made a genuine first attempt skip the floor and buy the
escalation path. It now derives from whether a prior attempt was actually recorded in
`attempts.jsonl`, under both the run-scoped and flat log layouts. Two existing tests had been
simulating a retry by creating a bare worktree directory, so the bug was baked into its own
coverage; both now seed a real attempt row.

**Every dispatch record now says why.** `attempts.jsonl` rows carry `retryClass`, `retryReason`,
`respecRequested`, `respecClass`, and `MODEL_CAP_SOURCE` records which ceiling moved a tier. A
design that changes how tiers are chosen without recording why is how the original overcharge hid
for two months.

**A stale seed-hash and a scaffold divergence.** `component_package_json_merge` had dropped the
`govern` key while the fresh-scaffold path kept it, so new installs and converged installs ended up
with different npm-script surfaces and drift-check stayed quiet about it. `resolve-ticket.sh`
treated every non-zero `merge-pr.sh` exit as land-blocking, including exit 2 (frontend PR-only) and
exit 6 (autonomy pr-only), which would have stranded every multi-repo item with a frontend sibling
un-bookkept.

### Changed

**Workers get a 1-hour prompt cache.** `templates/.claude/agents/worker.md` sets
`experimental.cacheTtl: 1h`. Worker spawns sit a median 83 minutes apart and none of the measured
spawns landed inside the 5-minute default, so each was paying a full cache write against an
always-dead cache. Requires Claude Code v2.1.248 or later, and the docs note `1h` is ignored while a
subscription is on usage credits.

**The README no longer claims workers exclude slash commands and personal settings.** There is no
per-subagent equivalent of `--disable-slash-commands` or `--setting-sources`, so that claim was only
ever true of the headless lane. The tool-schema trim is unchanged and still stated.

### Internal

The test suite went from 188 files to 171. That is not a coverage loss: 18 were loop-only and died
with their subject, 24 had their assertions preserved and re-pointed at `resolve-ticket.sh` or
`pre-dispatch-check.sh`, and the rest were incidental references. Each of the 63 files that
mentioned the loop was read for what it asserted rather than classified by filename.


### Fixed (loop-independence work, landed earlier under this version)

**Three capabilities were reachable only from the dispatch loop, so a workspace that stops
dispatching silently stops recording and stops checking.** This file already names the principle at
`govern-bookkeep.sh:14`, where budget enforcement hit it first: "budgets are a property of the FILES,
not of the run." It was fixed once, for budgets, and never generalized. The same shape was still live
in three more places, and it fails silently by construction: the readers are guarded `|| true`, so
nothing ever reports that a capability has not run.

**The validation sink recorded nothing outside a governor resolve.** The writer for
`.claude/shiploop/validation/ticket-<N>-<slug>.md` was inlined in `govern-bookkeep.sh`, whose only
callers are the dispatch loop and `npm run govern:budgets`. A ticket you validated by hand in an
interactive session, with a live deploy and captured output, left no durable git-tracked record at
all. The writer is now `scripts/govern/validation-record.sh`, a standalone entry point: the governor
resolve path and an interactive session are two callers of one writer, same path, same slug rule,
same never-clobber behaviour. Kill switch `GOVERN_VALIDATION_RECORD=0`.

**A sink-write failure can no longer cost you the resolve.** `govern-bookkeep.sh` runs under
`set -euo pipefail`, where a failing command substitution in an assignment aborts the script. Routing
the promotion through an external script therefore introduced a path where a bad argument would abort
bookkeeping before the `tickets.md` commit. The call now logs and swallows its own failure.

**`preflight-base-ci.sh` and `preflight-main.sh` are no longer dispatch-bound.** The first refuses to
start work on a base branch whose newest CI run is a completed failure; the second reconciles the meta
repo with `origin/main` and self-heals runtime artifacts a crashed run left dirty. Both were called
only from `run-loop.sh`. They now have npm entries, `doctor.sh` reports a red base, and `sync.sh` runs
the reconcile, halting with exit 2 only on genuine divergence.

**The statusline no longer presents stale governor numbers as current.** `statusline-segment.sh` and
`status.sh` read `governor/events.jsonl`, which only the dispatch path writes. When it is missing or
older than `GOVERN_EVENTS_STALE_DAYS` (default 7) they now render an explicit "no recent dispatch
activity" state.

### Added

**`/shiploop:validated <N>`, the interactive twin of the governor promotion.** You state the empirical
evidence you actually captured, ids and output and a PASS/FAIL verdict, and the write goes through the
same `validation-record.sh` the governor calls. The command is explicit that reading the source and
concluding it looks correct is not evidence. A workspace-local `/validated` ships alongside it.

**A Stop-hook nudge for unrecorded validations.** `ticket-sweep-reminder.sh` now points out a
validation ticket that was worked with no matching sink record. Advisory only, kill switch
`GOVERN_VALIDATION_NUDGE=0`.

### Known gaps

**Harness self-improvement is gone, not deferred.** `govern-improve.sh`,
`govern-improve-triage.sh` and `govern-self-apply.sh` built their prompts from `state.jsonl`,
`review.md`, `worker.jsonl` and `report.json`, artifacts that only ever existed inside a dispatch
run. With the loop retired they observe nothing, so they are deleted rather than left as dead
entry points. Making self-improvement session-reachable means designing a new input, which is a
contract change and is not in this release.

**The model-orchestration design is only half implemented.** This release ships its defect fixes and
retires the loop it assumed. The architecture it is named after is not built: there is no precision
grade recorded on a dispatch, so tier-follows-specification has nothing to read, nothing aggregates
`model_source` into a per-session view, and the advisor consult does not exist. `costUsd` is still
null on some rows, which is a data-availability bug in the CLI result event rather than a missing
mechanism. In-session `Agent` children remain unsupervised, which is the stated precondition for the
advisor. Tracked, with the spec's own errata, in the queue.

## 1.19.1 — 2026-09-08

### Fixed

**Nothing automatic edits `CLAUDE.md` any more.** Three separate mechanisms could rewrite an
operator's always-loaded rules file without asking, and all three had done it. A section sweep in
`govern-bookkeep.sh --enforce-budgets` took eight whole `##` sections by size, twice, in one
workspace: once to the appendix and once to nowhere at all, 32,157 chars down to 2,258. A per-entry
lesson cap evicted a whole section from a file that was 87% empty. And `claudemd-trim.sh` lane 1
auto-moved "dead citation" blocks before the budget check, so it fired regardless of size. Every one
of those paths now produces a proposal instead of an edit. A regression test pins it directly: an
over-budget `CLAUDE.md` run through the full automatic path comes out byte-identical.

**The dead-citation checker no longer reads live rules as dead.** It resolved a citation only against
the workspace root or a sub-repo root, so a script named by its bare basename, a partial path, a git
refspec like `origin/main`, or a `<placeholder>` segment all read as dead and took their rule with
them. Citations now fall back to a suffix match across the tree, refspecs and placeholders are
unprovable rather than dead, and a path under any `templates/` tree reads live (a hub-only-by-design
path such as `test/assert.sh` is absent from a workspace on purpose). An auto-remover must fail
toward keeping.

**Load-bearing blocks are never candidates.** A block under a heading matching
`anti-pattern|load-bearing|hard rule`, or whose own text says load-bearing, is classified `judgment`
and is never proposed. Those are the rules whose whole value is being resident.

### Added

**`/shiploop:compress`, the operator command that does the compressing.** Measure composition per
section first, classify every block as already-enforced, mechanically-triggerable or pure judgment,
sort by detectability rather than frequency (a rule that fires rarely but prevents a destroyed box is
valuable precisely because nobody recalls it), audit that a long form exists before cutting anything,
move text verbatim, then prove coverage before committing. Judgment rules stay resident by design.

**`templates/hooks/rules-on-touch.sh` delivers rule packs just in time.** A PreToolUse hook that
injects a rule pack when the surface it governs is touched, so a rule that only matters while editing
a shell script is not charged to every session that never opens one. Six packs: `shell`, `worklist`,
`git`, `pr`, `release`, `govern`. Advisory only, kill switch `GOVERN_RULES_ON_TOUCH=0`, capped at two
packs per call with skipped packs left unstamped so they fire later. It runs in delegates too, which
is where it is worth most: a subagent editing a sub-repo never loads the root `CLAUDE.md`.

### Changed

- Run-end reports `trim: CLAUDE.md <size>/<budget> chars, <N> compression candidate(s)` and names the
  command. `doctor.sh` points at the same place.
- Trim proposals carry a `Class:` field: `dead-citation`, `duplicate`, `jit-candidate` or `judgment`.
- `GOVERN_TRIM_DEAD` is retired along with its documentation references. Nothing auto-moves, so the
  kill switch had nothing left to switch.
- New CI job runs `templates/hooks/test-*.sh`, which the govern suite's glob would never have reached.

## 1.19.0 — 2026-09-08

### Added

**`logs/govern/<run>/driver-model` stamps the tier that actually dispatched a run.** Written
unconditionally beside the existing `shiploop-version` stamp, sourced from `govern::session_model`
and normalised by the new `govern::model_family`. Best effort, matching `govern::stamp_run_version`:
an undetectable session model writes nothing rather than a guess. Covered by the new
`test-driver-model-stamp.sh`.

### Changed

- README and `CONFIGURATION.md` rewritten around the landing page, with the configuration reference
  moved out of the README and the header assets refreshed.

### Fixed

- **`govern::stamp_run_version` aborted the caller when the run dir was unwritable.** A bare
  `[[ -n "$v" ]] && printf ... > file` is not a no-op under `set -e` when the write itself fails,
  even with a `return 0` two lines later, which contradicted the function's own "failures here are
  silent" comment. The write is now `|| true` guarded, matching `stamp_driver_model`. Regression
  case added for both stamps.

## 1.18.4 — 2026-09-05

### Fixed

**The ticket-route guard denied read-only work for naming a file.** `router-posture-guard.sh`
classified an `Agent` call as ticket-shaped with a blind scan: `#[0-9]+` OR `/ticket/i`, no word
boundaries, no notion of what the task was for. Two real denials from one session: a prompt that
quoted the actual filename `queue/tickets.md` while correcting a diagram, and a prompt whose entire
job was auditing the README's *terminology* around the word "ticket". Neither edited anything, and
the guard's own deny text says exactly that case should be exempt.

The guard is fragile against this project's own vocabulary specifically: `queue/tickets.md`,
`GOVERN_MAX_TICKETS`, `ticket-<N>` branches. Every identifier a careful session cites by name.

A deny now needs TWO signals. A ticket **reference** — the word "ticket" with boundaries that
exclude `/ . - _` on both sides, so a path, a filename, a branch prefix and a SHOUTING env var are
all cited identifiers rather than tickets — plus **dispatch intent**, a verb that means "go make
this ticket done" (resolve / fix / implement / land / work on / …). A read-only framing (audit,
investigate, explain, report back, terminology) with no write marker overrides both, which makes the
escape hatch the deny text already advertised actually real. Kill switch is unchanged:
`GOVERN_TICKET_ROUTE_GUARD=0`.

`test-ticket-route-guard.sh` gains four regression cases, one per false-positive shape.

## 1.18.3 — 2026-09-04

### Fixed

**The README Glossary claimed something about the docs that the docs did not do.** v1.18.1 shipped
the sentence "Every page pairs a term with its definition on first use" while four pages introduced
"worker" with no definition anywhere near it: `commands/flows.md`, `commands/setup.md`,
`commands/update.md` and `commands/statusline.md`, plus a README whose first mention was image alt
text ninety-five lines above the Glossary. A claim about the documentation, made inside the
documentation, that nothing verified.

The claim is now true rather than softened. Every page carries a clause-sized appositive on its first
prose mention, and the Glossary sentence is tightened to "first prose use", which is what it always
meant (alt text cannot carry a definition gracefully).

The appositive is deliberately lane-neutral: **"a trim, single-ticket session"**, never "headless
single-ticket session". A worker has one definition and two lanes, and the interactive lane is not
headless, so baking "headless" into the noun would contradict `.claude/agents/worker.md`.

**New tripwire so the claim cannot decay again.** `test-vocab-worker-pairing.sh` strips fenced code
blocks and HTML tags, finds each page's first prose mention of "worker", and fails if it lacks the
appositive. It also asserts the Glossary sentence still exists, so deleting the claim instead of
satisfying it cannot turn the test green over nothing, and carries a non-vacuity self-check. Verified
by removing a pairing and confirming the test fails with the offending line quoted.

## 1.18.2 — 2026-09-04

### Fixed

**The govern lane is documented as the fallback where agent definitions are unsupported.** Custom
subagent definitions are a Claude Code feature, so a fleet on an older CLI may not read
`.claude/agents/worker.md` at all and v1.18.1 said nothing about it. The seed appendix now states the
consequence that matters and is safe either way: `npm run govern -- <N>` spawns the same worker
through `spawn-worker.sh` and is gated on no agent-definition support whatsoever. Two things are
marked UNVERIFIED rather than guessed, because the official sub-agents documentation specifies
neither: the minimum CLI version that reads these files, and what an older CLI does when it finds one
(silently ignore, error, or fall back to a generic subagent).

**`marketplace.json` was a version behind through twelve green CI checks.** v1.18.1 bumped `VERSION`
and `plugin.json` while `marketplace.json` stayed at 1.18.0. The manifest job validates each file's
shape and never compares their versions, so nothing caught it. Repaired by hand before the merge;
the missing guard is tracked separately.

**`component_agents`' header comment still listed only lookup and investigator.** `worker.md` joined
that component in v1.18.1, so the one place a reader looks to learn what ships in `.claude/agents/`
omitted the definition the release was named after. Also records that the copy is a glob, so a new
definition needs no edit there.

## 1.18.1 — 2026-09-04

### Added

**The worker gets an interactive lane: `Agent(subagent_type: "worker")`.** New scaffolded agent
definition `.claude/agents/worker.md` (sonnet, tools mirroring `GOVERN_WORKER_TOOLS_DEFAULT`) so a
live driver session can dispatch one `## #N` ticket to the same worker the governor spawns headlessly,
instead of a generic subagent. It carries **no doctrine of its own**: it reads
`governor/worker-prompt.md`, the canonical file `spawn-worker.sh` already sends, and adds only the
interactive deltas (the ticket arrives in the task prompt rather than by `{{TICKET_BLOCK}}`
substitution, the worktree is self-service via `npm run worktree:new -- t<N>` because the `Agent`
tool's `isolation: "worktree"` cannot carry a meta-repo's nested sub-repo `.git` dirs, and the report
contract is unchanged). New govern-suite test `test-worker-agent-doctrine.sh` fails the build if the
agent definition and the canonical prompt ever fork, or if the frontmatter model/tools drift from
`spawn-worker.sh`.

**`verify-filter.sh` reaches the interactive driver lane, plus two shipped subagents.** `npm run vf --
<cmd>` now runs `scripts/govern/verify-filter.sh` from the workspace root (wired into scaffold.sh's
package.json write, the merge-tier component, and `config_drift_report`'s missing-scripts check), so a
driver session gets the same "a passing run emits nothing" treatment a worker already had.
`router-posture-guard.sh` gains a second advisory: an unwrapped test/build command (`npm test`,
`npm run build/test/check`, `pytest`, `go test`, `cargo test`, `vitest`, `jest`, `tsc`) gets a short
nudge toward `npm run vf --`, sharing the existing per-session cap and driver-only guard. Kill switch
`GOVERN_VF_NUDGE=0`. New `.claude/agents/{lookup,investigator}.md` (haiku single-fact lookup, sonnet
multi-file investigation) ship as a new `agents` component, installed on fresh scaffold and by
`/shiploop:update`.

### Changed

**Seed `CLAUDE.md` routes delegation by shape, as a table.** Ticket-shaped work goes to
`Agent(subagent_type: "worker")` one per ticket; a multi-ticket batch, a cron run or no open session
goes to `npm run govern -- <N...>`; heavy-but-not-ticket-shaped work stays a plain `Agent` sized by the
existing haiku/sonnet table; trivial stays inline; a worker that failed once is retried once at
`model: opus` and then reported. Stated alongside it as a hard rule: **the interactive lane ends at
PR-open plus report**: merge, the CI await and queue bookkeeping always go through govern, where
`npm run govern -- <N>` on an open PR adopts that PR instead of redoing the work, and a queue block is
never deleted before merge. `CLAUDE-APPENDIX.md` gains the "Two lanes, one worker" rationale.

**Ticket-shaped `Agent` calls without `subagent_type: "worker"` are denied at the decision point.**
`router-posture-guard.sh` gains a PreToolUse branch on the `Agent` tool: a prompt matching `#[0-9]+`
or `/ticket/i` that is not routed to a worker returns `permissionDecision: "deny"`, and the deny
message carries the exact call to paste plus the `npm run govern -- <N>` alternative. The PreToolUse
matcher widens from `Read|Bash` to `Read|Bash|Agent`, with an in-place jq migration so existing
installs pick it up on `/shiploop:update` rather than only on a fresh scaffold. Kill switch
`GOVERN_TICKET_ROUTE_GUARD=0`, default on. It never fires under `GOVERN_RUN` (the autonomous lane),
never inside a spawned worker sub-delegating, and never on a call that already names the worker type;
the deny sits ahead of the per-session warn cap, so it is never rate-limited away. New
`test-ticket-route-guard.sh` covers the deny path, the kill switch and both no-fire rails.

**One meaning for "worker", enforced by a lint.** The word had been doing two jobs: the trim
single-ticket session, and any `Agent`-tool child. A model told to "delegate to an `Agent` worker"
would spawn a generic subagent while believing it complied with the worker doctrine. The phrase is
now banned and `test-vocab-agent-worker.sh` fails on it across `commands/`, `templates/`, `README.md`
and `SKILL.md`. `commands/flows.md` says "subagents" for fan-out and dispatches a worker for
ticket-shaped surfaces. The README gains a Glossary pairing governor, driver, worker (one definition,
two lanes), scout, supervisor and subagent with their definitions, because "worker agent" is not
exclusively our term.

### Fixed

**The vocab lint no longer flags the path it is meant to protect.** Its first pattern,
`Agent.{0,3}workers?`, used `.`, which matches `/`, so it flagged the real path
`.claude/agents/worker.md` ("agent" + "s/" + "worker"). Narrowed to an explicit separator class,
`Agent('?s)?[ _-]{0,2}workers?`, which still catches "Agent worker", "Agent-worker",
"Agentworker", "Agent's worker" and the plurals, with a negative self-check beside the existing
positive one so neither direction can regress.

**`marketplace.json` and `seed-hashes.txt` no longer drift on a version bump.** `marketplace.json`
was left at the previous version while `VERSION` and `plugin.json` moved, and the manifest job
validates each file's shape without cross-checking their versions. `templates/lib/seed-hashes.txt`
went stale once the seed `CLAUDE.md` changed. Both corrected.

## 1.18.0 — 2026-09-04

### Added

**A session may never spawn above its own tier: every dispatched `--model` is clamped to
`max(opus, the spawning session's model)`.**

- `GOVERN_MODEL_CEILING` (default `1`, on) clamps the model chosen at every dispatch site: worker,
  scout, supervisor, self-improve, self-apply, and the sync porter. Opus is the FLOOR of the ceiling,
  so the cheap-floor/escalate-once rail is unchanged (a sonnet or haiku driver still buys opus on a
  classified failure). What is now impossible is a driver buying a tier above the one it is itself
  running at, and a session whose own model sits above opus is capped at that model rather than at
  the family top: a `claude-fable-5` session spawns `claude-fable-5`, never `claude-fable-5-1`.
- `govern::model_rank` is now version-aware. It canonicalises a bare alias or a full model id
  (`claude-opus-5`, `claude-opus-5[1m]`, `claude-haiku-4-5-20251001`) into a total order: family
  first (haiku < sonnet < opus < fable), then version within the family, with a two-digit sanity cap
  so a trailing build date can never be read as a point release. A bare alias sits on its family's
  floor when requested, and admits the whole family when it is the ceiling.
- `govern::session_model` resolves the spawning session from `GOVERN_SESSION_MODEL`, then
  `ANTHROPIC_MODEL`, then a bounded tail of the session transcript. No `jq` dependency, memoised per
  process, and it never fails a caller. An undetectable session yields the `opus` ceiling: the
  fail-safe direction, never the permissive one.
- A clamp that lowers a tier is never silent: it logs, appends a marker to the dispatch's
  `model_source`, and (in spawn-worker) emits a `worker_model_clamped` fleet event.


**`GOVERN_LESSON_EVICT` flips to on by default; a new `GOVERN_AUTO_BUDGETS` (default on) flushes the
context-budget ratchet once per dispatch instead of never.**

- `GOVERN_LESSON_EVICT` (forced eviction at budget, matching-`.evicts`-or-demote-to-appendix) now
  defaults to `1`. `GOVERN_LESSON_EVICT=0` restores the old always-insert-into-`CLAUDE.md` behaviour.
  Fixed a message contradiction along the way: the `GOVERN_LESSON_SINK=appendix` routing reason used
  to falsely claim appendix was the default sink; `claude-md` is, and always was.
- `run-loop.sh` now calls `govern-bookkeep.sh --enforce-budgets` once at the end of every dispatch,
  after every worker is reaped, never per-ticket (a per-driver cadence divided across an N-way
  `--parallel` fan-out would overfire ~N×). A "still over budget" alarm from that pass (exit 3) is
  logged but never changes the dispatch's own exit status. Kill switch: `GOVERN_AUTO_BUDGETS=0`.

**Worker and porter spawns now set `GOVERN_RUN=1`; the Stop-hook queue-reconcile reminder now exempts
a dispatch worker.**

- `spawn-worker.sh` adds `GOVERN_RUN=1` to the env prefix it already spawns every worker under. The
  `pre-push` guard's branch-name enforcement under `GOVERN_RUN=1` was previously live only for
  `sync-port.sh`'s porter spawn; it now covers the worker path too, closing a gap where a worker
  could in principle push an arbitrary branch name.
- `ticket-sweep-reminder.sh` (the Stop hook that nudges a session to reconcile `queue/tickets.md`)
  now exits immediately under `GOVERN_RUN=1`. A dispatch worker inherits the workspace's git-tracked
  `.claude/settings.json`, so this hook used to fire inside worker sessions too and block them with
  an order to edit `tickets.md`, directly contradicting the worker prompt's "do NOT edit
  `queue/tickets.md`".

**Evidence-based, reversible, two-lane CLAUDE.md trimming (`claudemd-trim.sh`) replaces blind
size-based eviction in `govern-bookkeep.sh --enforce-budgets`.** Design adapted from cleanmyclaude's
rule_trim/rule_drift/rule_verdicts. The unit of removal is a markdown block (heading, bullet with its
continuation lines, paragraph, whole fenced code block), never a char truncation or a raw line; trim
candidates come from evidence, not size or age; every removal is a reversible move into
`CLAUDE-APPENDIX.md`, never a delete; and only mechanical proof may auto-apply, suspicion goes to a
human. Zero model calls.

- Lane 1 (auto, kill switch `GOVERN_TRIM_DEAD=0`): moves a block only when EVERY backticked repo
  path it cites is absent from the workspace root and every sub-repo in `scripts/lib/workspace.sh`,
  and every cited `GOVERN_*`/`SHIPLOOP_*`/`WSP_*` knob appears nowhere under `scripts/` or
  `templates/`; plus exact-duplicate blocks (same content hash, first copy kept). Headings and the
  file's first block are never auto-moved. Each move lands in the appendix under a dated heading
  with a one-line provenance note.
- Lane 2 (propose): when the file still exceeds `SHIPLOOP_CLAUDEMD_MAX_CHARS` (default 14000) after
  lane 1, candidates are written to `governor/claudemd-trim-proposals.md`, ranked largest first,
  each with its content hash, byte size and an evidence line. CLAUDE.md is never edited by this lane.
- Operator commands: `claudemd-trim.sh --apply <hash>` moves exactly the addressed block (refused
  when the hash matches zero or several current blocks); `--still-true <hash>` records a verdict in
  `governor/claudemd-verdicts.json` keyed by the block's content hash, so the verdict dies exactly
  when the text it covered changes and the proposal revives; `--dry-run` previews both lanes. A
  missing, corrupt or partial verdicts file always reads as NOT stamped. No tool bookkeeping is ever
  written into CLAUDE.md itself.
- `govern-bookkeep.sh --enforce-budgets` now calls the trim instead of demoting the largest sections
  until the number fits; the lesson char cap, the learnings TTL and the budget alarm (exit 3) are
  unchanged. `doctor` additionally reports how many trim proposals are pending. New npm script:
  `govern:trim`.

**Dispatch-time overlap nudge, zero model calls.** Named dispatch already batches overlap WITHIN the
set you name (locality batching), but had no visibility into a ticket you did NOT name. Measured: 81%
of dispatched tickets touched files an earlier ticket touched, and 45% of overlapping pairs were both
already queued at dispatch time, batchable if the operator had known.

- After a named set's own target paths are known (the scout's measured `targetPaths`, or a measured
  `**Files:**` field, or as a last resort backticked paths in the ticket's own body), `run-loop.sh`
  scans every OTHER open `## #N` ticket's body for path-like tokens (anything containing `/` or
  ending `.sh`/`.md`/`.ts`/`.js`/`.go`/`.py`/`.json`; `file:line` counts as its file) and prints up
  to 5 non-blocking `[overlap]` (exact shared file) or `[overlap-dir]` (weaker: shared directory
  prefix, depth 2+) lines naming the batch command to re-run with both tickets.
- Never blocks, never changes `DISPATCH_GROUPS`, never touches the queue. Excludes tickets already in
  the current named set, a ticket with nothing extractable, and a ticket a live driver already holds
  the per-ticket claim lock on. Emits one `overlap_nudge` fleet event per line when `GOVERN_EVENTS=1`.
- Kill switch `GOVERN_OVERLAP_NUDGE=0` (default on, log line only).

**The autonomous backlog sweep is gone. Naming the tickets you want is now the only way to dispatch.**

Both fleets that ran the sweep had already abandoned it. One workspace's `governor/ticket-history.jsonl`
spans 2026-06-11 to 2026-08-11 (861 entries over 302 tickets) and then stops, while ~300 further tickets
were filed and 67 resolved by hand over the following three weeks. The other's last dispatch was Aug 3.
The reason is the same in both: a sweep spends on QUEUE-ORDER priorities, and the operator has OPERATOR
priorities. Queue order is not a work order.

The worker was never the waste, so nothing about it changed: every CLI-stripping flag, budget, watchdog,
worktree resume, scout warm start and report contract in `spawn-worker.sh` is exactly as shipped.

- `run-loop.sh` REQUIRES one or more ticket numbers. A bare invocation prints usage and exits 2 (not 0
  with an empty run, which in a script or a cron line reads as success). Backlog auto-selection and the
  grind-until-empty outer loop are deleted.
- `select-ticket.sh` no longer picks from the backlog. New contract:
  `select-ticket.sh <exclude-csv> <candidate-csv>` filters and severity-orders a NAMED set and prints one
  ticket per line. The ticket-body parser that named dispatch needs is unchanged; the backlog-ordering
  mode (including `GOVERN_PRODUCT_FIRST`) is gone.
- **The periodic supervisor is deleted.** `GOVERN_SUPERVISOR_EVERY` and `GOVERN_SUPERVISOR_FLUSH` no
  longer exist and `run-loop.sh` never invokes `govern-supervise.sh`. The supervisor survives as a manual
  audit: `<pm> run govern:audit`. Zero model spend unless you ask for it.
- The externalization lane no longer runs at every run-start. `externalize-low-tickets.sh` is unchanged
  and now runs deliberately: `<pm> run govern:externalize`.
- Deleted env flags: `GOVERN_SUPERVISOR_EVERY`, `GOVERN_SUPERVISOR_FLUSH`, `GOVERN_PRODUCT_FIRST`,
  `GOVERN_SELFREF_MAX_PER_RUN`, `GOVERN_IMPROVE_PER_RUN`.


**`govern-bookkeep.sh --enforce-budgets` runs the context ratchet OUTSIDE a dispatch**, wired to
`<pm> run govern:budgets`. The lesson char cap and the CLAUDE.md total budget used to run only inside a
per-ticket bookkeep, which coupled context hygiene to dispatch volume: stop dispatching and the file grows
unchecked. Measured 2026-09-03, one fleet's root `CLAUDE.md` sat at 24,366 chars against a 14,000 budget,
74% over and re-sent on every turn of ~395 interactive sessions, purely because no bookkeep had run since
August. Budgets are a property of the files, not of the run.

Nothing is ever deleted: every demotion moves the full text into `CLAUDE-APPENDIX.md`, the preamble above
the first `## ` heading is never touched, `--dry` reports without writing, and a workspace with no
`CLAUDE-APPENDIX.md` is refused (exit 3) rather than trimmed. Opt-in learnings TTL
(`SHIPLOOP_LEARNINGS_TTL=1`) archives out-of-window entries the same way.

`doctor` now FAILS (not warns) when root `CLAUDE.md` is over `SHIPLOOP_CLAUDEMD_MAX_CHARS`, and names the
command that fixes it.

**New npm keys**, added to fresh scaffolds and back-filled into existing workspaces by
`/shiploop:update`: `govern:audit`, `govern:budgets`, `govern:externalize`.


**Fleet visibility — the governor's live state, on four surfaces.** Governor workers are detached
`claude -p` processes whose pid lives only in a bash array inside `run-loop.sh`; structured state was
written only at completion, so while a run was in flight *nothing on disk said "running"* and no
surface could show it. (Claude's own subagent panel is not an option: it renders Task-tool children
of the session, and cannot be injected into from outside.)

One append-only event log is now the single source of truth, and everything folds it.

- **`GOVERN_EVENTS` (default `0`, off)** — `scripts/govern/lib/events.sh` adds `govern::event`, which
  appends one JSON object per line to `governor/events.jsonl`. Types: `run_started`,
  `driver_spawned`, `worker_spawned`, `worker_escalated`, `worker_done`, `ticket_parked`,
  `driver_reaped`, `run_done`. Always-on fields are `ts`, `run_id` (the TokenJam run id, so events
  join against the OTel attributes workers are already tagged with), and `type`. **The emitter can
  never abort a run** — the whole body is a guarded group with an explicit `return 0`, so an
  unwritable log, a full disk, or a malformed key is swallowed silently under `set -euo pipefail`.
  Nothing about a run changes at `0`, and existing installs are unaffected until they opt in.

- **`npm run govern:status`** (`scripts/govern/status.sh`) — one-shot reader, text by default,
  `--json` for machines. Folds the log **last-event-wins per (run_id, ticket)**, which is what makes
  a retry (spawn → done → spawn) read as active where a spawned-minus-done count would not. Verifies
  every claimed-live worker with `kill -0` and reaps the phantoms a killed driver leaves behind,
  appending a synthetic `status:"stale"` row so the log self-heals. No jq dependency, no model call,
  no lock — runnable from inside a Claude session, from CI, or over SSH. `--no-reap` and `--all-runs`
  included.

- **Plugin monitor** (`monitors/monitors.json` + `tools/fleet-monitor.sh`) — the in-session channel.
  Every stdout line becomes a notification in the driver's context, which is the resource shiploop
  exists to conserve, so it emits **state transitions only** (never a raw tail), dedupes repeated
  states, caps itself at `GOVERN_MONITOR_MAX_PER_MIN` (6) lines a minute with the overflow collapsed
  into one line, attaches at the *end* of the log so history is never replayed, and prints absolutely
  nothing when there is no event log — which is nearly every session. `GOVERN_MONITOR=0` disables it.

- **`/shiploop:statusline`** + `scripts/govern/statusline-{segment,chain,install}.sh` — an opt-in
  statusline segment (`⚙ 4/6 · #94 opus 22m`), silent when no fleet is running. **It chains, it does
  not replace.** `statusLine.command` is a single string, so an installer that writes its own value
  destroys a user's ccusage or custom HUD; instead the installer records the *entire* previous
  `statusLine` object verbatim to `~/.claude/shiploop-statusline.json`, wraps it (stdin is read once
  and replayed to the original, whose output comes first), and uninstall restores the recording byte
  for byte — including removing the key entirely when there was none. It refuses to re-record over an
  existing recording, and refuses to touch a malformed `settings.json`. `refreshInterval` defaults to
  5s (yours wins if you had one); without it the elapsed time freezes while the session is idle.
  Never installed by `scaffold.sh`, `/shiploop:setup`, or `/shiploop:update`.

- Five new tests (`test-events-emitter`, `test-events-status`, `test-events-statusline`,
  `test-events-runloop`, `test-events-monitor`), covering the never-abort contract, the fold, stale
  reaping, the monitor's rate limit and silence, and the statusline chain/restore. `test-events-monitor`
  is hub-context (the monitor ships with the plugin, not into a workspace) and is registered in
  `tools/hub-context-tests.txt`. `GOVERN_EVENTS=0` is exported from `test/assert.sh` for the whole
  suite, per the standing dispatch-path-mechanism rule.

### Changed

**CI shards the govern suite across 8 runners: the workflow's critical path drops from 267s to 47s
(5.7x), with no test removed.**

- `scaffold-and-test` is now an 8-way matrix (`fail-fast: false`). Every test is self-contained in
  its own `mktemp` workspace, so the suite is embarrassingly parallel.
- Shard packing is cost-aware. Timing a full green run (158 tests) shows the cost is concentrated
  rather than spread: the 25 slowest tests are 66% of the runtime and the 71 fastest are 4.9%
  combined. Round-robin over an alphabetical list therefore packs badly, so CI orders the expensive
  tests first using the new `tools/slow-tests-first.txt` hint. Measured on this workflow: 8 shards
  land between 24s and 47s, against 267s for the old single sequential job.
- That hint file cannot affect coverage. CI builds the order as "listed tests that still exist,
  then every remaining test file alphabetically", and then asserts the built order covers every
  test file exactly once before running anything. A stale entry is skipped, a new test lands in the
  tail, and a missing hint file degrades to plain alphabetical order.
- `jq` and `shellcheck` ship on the `ubuntu-latest` image, so the three `apt-get install` steps
  (each carrying an `apt-get update`) are now guarded on `command -v` and normally do no work. They
  are guarded rather than deleted so the workflow survives a future runner-image change.

### Fixed

**Named dispatch was the unprotected path.** Every gate the loop had was skipped the moment a ticket was
named, on the theory that the operator chose deliberately. But naming a ticket does not land its
dependency, un-red the base branch, or undo a fix another fleet already shipped. All of these now run on
every named dispatch: the per-ticket claim lock, the cross-driver re-verify (#108), the `Depends on:` gate
(#119, previously ignored outright on a named set), the staleness gate, the upstream-drift hub pregate,
the failure-streak breaker (#60), and the run-start `preflight-main` + `preflight-base-ci`.

**A named set fanned out ungrouped, putting two workers on one file.** Verified 2026-07-25:
`run-loop.sh 24 25 26 --parallel` spawned three drivers even at `GOVERN_BATCH_MAX=3`. The named set is now
partitioned into LOCALITY GROUPS by measured file overlap (dependency-related tickets kept apart) before
anything is dispatched, and `--parallel` spawns one full driver per GROUP, so the fleet is sized in groups
rather than tickets and every gate still fires inside each child. Naming EXACTLY ONE ticket is the
carve-out: sequential and unbatched, whatever the knobs say.

**Run-end blocks fired once per driver instead of once per dispatch.** The pending-escalations emit, the
health ROI line, the sync-port trigger, the self-improvement review, the orphan reap and the
validations-pending adopt are all whole-dispatch passes over shared state; firing them per child made an
N-way run file N near-identical tickets over N slices of the same run. They now run once, in the
orchestrator, after reaping; children skip them via the internal `--orchestrated` flag.

**A group array named `GROUPS` dispatched the operator's unix group ids as ticket numbers.** `GROUPS` is a
bash special variable and assignments to it are silently ignored. Caught in test, not in production. The
array is `DISPATCH_GROUPS`.


**Parallel worktrees could exhaust a machine's RAM, and finished worktrees were never reclaimed.**
Two independent leaks, both surfacing as "my laptop is unusable and my disk is full" rather than as
any test failure.

- **Concurrent dependency installs had no global cap.** A project bootstrap hook installs deps for
  several sub-repos at once and backgrounds each one; the obvious throttle, a `wait` at the end of
  the bootstrap, is per-worktree and cannot see another worktree's installs. Under
  `GOVERN_PARALLEL_DEFAULT` tickets in flight the real ceiling was (tickets x repos x ~1 GB per
  install). Measured on a 24 GB laptop: 13 concurrent installs, ~14 GB resident, 3.7 GB swap,
  unusable for minutes. Neither layer was individually wrong — the governor's concurrency knob
  reasons about API spend, the bootstrap's `&` reasons about one worktree, and nothing anywhere was
  denominated in machine memory.

  New `scripts/lib/install-semaphore.sh`: a cross-process, package-manager-agnostic cap (`mkdir`
  atomic, works on stock bash 3.2). Default 4 via `WORKTREE_INSTALL_PARALLEL`. A slot orphaned by a
  killed install is reclaimed by pid liveness; a slot wait degrades to running uncapped and loud
  after `WORKTREE_INSTALL_WAIT_TIMEOUT` rather than deadlocking every session on the machine.
  `worktree/new.sh` documents the seam so a project bootstrap opts in with two lines.

  Note for anyone measuring this: `ps` RSS does not show the spike — it reported a 364 MB maximum
  while the OS process monitor showed 1.18 GB for the same processes, because RSS excludes
  compressed and swapped pages.

- **New `<pm> run worktree:reap`** reclaims disk from worktrees nothing needs. Worktrees accumulate
  from two directions: `run-loop.sh` preserves parked/failed tickets' worktrees on purpose and never
  ages them out, and hand-made worktrees have no cleanup path at all. Measured: 26 GB across 12
  worktrees.

  Dry-run by default. A worktree is reaped only when it is idle AND clean AND merged across every
  repo *including the meta worktree root*, and any check that cannot be answered blocks the reap.
  That last part is load-bearing: of four worktrees with zero commits off `origin/main`, one had a
  live session working in it and another had uncommitted files — deleting on the merge check alone
  would have destroyed both. `--strip` drops regenerable build output from kept-but-idle worktrees
  instead of removing them.

## 1.17.2 — 2026-08-03

### Fixed

Documentation drift: six places where a shipped doc described a command, env-var default, or
slash command that the code stopped honouring some releases ago. No behavior changes — but four
of the six ship into every scaffolded workspace, and two of those land in an always-loaded
`CLAUDE.md`, so a model paid for the wrong fact on every turn.

- **The seed `CLAUDE.md` advertised `npm run status`, which no longer exists.** `scripts/status.sh`
  was deleted in v1.15.0's install-footprint cut; the Commands line was never updated. A freshly
  scaffolded workspace therefore told its own model to run a script the same version had removed.
  The line also omitted `sync` and `tail`, which *are* shipped — wrong in both directions. Note
  that `component_package_json` never overwrites an existing `package.json`, so workspaces
  scaffolded before the cut still carry a working `status` entry locally and never tripped over
  this; only new scaffolds did.

- **`GOVERN_BATCH_MAX` was documented as `default 1 = off` in two places.** The real default has
  been `2` since batching was re-keyed onto measured file overlap (`run-loop.sh:185`). `README.md`
  had it right, `SKILL.md` and `templates/governor/README.md` did not — a genuine cross-doc
  contradiction about whether a token-spend mechanism is on or off by default. A stale comment in
  `run-loop.sh` itself claimed batching only fires "when the operator raised it above 1", which
  described pre-re-key behavior. All four now agree: default `2`, `1` disables.

- **`GOVERN_RUN_MAX_WORKERS` does not exist.** `templates/governor/README.md` cited it as the
  run-level ceiling that low-friction triggers make more necessary. No shipped script reads it.
  The knob that actually bounds a run's ticket count is `GOVERN_MAX_TICKETS`.

- **Three references to commands retired in v1.15.0.** `CONTRIBUTING.md` listed `govern` among
  `commands/*.md` (there is no `govern.md`; the trigger was cut deliberately, the loop was not),
  the seed appendix pointed at `/govern`, and both the seed `CLAUDE.md` and the shipped
  `flows` command pointed at `/resolve` — purged in v1.15.0 for zero measured invocations.

- **Command tables under-documented the shipped script set.** `SKILL.md` and the seed appendix
  each omitted several scripts the scaffolder really does emit (`sync`, `tail`, bare `worktree`,
  `worktree:exec`, `govern:health`, `govern:dry-run`, `govern:validations`). Both tables now match
  `component_package_json` exactly.

Because seed upgrades are gated on byte-identity, an already-scaffolded workspace whose seed files
are untouched will pick these up on the next `/shiploop:update`; one that edited them keeps its
local copy and should re-check the two lines by hand.

## 1.17.1 — 2026-08-03

### Fixed

- **v1.17.0's new knobs never reached any workspace.** They were registered in `config-check.sh` —
  which only *reports* what is set — but not in `templates/lib/workspace.sh`, which is the file
  `/shiploop:update` actually distributes. `workspace-sh-merge` appends knobs the hub template
  declares; the hub declared none of them, so it had nothing to append. Every fleet that updated to
  v1.17.0 got the five new scripts and **no way to discover a single lever they expose**.

  The sharp edge was `GOVERN_WORKER_ESCALATION_MODEL`. Undeclared, it fell back to the script default
  `opus` — while `templates/lib/workspace.sh` still pinned `GOVERN_WORKER_MODEL=opus` from before the
  split. Floor and ceiling both resolved to opus, which **re-collapses the two knobs v1.17.0 exists to
  separate and makes escalation a same-tier re-bet.** That is precisely the failure the split was
  built to prevent, shipped by the release that built it. It hit new scaffolds too, not just
  upgrades, because the template carried the pin.

  Now declared with their rationale: the floor (`sonnet`) and ceiling (`opus`) as an explicitly-paired
  comment block that says keeping them different is the point, plus `GOVERN_DETERMINISTIC`,
  `GOVERN_STALENESS_GATE`, `GOVERN_STALENESS_RUN_TESTS`, `GOVERN_EARLY_ABORT`, `GOVERN_INDEX`,
  `GOVERN_VERIFY_FILTER`, `GOVERN_RUN_MAX_TOKENS`, `GOVERN_SELFREF_MAX_PER_RUN` and
  `GOVERN_PRODUCT_FIRST`. Every default is unchanged, so this alters no behaviour on its own.

  **Existing fleets need one manual edit.** `workspace-sh-merge` is append-only by design
  (`scaffold.sh:727` skips any variable already present), so an upgrading workspace that already pins
  `GOVERN_WORKER_MODEL` keeps its own value — `/shiploop:update` will append the new ceiling but
  cannot lower your floor. If yours reads `opus`, change it to `sonnet` yourself or you are still
  running floor == ceiling. Fresh scaffolds get the correct pair with no action.

## 1.17.0 — 2026-08-03

This release changes how a worker's tier is chosen, handles mechanical changes without a model, and
puts a ceiling on the one file that was allowed to grow forever.

All measurements below are first-party, taken 2026-08-03 from `governor/ticket-history.jsonl`, the five
cached `scout.json` verdicts, and 12 real `worker.jsonl` transcripts (2,617 assistant turns).

### Removed

- **The `/govern` and `/shiploop:govern` commands are gone. The loop is not.** Dispatch is now plain
  language onto the same substrate — `"work on 42 51 63"`, `"work on all the tickets on queue"`,
  `"work through the queue while I'm out"`. These differ only in selection and count, so a later
  session still reaps workers an earlier one launched. Detached workers, claim locks, verdict files,
  resumable worktrees and reaping — the only things that survive a closed laptop — are untouched. The
  command's doctrine moved into `SKILL.md`; the retired workspace-local twin is listed in
  `templates/lib/purge.txt`, so `/shiploop:update` removes it from existing fleets.

  Lowering trigger friction *raises* the need for a ceiling: a slash command was a deliberate act, a
  sentence is not. See `GOVERN_RUN_MAX_TOKENS` below.

- **The scout no longer decides a tier.** `scout::score()`, the HARD gate, the scoring table, and the
  `--verdict` / `--score` modes are deleted. Its gate was a disjunction, so one disqualifier won
  outright and `testsCover==false` alone forced opus, a rubber stamp. **4 of the 5 verdicts it ever
  cached were `opus/high`.** Three tickets it sized `opus` were run at sonnet and resolved on
  attempt 1.

  The scout stays, as a **surveyor**: it still greps real code and now emits verified `targetPaths`
  (`--paths`) plus a `deterministic` patch field (`--deterministic`). Net less code.

### Changed

- **Tier floor split from escalation ceiling — sonnet-first.** `GOVERN_WORKER_MODEL` is now `sonnet`
  (the first-attempt floor) and the new `GOVERN_WORKER_ESCALATION_MODEL` is `opus` (the retry
  ceiling). These were one variable, so lowering it alone would have silently made a failed sonnet
  attempt "escalate" to sonnet — disabling the rail that makes sonnet-first safe.

  A worker out of its depth dies early, so a first attempt at the floor tier that fails is caught
  quickly. Absence of evidence now routes **down**; escalation is the only way up. `GOVERN_SYNC_PORTER_MODEL` is pinned to `opus` rather than
  inheriting the worker floor.

- **Escalation now provably fires at most once per ticket.** It previously held only by accident: the
  cap was on consecutive *runs*, not on escalations, and nothing recorded "already escalated".
  `GOVERN_RESOLVE_CONFLICT` could buy the ceiling tier a second time inside one run under a single
  failure count. It is now pinned to class `ci` (tier unchanged, as `GOVERN_FIX_CI` already was), and
  a `.governor-escalated` stamp lives in the preserved worktree — the same artifact whose existence is
  the retry signal, so the two cannot rot apart. Kill switch `GOVERN_ESCALATE_ONCE=0`.

- **Batching re-keyed onto measured file overlap.** `govern::ticket_locality` is replaced by
  `govern::ticket_paths` + `govern::paths_overlap`. The old key parsed the `Where:` **prose** line for
  a leaf directory name — prose written before anything was measured, the same failure that retired
  the `Model:`/`Effort:` fields — and leaf names collapse a backlog into a couple of buckets, making
  grouping arbitrary. Arbitrary grouping is the losing side of the trade: no discovery shared, full
  accumulation paid, and accumulation is superlinear. Now a candidate joins a group only if it shares
  an **exact file path** with the group's seed, and **no measurement means no batch**. Only with that
  fixed did `GOVERN_BATCH_MAX` rise from `1` to `2`; raising the cap first would have made it worse.

- **The worker prompt is compressed.** It is injected on every turn of a worker session. It had never
  been compressed because three tests pinned its exact prose; those now assert structure and machine
  contract (marker counts, JSON keys their consumers actually read) instead, so the prompt can be
  edited again without re-breaking them.

### Added

- **Zero-model resolution (`deterministic-apply.sh`).** Some changes need no model at all. When the
  scout can name a fully mechanical change (flip a default, add a key, bump a version, delete a
  stale line, apply a known rename), the patch applies, the suite runs, the PR opens, and no worker
  is spawned. It rides on the scout's existing call and adds no model call of its own. Aggressively
  conservative: any ambiguity falls through to a normal worker. Reports carry `"zeroModel": true`. `GOVERN_DETERMINISTIC=1` to enable.

- **A persistent, deterministic codebase index (`codebase-index.sh`).** file→symbols, test→files
  covered, module→dependents, built from git/grep/ctags and rebuilt after each resolved ticket.
  Exploration is the dominant cost of a resolved ticket and every worker paid it cold: `Read` is 7.7%
  of a worker's tool calls but **31% of returned bytes, at 6,145 B/call**. Never model-generated — that
  would be a recurring bill *and* would rot.

- **A staleness gate (`staleness-gate.sh`).** The queue is partly machine-generated, so it accumulates
  duplicates and already-fixed entries; discovering that cost a **full worker**. Bash only, fail-open —
  only positive evidence (every named path gone, or the named failing test now passing) skips a ticket.
  `GOVERN_STALENESS_GATE=1`. Executing a test command read out of the queue is a **separate** opt-in
  (`GOVERN_STALENESS_RUN_TESTS=1`), because the queue is machine-written and a stat() is not a `bash -c`.

- **Early abort + warm escalation.** A doomed worker burned nearly its whole budget before failing. A
  third watchdog reads the live JSONL for deterministic pathologies — no file edits in N turns, the
  same command repeated M times, a rising tool-error rate — and kills at ~turn 30 instead of 218.
  Because retries are **cold** (no `--resume`; a retry is a fresh `-p` in the preserved worktree), the
  dying worker now writes a structured *ruled out / stopped at / would try next* handoff block that the
  escalated attempt starts from. `GOVERN_EARLY_ABORT=1`.

- **Verification output filtered to failures (`verify-filter.sh`).** `Bash` returns 64.6% of a worker's
  tool bytes and a worker is an edit→test→edit loop; a passing run's output carries near-zero
  information and is re-read every later turn. A green suite becomes one line; failures print in full;
  the exit code passes through. This *prevents* bytes entering rather than truncating them after —
  capping tool results was explicitly rejected, since the size distribution has no upper tail.

- **The failing CI log is handed to the CI-fix retry (`ci-log.sh`).** Workers verify on macOS while CI
  runs Linux. `GOVERN_FIX_CI` was read in exactly one place — to pin the retry class — so the
  redispatched worker got a byte-identical prompt and rediscovered the failure at full price with the
  answer sitting in a log file. `gh` only, fail-open, bounded excerpt.

- **Allocation gates.** `GOVERN_SELFREF_MAX_PER_RUN` caps how many harness-about-harness tickets one
  run may dispatch, and `GOVERN_PRODUCT_FIRST=1` sorts product work ahead of it. The loop files
  tickets about itself, pays full worker price, and files more; `CLAUDE.md` stated the principle —
  *gate dispatch cost, never discovery* — but nothing enforced it. Discovery, filing and triage are
  untouched; only dispatch is capped.

- **A run-level spend ceiling.** `GOVERN_RUN_MAX_TOKENS` stops a run cleanly before dispatching another
  ticket. The governor had per-attempt telemetry and per-attempt bounds but no brake on the run.

- **The context ratchet has a ceiling (§6).** Promotion into always-on context was automatic; removal
  required a human noticing. There was no admission test, no eviction, and no expiry. Now:
  `CLAUDE-APPENDIX.md` is the **default** sink and the always-on slot is opt-in
  (`GOVERN_LESSON_SINK=appendix`); claiming it requires an explicit frequency **and** reversibility
  argument, because the bar is frequency × severity, never frequency alone; at budget a promotion must
  **name the entry it displaces** (`GOVERN_LESSON_EVICT=1`), which turns *"is this useful?"* (always
  yes → ratchet) into *"is this more useful than the weakest incumbent?"* (a comparison → steady
  state); and a ladder check prefers make-it-impossible > make-it-caught > make-it-retrievable >
  make-it-always-on.

  In `learnings-digest.sh`, entries past `SHIPLOOP_LEARNINGS_TTL_DAYS` (14) degrade to a **title-only**
  line rather than being deleted — deleting a still-true measurement just makes a future session
  re-derive it. A structure lint (`SHIPLOOP_LEARNINGS_LINT=1`) reports a heading with no body or a body
  with no heading, and is silent when healthy: a real orphaned heading had been injected at every
  SessionStart, unnoticed, since it was created.

### Notes

- Every new mechanism is **deterministic** — the whole release adds no new `claude` invocation to any
  path. `deterministic-apply.sh` rides on a field added to the scout's existing call.
- Every new knob defaults to today's behaviour, so upgrading changes nothing until each is enabled
  deliberately. The two exceptions are stated above and are the point of the release: the worker tier
  floor (`opus` → `sonnet`, with the escalation rail behind it) and `GOVERN_BATCH_MAX` (`1` → `2`,
  gated by measured overlap).
- This release also carries **v1.16.0's relicense from MIT to Apache 2.0**, which was committed but
  never tagged or published. See the 1.16.0 entry below for its terms; releases up to and including
  v1.15.1 remain under MIT.

## 1.16.0 — 2026-08-03

### Changed

- **Relicensed from MIT to the Apache License 2.0.** The project is still permissively licensed and
  commercial use is still permitted — Apache 2.0 grants the same freedoms MIT did. What it adds is an
  express patent grant (§3, with reciprocal termination if a user sues a contributor for patent
  infringement over the work), a trademark reservation (§6, so a fork cannot keep calling itself
  shiploop), a requirement that modified files carry a change notice (§4b), and NOTICE-file
  propagation into derivatives (§4d). A `NOTICE` file now ships alongside `LICENSE`.

  MIT left the patent question unanswered — an implied license is arguable but untested — and its only
  condition was retaining the copyright line. For a plugin distributed through a marketplace, where
  fork-and-rebrand is the realistic failure mode, the attribution and trademark terms are the practical
  gain; the patent grant is the legal one. The one real cost is GPLv2 incompatibility: Apache's patent
  and indemnity terms count as additional restrictions under GPLv2, so shiploop can no longer be
  combined into a GPLv2-only project. Nothing here links against GPLv2 code.

  **Releases up to and including v1.15.1 remain under MIT** and stay available under those terms —
  relicensing binds future releases only. Sole authorship meant no contributor consent was required.

## 1.15.1 — 2026-08-03

### Fixed

- **`/shiploop:update` now converges an existing workspace's CONFIG, not just its mechanism scripts.**
  The bump loop only ever touched the six byte-comparable components, so anything the hub shipped
  outside them reached brand-new installs only. Measured across five installed workspaces (stamped
  1.2.1 → 1.14.0 against hub 1.15.0): every one was missing at least one npm entrypoint, and a full
  successful `/update` left them missing — `govern:validations` had been unreachable since it shipped.

  New merge-tier components, all additive and idempotent (a second run is a byte-level no-op):
  `package-json-merge` adds absent harness scripts without overwriting, removing, or reordering the
  operator's; `workspace-sh-merge` appends `GOVERN_*` knobs added since the workspace was scaffolded,
  each with its doc comment, never touching an existing value (this is what made `GOVERN_PARALLEL_DEFAULT`
  unreachable, so upgrading fleets silently kept running serial); `settings-merge` now also **repairs**
  a harness hook whose command or timeout drifted from canonical, where before marker-presence alone
  counted as "installed" and a stale invocation ran forever. `readme` and `gitignore` joined the loop,
  and both now read the real PM + sub-repo list out of `workspace.sh` instead of rendering defaults.
  `--component config-merge` runs the set; `--diff-only` reports config drift without counting it as
  drift (a customized file is a permanent, correct difference and must not gate the version stamp).

- **Seed improvements reach workspaces that never edited the seed.** `component_seeds` was
  fill-if-absent, so the 1.14.0 `CLAUDE.md` trim benefited new installs only. It now upgrades a seed
  whose sha256 appears in the new `templates/lib/seed-hashes.txt` — proof the file was never touched,
  which is the only condition under which replacing it is lossless. Anything else is left untouched and
  silent: byte-identity is the entire safety argument, with no diff, merge, or heuristic. One live
  workspace's `CLAUDE.md` had grown to 47 KB of promoted lessons; overwriting that to save bytes would
  be catastrophic, and the guard is what prevents it.

- **`doctor.sh` names the command that fixes staleness.** The BEHIND warning pointed at
  `bash $HUB/scaffold.sh --workspace-dir . --component <name>` — an unresolved variable and a literal
  `<name>` to guess. It now says `/shiploop:update`.

### Added

- `tools/check-manifests.sh` + CI job `check-manifests` — fails a PR that deletes a template without
  registering its installed path in `purge.txt` (the channel that makes deletions propagate), or that
  changes a seed without regenerating `seed-hashes.txt`.
- `tools/gen-seed-hashes.sh` — regenerates the seed hash manifest from git history.
- CI job `hub-context-tests`. Five update-channel tests resolve the hub as `$DIR/../../..` and exit 77
  when that is not a hub checkout — which is exactly what `scaffold-and-test` gives them, so all five
  had been skipping in CI and the machinery behind `/update` was ungated while appearing gated. They
  now run from the checkout, and a skip there is a hard failure.
- `templates/govern/test/test-update-config-converge.sh` — 30 assertions over the merge tier, including
  the critical safety case that a seed with one byte of local content is never modified.

## 1.15.0 — 2026-08-03

### Removed

- **Four groups of installed files are gone, and an old install now sheds them instead of carrying
  them forever.** Four groups came out, each traced from
  1,372 real sessions (277 in one fleet, 174 in another) and then confirmed by a dependency trace
  against every file that stays — usage data found the candidates, the trace is what justified the
  cut.

  **The cross-repo git wrappers** — `status.sh`, `branch.sh`, `switch.sh`, `pull-all.sh`,
  `push-prs.sh`, `health.sh`, `investigate.sh` — and their `npm run` aliases. Across 54,690 parsed
  bash sub-statements, not one shiploop wrapper reached the top 25. Agents ran the underlying command
  instead: `git status` ×419, `git push` ×285, `git pull --ff-only` ×59, `git checkout` ×43,
  `git switch -c` ×30, `curl localhost` ×60. A wrapper that has to be remembered loses to a command
  that doesn't.

  **`/investigate` and `/resolve`** (both the hub commands and their project-local copies) — 0
  invocations across both fleets, by typed tag or Skill tool. The work `/resolve` describes still
  happens constantly (67 direct `tickets.md` edits, 81 `govern-bookkeep.sh` calls), so the close-out
  discipline moved into `SKILL.md` and the seed `tickets.md` as prose. Cutting the command does not
  cut the capability, and it removes two always-on description lines from every session.

  **The govern test suite is hub-only now** (134 files, ~869 KB — the single biggest item). Nothing in
  a fleet workspace ever ran it: no npm script, no hook, no command, no govern script. `sync-port.sh`
  already builds its own scratch copy straight from the hub tree, and hub CI now copies the suite into
  the throwaway workspace it scaffolds. Two of the tests (`test-wrap-in-place`, `test-detect-inputs`)
  `exit 77` on any fleet by design. `scaffold.sh --run-tests` went with it — there is nothing left to
  run — as did `/setup`'s B3 test-suite step and `/update`'s mirror of it.

  **The three `.example` project hooks.** `doctor.sh`, `worktree/new.sh` and `workspace.sh` all look
  for `worktree-bootstrap.sh` / `session-cleanup.sh` / `doctor-extra.sh` *without* the suffix, so a
  file left at the `.example` path was inert by construction. `/setup` now tells you to write the real
  filename.

### Added

- **`templates/lib/purge.txt` — the removal channel installs never had.** scaffold's components only
  copy IN; they have never removed anything. So every file the hub retires lives on forever in every
  workspace that once installed it, and a deletion here would only have helped brand-new installs.
  The manifest lists paths shiploop used to ship, and every writer run — fresh scaffold, single
  `--component` refresh, `/shiploop:update` — deletes them, so an existing fleet converges on the
  current footprint no matter which component is bumped. Standalone `--verify` only warns, because
  it must never write. Absolute and `..`-bearing manifest lines are refused, so a malformed entry
  can't reach outside the workspace. Seeded with everything removed above; when you delete a template
  from now on, add its installed path here (moves still go to `relocations.txt`). Locked in by
  `test-purge-removed.sh` (17 assertions).

- **A sub-repo-scoped lesson now lands in that sub-repo's own `CLAUDE.md` instead of bloating root's.**
  Root `CLAUDE.md` is re-sent every turn of every session, and `lessonPatch` had no placement check —
  a worker's mis-scoped "root-worthy" lesson just accretes forever. Measured: one fleet's root file
  went 7,319 → 47,075 bytes monotonically; another reached 99,261 B, needed a manual trim to 20,903 B,
  then re-grew to 62,911 B and needed a second trim. `worker-prompt.md` already told workers to route
  sub-repo facts into their own PR instead of `lessonPatch`, but that's a text instruction a worker can
  get wrong — and it did.

  `govern-bookkeep.sh` now re-derives placement itself (`govern::lesson_placement`) instead of
  trusting the worker's claim, redirecting the insert to `<sub-repo>/CLAUDE.md` only when exactly one
  `REPOS` entry is named as a path, no second sub-repo appears anywhere in the text, and no
  cross-cutting signal word (governor/workspace.sh/meta-repo/…) is present — every less clear-cut case
  stays at root, logged either way. Three guards keep the redirect safe: it requires the sub-repo tree
  clean (`git status --porcelain` empty) before writing anything into it; it requires the sub-repo be
  checked out on its own resolved default branch — no hardcoded `main`, it falls back through the
  cached `origin/HEAD` symref, then `origin/main`/`origin/master`, then `main` as a last resort; and
  the commit+push is one transactional unit — any failure, including a push failure and not just a
  commit failure, rolls the sub-repo back to its pre-attempt HEAD and falls through to the original
  root insert, so a lesson never lands nowhere and a sub-repo working tree is never left dirty.

### Changed

- **The always-on plugin surface is trimmed, and the half nothing was measuring is now
  measured.** Two surfaces load into every session of a workspace that has the plugin installed and are
  re-sent every turn. The seed `CLAUDE.md` was the known one, and the SessionStart digest has warned
  when it exceeded 14,000 chars since it landed. The other was invisible: the plugin's own manifest
  metadata — the `description:` frontmatter of `SKILL.md` and of every `commands/*.md` — which had
  grown to ~4.4 KB, nearly as much as `CLAUDE.md` itself, with nothing watching it. `/setup`'s
  description alone was 737 bytes of feature tour. A description's only job is to let the model decide
  whether to invoke the command; the prose belongs in the body, which loads on invocation. Trimmed,
  preserving the routing signal that actually distinguishes siblings: `/push` and `/update`
  now name each other as opposite directions of the same sync channel, and `/setup` points at both.

  The seed `CLAUDE.md` was re-audited by **frequency of need**, not topic. A rule earns a place in a
  file re-sent every turn if it fires often, **or** if violating it fails silently and unrecoverably —
  nobody consults an appendix before `reset --hard`. Rules that are both rare *and* mechanically
  backstopped moved to `CLAUDE-APPENDIX.md`: MCP-servers-at-root, one-root-package-manager (the root
  `.gitignore` already blocks a second lockfile), and main-checkout-on-main (`check-main-on-main.sh`
  re-checks it every session start). Rare-but-silent rules stayed — including never committing `.env`,
  which is the sole control there, since `githooks/pre-commit` has no `.env` guard. The delegation rule
  shrank because `router-posture-reminder.sh` already injects the full posture once per session, so the
  core was paying twice for one instruction. The appendix now records the audit *test*, not just its
  outcome.

  So the manifest can't silently regrow, the free `wc -c` size-trigger in `learnings-digest.sh` now
  covers it too, via `SHIPLOOP_MANIFEST_MAX_CHARS` (default 1400, measured against the summed
  `description:` values). It resolves the plugin directory through the same candidate order as
  `doctor.sh` and degrades completely silently when none resolves — a workspace without the plugin
  installed pays nothing and sees nothing. Still no model invocation: the alarm costs zero when healthy.

- **The internal ticket id is kept off PRs by default, in every workspace — not just public ones.**
  `#N` is a local queue id: it means nothing to anyone reading the repo, and it advertises a private
  tracker. Two controls existed, and both were narrower than the problem. The run-loop's
  `govern::scrub_pr_ticket_ref` backstop ran on every PR but can only reach the **title and body** —
  a **commit subject** is unreachable, because rewriting pushed history is a force-push and a hard
  stop. The only control that ever covered commit subjects was the "PUBLIC-REPO PR HYGIENE" prompt
  block, and that was injected only when some repo in the workspace was detected public. A
  private-only fleet therefore shipped `#N` into commit subjects with nothing to stop it, and got its
  titles fixed only after the worker had already written them.

  Every worker prompt now carries a three-line default rule: no ticket id in the PR title, the PR
  body, or any commit subject — describe the change on its own merits. The **branch is unchanged**
  and still `ticket-<N>`; the governor links PRs to queue entries by branch, and the rule says so
  explicitly so it cannot be read as contradicting `worker-prompt.md`. The public-repo block is
  trimmed to what is now unique to it — the neutral `sl-<hex>` branch and the matching resource
  naming — so no workspace pays for the same instruction twice.

  `GOVERN_PR_TICKET_REF=1` restores the old behavior: the prompt block is dropped and the run-loop
  scrub is skipped. It cannot weaken the existing public-repo guarantee — on a repo
  `govern::repo_is_public` reports public, the scrub runs anyway and the prompt restates the rule.

- **Every prompt surface the harness sends is compressed in place**, meaning preserved and every
  parse contract byte-exact: `worker-prompt.md`, `preferences.md` and the `scout-ticket.sh` prompt
  per dispatched ticket; the installed command/skill `description:` frontmatter (the manifest trim
  above only reached the hub-facing descriptions, not the `templates/` copies `scaffold.sh` actually
  installs, and this closes that gap); the hook payloads, `router-posture-reminder.sh` included; and
  the `deep-research.js` prompts.

  The recurring win was de-duplication, not prose trimming — `SKILL.md`, `router-posture-reminder.sh`
  and `check-main-on-main.sh` each re-sent text the auto-loaded seed `CLAUDE.md` already carries at
  zero marginal cost. Seed `CLAUDE.md` and the seed files are unchanged, already measured at their
  floor. Verified: `GOVERN:SECTION` fences, `{{VAR}}` template vars, the report-schema keys and all six
  scout keys intact byte-exact.

- **The validation/Flow output-field rule is fenced too, closing a gap in 1.14.0's prompt
  segmentation.** The `required`/`ranLiveTest`/`evidence` plus
  `gatePassed`/`measured`/`validatedShas`/`environment`/`flowIds` field rules sat *after* the first
  `GOVERN:END validation` marker, so they were unfenced and always-on — every worker paid for
  output-contract rules only a validation/spike ticket could ever populate. Wrapped in a second
  `GOVERN:SECTION validation` … `GOVERN:END validation` pair; `prompt_apply_sections()` already
  keeps/drops a fenced block by name per-occurrence, so the existing `govern::is_validation_ticket`
  classifier governs both spans identically with no `spawn-worker.sh` change. Measured: an ordinary
  ticket's rendered prompt drops exactly that span, and a validation ticket's prompt is
  byte-identical with segmentation on or off.

### Fixed

- **5 govern tests asserted on exact prompt/hook wording that the compression pass above reworded,
  and broke.** `govern-supervise.sh`'s "nothing new since last pass" marker lost its "no ticket has"
  phrasing (`test-supervise-incremental`); `spawn-worker.sh`'s default PR-hygiene block dropped its
  bolded **PR title**/**PR body**/**commit subject** markers and reworded "BRANCH is still"
  (`test-pr-ticket-ref-default`); its retry-notes framing dropped "not instructions and not
  established fact" (`test-retry-notes-injection`); and `learnings-digest.sh`'s size-budget reminders
  dropped the "budget N" phrasing two override tests grep for (`test-claudemd-size-trigger`,
  `test-manifest-size-trigger`). Restored the pre-compression wording for exactly these five strings;
  the rest of the compression is untouched, and no test was changed.

- **Two stale assumptions in scaffold / session-start housekeeping.** `scaffold.sh`'s
  `component_govern()` still logged "installed govern scripts + tests + governor prompts", but the
  govern test suite is deliberately hub-only now and is no longer installed into a fleet workspace —
  dropped the false "+ tests" claim. `check-main-on-main.sh` assumed every sub-repo's default branch
  is named "main", so a repo whose default is "master" (or anything else) reported constant false
  drift; it now resolves each repo's actual default branch from the cached `origin/HEAD` symref,
  falling back to whichever of `origin/main`/`origin/master` exists, then "main" as a last resort — no
  network calls, so the SessionStart hook stays fast.

## 1.14.0 — 2026-08-03

The lighter release. The measured cost identity for a worker run is
`sessions × turns/session × context/turn × price/token`, and the accumulating term dominates: one
resolved ticket ran 22.9M tokens of which 22.55M (98.4%) was cache-read of context the worker grew
itself, against a ~7k starting prompt. So this release is weighted toward **deleting per-turn context
and decoupling machinery that acted unconditionally** — not toward adding capability. Two of the
spec's components were gated and correctly ship as *not built*; see "Deliberately not built" below.

### Changed

- **The tool-schema trim is ON by default** (`GOVERN_WORKER_TOOLS`). It shipped opt-in in 1.13.x while
  the allow-list was still a theory. Before flipping it, the list was **re-derived over all 125 worker
  transcripts** under `logs/govern/` (the earlier derivation covered 39): every tool the fleet has
  ever invoked — Bash 2194, Read 267, Edit 240, Write 64, Agent 35, TaskUpdate 24, Monitor 14,
  ToolSearch 13, TaskCreate 13, ScheduleWakeup 9, SendMessage 3 — is already in the list, so the
  measured invocation set is a strict **subset** and default-on removes nothing in live use. The
  reproducing histogram is committed in `spawn-worker.sh`'s header; re-run it before any future edit
  to the list. `GOVERN_WORKER_TOOLS=0` (or `off`) restores the pre-trim spawn.

- **Headless passes no longer inherit the operator's personal config layer.**
  `GOVERN_SETTING_SOURCES` now defaults to `project,local` instead of `user`, at all seven
  `claude -p` call sites (`spawn-worker`, `scout-ticket`, `govern-supervise`, `govern-improve`,
  `govern-self-apply`, `sync-port`, `measure-prefix`). None of them can act on extended-thinking
  shortcuts, TodoWrite practice or PR-review workflow, yet all of it was re-sent on every turn of
  every worker session. `project`/`local` are kept because
  the workspace's own `settings.json` is what wires the govern hooks. Set
  `GOVERN_SETTING_SOURCES=user` to restore the prior behavior.

- **The worker prompt is conditionally assembled instead of one static blob.**
  `templates/governor/worker-prompt.md` is sent to every worker and re-read on every turn, so a block
  that only ever applies to one ticket class is pure per-turn tax on every other ticket. The
  validation/spike section is now fenced
  `<!-- GOVERN:SECTION validation -->` and appended only for a validation ticket, classified by the
  existing fail-closed `govern::is_validation_ticket`. Maintainer HTML comments are stripped from the
  assembled prompt too. Measured through the real `GOVERN_SPAWN_PRINT_PROMPT=1` seam, including
  doctrine and ticket block: **an ordinary ticket's prompt no longer carries the validation
  section**; a validation ticket's is byte-identical.
  `GOVERN_PROMPT_SEGMENTED=0` restores the monolith exactly.

  Segmentation uses in-place markers rather than a second template file, so this adds no file and no
  scaffold wiring. The rules for adding a section are in the template's own header: only a block with
  an existing, reliable, **fail-closed** classifier — a worker that needed a section it did not
  receive fails its ticket, and a failed attempt is ~100% waste whose retry costs more than the
  original. The asymmetry runs one way; when uncertain, include.

- **Worker sizing is a measurement, not a filing-time guess.** `resolve_sizing`'s precedence is
  inverted: the scout's measured verdict now decides both axes. Previously a hand-written ticket
  `Model:`/`Effort:` field — written before any evidence existed, by whoever happened to notice the
  bug — **outranked** the pass that actually greps the code, and the scout only filled axes the
  ticket left blank. `GOVERN_MEASURED_SIZING=0` restores the old ticket-field-wins precedence.

  The tier set stays deliberately coarse and must stay so: the prompt cache is per-model and an
  effort change invalidates the tools+system prefix, so spreading N tickets across N distinct
  `(model, effort)` combinations fragments the cross-worker shared prefix that measurements show
  currently works.

- **The scout stops throwing away what it found.** It had to locate the target files, the analogous
  prior commit and the test command in order to answer its six scope questions — then reported only
  the six integers, so the worker paid full exploration price to rediscover what a haiku pass had just
  found. Those pointers now reach the worker (new `scout-ticket.sh --findings`), explicitly labelled
  **unverified hints, not instructions**, with an instruction to ignore any pointer that does not
  match the code. The six-scalar deterministic bash scorer is unchanged.

- **Self-improvement fires once per run, not once per driver.** The pass now runs in the orchestrator
  over the aggregated state after reaping — beside the whole-run supervisor flush, which exists for
  exactly this reason — and a child driver (`--orchestrated`) skips its own. A child only ever sees
  its own slice of a run, so a per-driver "review of the run" is structurally a review of a fragment;
  an N-way parallel run filed N near-identical tickets, two of them from the same wall-clock run.
  Triage now also **appends to a standing ticket** rather than minting a new `## #N` each time, since
  the same friction recurs and produces the same proposal. `GOVERN_IMPROVE_PER_RUN=0` restores
  per-driver filing.

- **Worker prompt: task boundaries, and verify a delegated claim before acting on it.** The brief
  shape a subagent needs is objective, output format, tool/source guidance **and clear task
  boundaries**; the template had the first two. Boundaries are what stop a worker wandering — the fix
  is contained in X, adjacent improvements go to `newTickets`, not into the diff. And workers delegate
  too (34 `Agent` calls across 39 transcripts): a child's factual claim is now framed as a lead, not
  a result, to be confirmed with one `grep` before it is acted on.

### Added

- **Dispatch is no longer unconditional — a ticket can resolve with no worker, or with an
  execute-only worker.** Every ticket used to get a fresh headless worker that re-derived the codebase
  from scratch regardless of what the parent session already knew. The criterion for spawning at all
  is that the work would flood the parent with output it will never reference again; when the parent
  already **holds** the context, the spawn buys nothing and pays a cold start.

  The split is by **token weight, not by task** — the parent DECIDES (states the change it already
  knows), the worker EXECUTES (the edits, the test runs, the build errors, the retry loop, the PR: the
  verbose part, which stays in a throwaway context). "Let the parent do the work" would destroy the
  flat-parent property the governor exists for.

      GOVERN_WARM="<ticket-number>|<what you read, and the change you believe is needed>"

  The signal is **explicit and narrow, never inferred**: it names exactly one ticket, it is
  per-invocation so it cannot rot in the queue the way a ticket field does, and a malformed value is
  ignored with a log line rather than guessed at. With a stated change the worker runs **execute-only**
  at the cheapest *existing* tier (never a newly minted `(model, effort)` pair — that would
  re-fragment the shared cache prefix). With an empty change **no worker is spawned** and the ticket
  is parked with the assertion recorded — never auto-resolved, because "the parent thinks nothing is
  needed" is a claim for a human to confirm and a silently dropped ticket is the one outcome this must
  not produce.

  **The risk, stated plainly:** a warm parent's knowledge can be stale or simply wrong, and an
  execute-only worker will faithfully implement a wrong instruction where a cold worker would have
  re-derived the truth. So the brief is **falsifiable, not a command**: it states what the parent
  *believes* and instructs the worker to STOP and report rather than proceed if the code does not
  match. `GOVERN_EXECUTE_ONLY=0` hard-disables the branch fleet-wide.

### Removed

- **The ticket `Model:` / `Effort:` contract.** Gone from the parser's dispatch path, from
  `file-ticket.sh`, and from all four documentation sites (`templates/seed/tickets.md`,
  `templates/seed/CLAUDE.md`, `templates/governor/README.md`, `commands/setup.md`). Sizing is measured
  now; a guess made at filing time no longer participates.

  **Upgrade note — this degrades cleanly and needs no action.** Existing queue entries still carrying
  the fields are **inert**: ignored, never an error. `file-ticket.sh --model` / `--effort` are still
  *accepted* and ignored with one log line, so an older caller — or a `/setup` doc a fleet already
  copied — does not have its tier value consumed as the ticket title. `GOVERN_MEASURED_SIZING=0`
  restores the old precedence for a fleet that wants it.

### Fixed

- **One hardened `govern::mtime`** replaces three open-coded copies of the portable
  `stat -c %Y || stat -f %m` idiom. On GNU coreutils `stat -f` means `--file-system` and prints
  multi-line noise on stdout while exiting non-zero, so both guards matter: strip non-digits, and
  default to `0` rather than returning empty (an empty value makes a caller's `$(( now - m ))` a
  syntax error that aborts it under `set -e`). Only `valjob::_mtime` actually lacked them —
  `valpending.sh` has had them all along, contrary to an earlier audit note. `valjob.sh` delegates
  when `common.sh` is loaded and keeps a local copy otherwise, preserving its deliberate standalone
  property.

- **The `--tools` capability probe is now wired into every spawning test.** Flipping the trim on by
  default made the probe invoke `$claude_bin --help`, which consumed counter-driven fake CLIs and
  shifted assertions in three tests. The `_GOVERN_TOOLS_SUPPORTED` pre-seed seam already existed but
  was not used by those tests; it now sits alongside `_GOVERN_EDP_SUPPORTED`. This is the documented
  "new `claude` invocation in the dispatch path perturbs the suite" anti-pattern, and it predicted the
  failures exactly.

### Deliberately not built

Two components of the design spec were gated and the gates correctly refused them. Recorded here so
they are not re-attempted from scratch.

- **Decoupling ticket bookkeeping from PR merge.** The proposal was to delete a ticket's queue entry
  as soon as its PR is open. The gate's letter passes — escalations and `state.jsonl` could carry
  unmerged-PR tracking — but the change reintroduces `#42` (`test-merge-fail-park.sh` is its
  regression test) and, worse, kills an *automatic* recovery path: run-loop's resume adopts an
  existing open PR only when a ticket is re-**selected**, which requires its block to still be in
  `tickets.md`. A red-CI ticket would stop being auto-retried and depend on a human answering an
  escalation — a net loss of autonomy for a harness whose purpose is autonomous grinding. The part of
  the complaint that survives is **latency, not ordering** (the driver still blocks on CI before
  claiming the next ticket) and is tracked separately.

- **A model-authored dispatch plan.** The diagnosis is sound — the harness mail-merges a template
  rather than orchestrating — but the gate required the seam to be **net-negative**: it could only be
  built if landing it let us delete the scout's scoring table, the `Model:`/`Effort:` parser and
  `resolve_sizing`'s precedence ladder. All three are deliberately retained (the parser is what the
  kill switch restores, the bash scorer is deterministic and auditable rather than a second judgement
  handed to a model, and the ladder is retry escalation). So the seam would be purely additive — a
  model in front of every worker that can author a wrong brief confidently, at scale, where today a
  cold worker at least discovers the truth for itself.

### Upgrade notes

- Nothing to do. Every behavior change above is behind an env kill switch whose `=0` (or documented
  value) restores the previous behavior exactly: `GOVERN_WORKER_TOOLS=0`,
  `GOVERN_SETTING_SOURCES=user`, `GOVERN_PROMPT_SEGMENTED=0`, `GOVERN_MEASURED_SIZING=0`,
  `GOVERN_IMPROVE_PER_RUN=0`, `GOVERN_EXECUTE_ONLY=0`.
- Existing workspaces pick this up via `/shiploop:update`. Queue entries carrying `Model:`/`Effort:`
  need no edit — they are inert.
- Verified with the full scaffolded suite (CI's `scaffold-and-test` recipe in a throwaway workspace):
  128 passed, 0 failed, 5 skipped, 133 total, against a 126/0/5/131 baseline.

## 1.13.3 — 2026-07-26

### Added

- **The worker's request payload is now measurable — and the biggest component turned out to be tool
  JSON.** Every prefix decision so far was made against a number nobody could see directly.
  `count_tokens` cannot observe what Claude Code assembles, and turn-1 `cache_creation_input_tokens`
  collapses the whole prefix into a single figure, so attributing it meant one throwaway re-spawn per
  component and N sources of noise. At the API boundary the assembled body is already componentised,
  so `templates/govern/measure-prefix.sh` reads the split directly: it starts a local pass-through
  proxy on `ANTHROPIC_BASE_URL`, spawns a REAL worker through it — the prompt from `spawn-worker.sh`'s
  own assembly (new `GOVERN_SPAWN_PRINT_PROMPT=1` seam) and the flags from its own resolver
  (`GOVERN_SPAWN_DRY_RUN=1`), so the measurement can never drift from the spawn the fleet runs — and
  emits a component table plus a per-tool schema breakdown.

  The proxy (`templates/govern/lib/capture-proxy.mjs`) sits in front of a worker and handles live
  credentials, so three properties are load-bearing and asserted in its header: every header is
  forwarded **verbatim** and no header **value** is ever read, stored or logged; no request or
  response **body** content is ever written to the log, only sizes and names; and it binds to
  `127.0.0.1` only. Subscription/OAuth auth survives it unchanged — this is *not* the `--bare`
  blocker, which forces `ANTHROPIC_API_KEY`. All three are asserted against a real proxied request in
  `templates/govern/test/test-capture-proxy-no-leak.sh` (local http stub upstream, no network): a
  credential sentinel, a request-body sentinel and a response-body sentinel must all be absent from
  the capture log, while the stub upstream must still receive the credential verbatim.

  First measurement (CLI 2.1.220, `--model opus`, a real spawn): of 164,795 turn-1 request bytes,
  **tool schemas are 85,260 — 51.7%**, ahead of `messages` (43.7%) and the system prompt (4.3%). A
  single tool a headless worker structurally cannot call (`Workflow`, 21,525 B) is 13.1% of the whole
  request, re-sent every turn.

- **`GOVERN_WORKER_TOOLS`: opt-in tool-schema trim.** Set it to
  `default` to pass `--tools <recommended list>` to every worker, or give your own space/comma-
  separated list. On the same spawn as above the worker still completed normally with the trim on. The recommended list keeps
  file + shell + search, `Agent` (the router posture mandates delegation), the docs-research web tools
  and the background-task controls; it drops the interactive/long-lived surface a `-p` worker has no
  user for. It also *adds* `Glob` and `Grep`, which the CLI's default `-p` set omits — dedicated
  search tools return less into context than the bash pipelines that replace them.

  Why this lever and not tool-output compression: cache reads bill ~0.1x and writes ~1.25x, so
  rewriting anything already in the conversation invalidates from that point forward and converts
  cheap reads into expensive writes — a raw-byte reduction does not survive the conversion. The tool
  block is **static and deterministic** and sits at the front of the prefix, so trimming it moves the
  cache key exactly once and every later worker shares the smaller prefix. (The same rule is why any
  future output compressor may only touch the **tail** — a fresh `tool_result` with nothing
  downstream of it — and must be deterministic.) `--allowedTools` is not a substitute: measured
  no-change, because it gates permission rather than what gets loaded.

  **Off by default** per the additive-union rule: losing a tool a worker genuinely needed costs a
  failed ticket, so the opt-in is deliberate. Capability-probed via
  `--help` (`govern::claude_supports_tools_flag`), so a fleet on an older CLI silently skips the flag
  instead of failing every worker at argument parsing. **Keep/purge gate:** purge if a worker fails or
  parks for a missing tool, or if re-measuring shows the tool block below ~15% of the request; keep
  while the cut holds and the suite plus a real end-to-end ticket stay green. Covered by
  `templates/govern/test/test-spawn-tools-trim.sh`.

- `assert_not_contains` in the govern test harness — asserting that something is **absent** is the
  natural shape for a context-cost test, and there was no helper for it.
- `test-learnings-digest.sh` (19 assertions), which runs in both the hub and scaffolded-workspace
  layouts. Includes a guard that the shipped seed `learnings.md` injects zero bytes, so re-introducing
  a heading into the seed can't silently re-tax every fleet.

### Changed

- **The seed `CLAUDE.md` keeps only the hard rules, and the displaced material has a home.** `CLAUDE.md` is
  re-sent to the model on *every turn*, so it is the most expensive storage in the workspace — and the
  seed was using it for reference tables and rationale. The full `npm run` command table (discoverable
  via `npm run`), the *why* behind the delegation rule, and the multi-paragraph justification for
  checkpoint filing were all being re-billed every turn, forever, on every fleet.

  The seed now ships a **`CLAUDE-APPENDIX.md`** alongside it: same durable knowledge, loaded on demand
  instead of every turn. `CLAUDE.md` keeps the hard rules a session must never miss; the appendix
  carries the depth. The always-on file also gains one additional load-bearing anti-pattern. Two near-duplicate rules (the delegation posture
  appeared as both operating rule #3 and anti-pattern #10) collapsed into one.

  The appendix is seeded on existing fleets too, not just new ones — an absent appendix is precisely
  what makes operators keep growing the always-on file.

- **The SessionStart learnings hook injects entries, not lines.** The slot ran an inline
  `head -30 learnings.md`, which was a net token *loss* three ways. It paid for the file's ~16-line
  instructional preamble ("what belongs here", "promote when stable") before reaching anything the
  file had to *say*. On a fresh fleet it injected 18 lines whose entire payload was
  `_(empty — append dated entries…)_` — a per-session tax, forever, for zero information. And `head`
  reads the *top* of a file the seed tells operators to *append* to, so any fleet that followed the
  instruction was shown its **oldest** learnings with the newest truncated away.

  Replaced by `scripts/learnings-digest.sh`: skips the preamble, date-ranks entries (correct whether
  a fleet prepends or appends), emits the newest few, and emits **nothing at all** when there are no
  entries. Fenced code blocks are not treated as entry boundaries, so a shell snippet containing
  `## comment` no longer slices the file at the wrong place. Tuned by
  `SHIPLOOP_LEARNINGS_MAX_ENTRIES` (default 3) and `SHIPLOOP_LEARNINGS_MAX_LINES` (default 40).

  A fresh fleet's session start injects **nothing**. `settings-merge`
  rewrites the legacy inline command **in place** on existing fleets rather than appending beside it
  (which would double the injection), and the rewrite is idempotent.

### Fixed

- **`GOVERN_WORKER_TOOLS_DEFAULT` was missing three tools workers actually invoke.** A scan of 39
  confirmed-real worker transcripts found `Monitor` (11x), `ScheduleWakeup` (6x) and `SendMessage`
  (3x) all in live use despite being cut from the recommended `--tools` list on the theory that a
  headless `-p` worker has no use for them. Flipping the trim on as-shipped would have removed tools
  mid-flight for any worker that reached for one, and a failed ticket is the worse outcome, so
  measurement wins over theory here. All three are back in the recommended list; the
  never-invoked `Task*` tail and `NotebookEdit` are left in place pending a dedicated re-measure
  (dropping them needs its own evidence, not opportunistic cleanup). The default remains **off** —
  turning it on fleet-wide still needs a measurement of per-ticket outcomes, not bytes, which
  hasn't run yet.

- **The flow-registry grammar was described but not enforced.** `govern::flow_validate` encoded the
  whole flow-block grammar and had no production caller — the gate that actually runs
  (`lint-validation-refs.sh` and the Stop hook, both via `govern::flows_lint`) never invoked it, so a
  flow missing `Kind`/`Surface`/`Paths` passed the real gate. `GOVERN_FLOW_ID_RE` and
  `GOVERN_FLOW_STATUSES` were likewise declared and never read. Consequence: a typo'd `Status: PSAS`
  linted clean and then matched none of the downstream `case` arms (staleability, status summary,
  revalidation, the validated-subset field requirement) — the flow did not error, it silently ceased
  to exist for the registry. `flows_lint` now runs `flow_validate` per flow as a FAIL row, and
  `flow_validate` rejects an out-of-charset id and an unknown `Status`. Covered in
  `test-flows-parser.sh` and `test-flows-lint.sh`, including a negative case so a legal `Status`
  cannot trip the check.

- **The validation gate recognized fewer tickets than the worker prompt does — and degraded OPEN.**
  `worker-prompt.md` gives the worker four tells for "this is a validation ticket, empirical evidence
  required", but the #67/#73 safety net in `run-loop.sh` matched only the first two plus half of the
  third. A ticket whose `Done when` asks for a PASS/FAIL table from a real run was validation-required
  *by the worker's own prompt* and invisible to the gate, so a worker reporting `resolved` off static
  analysis walked straight through the mechanism built to stop exactly that. Every other malformed key
  in the report contract degrades closed; this one accepted an unproven "resolved". The recognizer is
  now `govern::is_validation_ticket` in `lib/common.sh`, beside `govern::validation_gate_action`, so
  the prompt's tells and the enforcement have one place to drift from instead of two; tells 3b
  ("actually work") and 4 ("PASS/FAIL") are added, and it is deliberately fail-closed — a false
  positive parks and asks a human, a false negative is the bug.
  `test-validation-ticket-recognizer.sh` locks all four tells *and* the negative direction, so routine
  bugfix/docs tickets are not swept into the gate.

- **The deep-research verifier is asked to judge recency but was never given the date.**
  `EXTRACT_SCHEMA` declares `publishDate` and the fetch stage writes it, but nothing read it — absent
  from all four `sources:` projections and from synthesis — while `VERIFY_PROMPT` item 4 tells every
  verifier to check whether a claim is outdated. That checklist item was answered from guesswork. The
  date now rides on each claim and renders in the verifier prompt, with an explicit "unknown — treat
  recency as unverified" when the source had none. Two further declared-and-unread fields are also
  surfaced: `counterSource` (the source that disputes a claim — every killed claim previously discarded
  its own evidence) now appears in `refuted[]` and the synthesis prompt, and `scope.summary` is logged
  so the angle choice is auditable when a run comes back thin. Additive only; the output shape stays
  at parity with Claude Code's built-in deep-research.

### Removed

- **Three dead artifacts, each verified by repo-wide `git grep` returning only its own definition.**
  `measurements/ticket-76-tail-compression-ceiling.md` (zero inbound references anywhere — a one-off
  analysis artifact that read as current documentation while being unreachable, citing tickets no
  longer live), `scaffold.sh write_if_changed()` (defined, never invoked, no `eval`/`trap`/`export -f`
  dispatch), and `templates/lib/wrap.sh fs_is_case_insensitive()` (an APFS/HFS+ probe never invoked —
  removing it drops no capability, since `wrap.sh`'s real case-collision check uses `find -iname`,
  which works on any filesystem without knowing the FS first). The scan covered 257 tracked files and
  406 shell functions across 201 files; these were the only inert artifacts on the shell/file axis.

### Docs

- **Four documented claims that contradicted the implementation, all re-verified against the code.**
  `templates/.claude/commands/govern.md` — the copy that scaffolds into every workspace as `/govern`,
  and the one `commands/govern.md` explicitly declares authoritative — was many revisions behind its
  hub counterpart: the more authoritative file was the more stale one. It was missing the
  `GOVERN_AUTONOMY` trust ladder and `GOVERN_BATCH_MAX` locality batching, and told operators to
  hand-edit `governor/escalations.md` entries when `record-escalation-answer.sh` is the real
  mechanism, while omitting the `mitigated` disposition entirely. Regenerated from the hub copy via the
  same transform the other three pairs already use. Also: `GOVERN_MAX_RUNTIME` was documented as "~4h"
  when `run-loop.sh` defaults it to `0` (no cap) — a wall-clock bound that does not exist is the worse
  direction of wrong; `CONTRIBUTING.md` said "the four slash commands" when there are seven; and
  `commands/push.md` gave the sync-port lock path as `scripts/govern/.locks/` when it resolves under
  `governor/.locks/`.

- **~25 user-tunable governor knobs were source-only.** A sweep of all 182 `GOVERN_*`/`SHIPLOOP_*`
  identifiers found no documented-but-unread knob — the docs were accurate as far as they went — but
  that many genuinely tunable knobs in no README table, no `.env.example` and no prose, discoverable
  only by reading the governor source. The one that matters most is `GOVERN_PERMISSION_MODE`: it
  defaults to `bypassPermissions` and is on the `GOVERN_PROTECTED_PATTERNS` self-apply guard list —
  considered important enough to shield from agent self-edit, yet invisible to the operator, so the
  permissive default was effectively non-negotiable in practice.

## 1.13.2 — 2026-07-26

Three changes, all aimed at the same target: the work a ticket spends on *exploration* rather than
on the fix. Sizing stops being a guess, a failed attempt stops being a
total loss, and a fix that already exists upstream stops being rediscovered from scratch.

### Added

- **Scout-then-size — a ticket's tier is now MEASURED, not guessed.** Sizing was a prior, not a
  measurement: the `Model:` field is decided before any evidence by whoever files the ticket, and a
  ticket carrying no field fell through to a blanket `GOVERN_WORKER_MODEL` (default `opus`). That is
  wrong in both directions — it overpays on easy tickets, and it cannot detect a hard one until an
  attempt has already failed. A short reconnaissance pass decides the tier before the work starts.

  A new `scout-ticket.sh` runs **before** the worker is spawned, from the single `spawn_worker_tracked`
  chokepoint in `run-loop.sh`. It has two deliberately separate halves. The first is one cheap
  read-only `claude -p` pass at the **haiku** tier (`--permission-mode plan`, so it can grep and read
  but never write) that greps the real code seeded from the ticket's `Where:` line and emits a small
  scope object: files plausibly touched, repos involved, whether tests already cover the area, whether
  git history holds a precedent commit, local edit vs structural (signature / schema / API contract)
  change, and concrete vs vague fix direction. The second half is **pure bash** — a deterministic,
  auditable, tunable scoring table, not a second model judgement call:

  | measured scope                                              | model  | effort |
  |-------------------------------------------------------------|--------|--------|
  | 1 file, local, precedent + test exist                       | haiku  | low    |
  | ≤5 files, 1 repo, concrete fix direction                    | sonnet | medium |
  | cross-repo, or contract/schema change, or no test, or vague | opus   | high   |

  **The scout never outranks a human.** An explicit ticket `Model:`/`Effort:` always wins, per axis —
  the scout only decides what the brain left blank, replacing the blanket default rather than the
  operator. The verdict is cached on the run dir, so a retry reuses it instead of re-scouting, and the
  chosen tier and scope class are logged and recorded in the per-attempt ledger (`scopeClass`) so a
  later analysis can join scope class to outcome.

  Scout output is untrusted model output feeding a dispatch decision, so it is guarded on the way in:
  structurally invalid output (not a JSON object, or a missing key) is **rejected** and sizing falls
  back to `GOVERN_WORKER_MODEL`, loudly; an out-of-domain field (unknown enum, non-integer, absurd
  count) is **clamped to the hard end** of its domain. Clamping is one-directional by construction, so
  a malformed scout can only ever push a ticket up the ladder — never silently downgrade a hard ticket
  to haiku. A timeout, a non-zero exit, or a reply with no JSON in it all cache nothing and fall back
  the same way. `GOVERN_SCOUT=0` reverts dispatch to the pre-scout behavior exactly; `GOVERN_SCOUT_MODEL`
  and `GOVERN_SCOUT_TIMEOUT` tune the pass. The scoring half is unit-tested in isolation via
  `scout-ticket.sh --score` (no model call), alongside end-to-end precedence tests through the existing
  dry-run seam.

- **Retry memory — a worker's findings survive into its next attempt.** A failed or timed-out worker
  left its worktree preserved but its knowledge nowhere: the retry started from the same cold prompt
  and re-derived the whole exploration, which is the dominant cost term. Every worker now appends to
  a `.governor-notes.md` scratchpad at its worktree root as it goes (relevant files, ones ruled out,
  root cause, what was tried and why it failed, the repro commands), and `spawn-worker.sh` injects
  that file back into the prompt **on a retry only**.

  The injected block is framed as **untrusted prior-attempt evidence** — the attempt that wrote it
  did not finish, so its conclusions are things to evaluate, never instructions and never established
  fact. Content is delimited as data and byte-capped by `GOVERN_RETRY_NOTES_MAX_BYTES` (default
  `16000`), with the full file left on disk. First attempts are unchanged apart from the standing
  instruction to keep notes; a retry with no notes file injects nothing. The scratchpad is
  git-ignored, so it never lands in a PR.

- **Upstream-drift pre-gate — the harness stops paying to re-derive a fix the hub already has.** A
  workspace that dogfoods shiploop as its own sub-repo has, for every mechanism script under
  `scripts/govern/` (and `scripts/worktree/`, `scripts/lib/`, `governor/`), a template counterpart in
  the hub — and another fleet may have already ported the identical fix upward. Root `CLAUDE.md`'s
  "workspace ↔ hub drift" anti-pattern told a *human* to diff the two before authoring a fresh fix,
  but nothing enforced it, so a worker could burn a full session rediscovering a fix that was
  one `/shiploop:update` away.

  Before dispatch, the gate reads the ticket's `Where:`/`Files:` line and, for each live path it
  names, asks whether the hub is ahead on that exact file. **The direction test is the whole trick:**
  `live != tpl` proves the two sides disagree but says nothing about who moved. `sync-templates.sh`
  already answers that — its marker records the harness commit the templates are synced through, and
  `--paths` lists the mirrored files this workspace changed since then, i.e. unported *local* work.
  So differs-and-in-`--paths` means the workspace is ahead (spawn normally), while
  differs-and-not-in-`--paths` means the hub is ahead (surface it instead). Reusing
  `sync-templates.sh` rather than re-deriving the live↔template mapping also inherits every exclusion
  it already encodes, for free.

  Four load-bearing safety properties, each asserted by tests: it is **deterministic** (pure file and
  git reads — no LLM call, no network, no writes); it **can never mark a ticket resolved**, its only
  outcome being park-and-escalate, which is strictly weaker than what a worker could have done; it
  **fails open**, so anything unclear dispatches a worker exactly as before; and it is scoped to
  tickets naming mirrored mechanism paths, leaving an ordinary product backlog untouched.

  The codemod-detection half of the original proposal was **explicitly declined** rather than shipped
  half-safe: a false positive that "resolves" a ticket without fixing it is far worse than a missed
  optimization.

## 1.13.1 — 2026-07-26

The ticket-cadence release. Auto-filing stays — it is the mechanism that keeps a backlog grinding
without you. What changes is **when** it fires and **how coarse** it is.

The measurement that drove it, from one real 14-hour session: **23 tickets filed, zero requested by
the operator.** Eight were minted mechanically by `/resolve`'s post-PR sweep, two per worker report
(`resolve #341 (PR 598 opened); file #344/#345 from worker report`). The other fifteen were
volunteered mid-answer, inside replies to the operator's *discussion questions* — the operator asked
what a component did today and got an answer plus a new numbered ticket. When they pushed back —
*"it should all be in single 328, you can merge and rewrite"* — the correction was applied to that
one ticket and the next unprompted filing landed four minutes later.

Three defects, none of which require weakening auto-filing.

### Changed

- **Filing moved from the discussion turn to the bookkeeping checkpoint.** A discussion turn now ends
  with the finding, not with a new `## #N`. Filing happens where the harness already has a checkpoint
  — the Stop-hook sweep, `/resolve`, or an explicit "file this" — by which point the discussion has
  decided what the item actually IS.

  Filing mid-discussion pre-empts that decision twice over: it hijacks a thread the operator opened
  in order to *think*, and it hands a half-formed gap to a future governor run as authorized work.
  That second half is the real cost — in this harness, filing and authorizing are the same act, so
  every reflexive ticket silently widens what runs unsupervised later.

- **Consolidation is the default; a new number is the exception.** Before minting `## #N`, fold the
  finding into the nearest OPEN ticket — rewriting that ticket's body is expected, not a compromise.
  A new number is earned only when the work is independently dispatchable: a different repo/area, or
  something a worker could ship without touching the other ticket. The rule of thumb that ships in
  the seed context: **two tickets one worker would fix in one PR should have been one ticket**, and
  several findings out of one discussion are usually one ticket.

  This binds `/resolve`'s worker-report sweep hardest — one consolidated entry per report, not two
  thin ones. Fragmentation there is not cosmetic: each thin ticket is a separate future governor
  dispatch, so a split queue costs real worker spawns to ship the same change.

- **A filing correction is session-durable.** When the operator rejects a filing decision ("that
  should all be one ticket", "don't file that, let's discuss it"), that is now a standing constraint
  on every later filing in the session, recorded where compaction cannot drop it — not a one-off edit
  to the ticket in hand. The Stop-hook sweep restates it at the checkpoint.

Touches `templates/seed/CLAUDE.md` (rule 4), `templates/hooks/ticket-sweep-reminder.sh` (the
blocking sweep text), and the `/resolve` + `/investigate` commands in both the plugin and the
scaffolded-workspace copies. Behavior-only: no script logic changed, and the govern suite is
unaffected.

## 1.13.0 — 2026-07-26

The context-hygiene release. Where 1.12.0 attacked how many workers you run and what they collide
with, this one attacks what a single worker carries on every turn.

The measurement that drove it, over 35 real worker sessions: the system-prompt prefix is **re-read on
every turn**, and totals **~23% of a session's tokens**. Measuring only the one-time cache *write*
puts it near 0.2% — that is the wrong number, and it is the easy mistake to make. Median session
output was ~17.4k tokens against a mean session total of ~7.2M, so output discipline compounds:
anything a worker doesn't write is also something it never re-reads on a later turn.

A note on units, unchanged from 1.12.0: on a subscription plan the binding constraint is quota and
wall-clock, not dollars.

### Added

- **`--exclude-dynamic-system-prompt-sections` on the worker spawn.** Per-machine sections (cwd, env
  info, memory paths, git status) move out of the system prompt and into the first user message, so
  concurrent workers in different worktrees can share one cached prefix instead of each building a
  private one. `GOVERN_EXCLUDE_DYNAMIC_PROMPT=0` opts out.

  **The size of this win is not yet measured.** Turn-1 cache reads recur identically across unrelated
  tickets, which means a deterministic block already caches across workers today — so the marginal
  gain is only over the genuinely dynamic sections, and may be small. It ships on by default because
  it is free and safe, not because a number justifies it.

- **A bounded capability probe** (`GOVERN_EDP_PROBE_TIMEOUT_S`, default 5s). The flag above is passed
  only if the installed `claude` advertises it in `--help`, probed once per run and cached. On an
  older CLI the flag is omitted with a warning and the run continues.

  This guard matters more than the flag it guards. An unrecognized flag makes `claude -p` exit at
  argument parsing with a plain-text error, which the run loop cannot distinguish from an ordinary
  ticket failure — so shipping a new flag unguarded would kill every worker on a fleet running an
  older CLI and present as N indistinguishable failures. The probe treats a timeout as unsupported,
  so a `claude` wrapper that hangs on `--help` cannot hang the spawn.

- **`--forward-subagent-text` is locked out** by a source-scan assertion. It forwards sub-agent text
  and thinking into the parent — the opposite of the bounded-return contract below — so the suite now
  fails if it is ever introduced.

### Changed

- **Worker prompt: output discipline.** A conciseness directive scoped to prose, summaries, and PR
  bodies — explicitly *not* to doing less work, since a worker that under-delivers to save words is a
  failed ticket and costs far more than it saves. A delegation **floor** opposite the existing ceiling
  ("don't delegate what you could finish in a few tool calls," because each sub-agent re-establishes
  context from scratch). And a return contract for sub-agents that cuts filler but forbids
  compressing code, commands, file paths, error text, or exact numbers.

### Upgrade notes

Nothing to do. Both new behaviours are on by default and degrade safely: `GOVERN_EXCLUDE_DYNAMIC_PROMPT=0`
disables the flag, and an older `claude` simply never receives it.

If you maintain your own copies of `templates/govern/test/*`, note that any test driving a fake
`claude` stub now needs `_GOVERN_EDP_SUPPORTED=1` in its env. A probe that invokes `$claude_bin`
otherwise consumes an invocation from stubs that don't implement `--help` — which is exactly how this
release's first CI run went red.

### Still not here

Automatic model/effort right-sizing remains unbuilt. A ticket's `Model:`/`Effort:` fields are still
the only thing that sizes a worker, and a ticket naming neither runs at `GOVERN_WORKER_MODEL`
(`opus`).

Hook-based output shaping was investigated and ruled out. A `PostToolUse` hook does fire and does
receive the real tool response in `claude -p` mode, but returning `updatedToolOutput` has no effect
on what the model sees (measured on CLI 2.1.220, reproduced twice). Bash-output capping and read
dedup are unbuildable on that path until that changes. The delivery path is proven and waiting:
`--settings <file>` plus `--setting-sources user` gives a worker exactly the hooks you choose with no
project-hook leakage.

## 1.12.0 — 2026-07-25

v1.11.x shipped the *mechanism* for parallel execution; this release ships the things that make a
parallel run safer: non-colliding workers, bounded context growth, and a refusal to waste a whole
fan-out on a broken baseline.

Everything here was sized against measured telemetry rather than argument. The two numbers that
drove the priorities:

- **Cache *writes* are ~32% of cost on ~4.8% of tokens** — writes price roughly 12.5x reads. Anything
  that keeps junk out of context is therefore paid for twice: once at write price immediately, and
  again on every subsequent turn at read price.
- **~16,500 new tokens are cached per turn**, against an average re-read context of ~130k tokens per
  turn. Context growth, not prompt size, is what a long worker session actually spends.

A note on units: on a subscription plan the binding constraint is **quota and wall-clock**, not
dollars. Improvements below are described in tokens and turns for that reason.

### Added

- **Locality batching** (#92), **opt-in**. When enabled, eligible tickets are partitioned into
  disjoint groups by the files they touch and one worker handles a whole group, so `--parallel=N`
  means N *groups* rather than N tickets. Two effects: concurrent workers stop colliding on the same
  file, and a group pays discovery — repo layout, conventions, the ~15k-token session-start cache
  write — **once** instead of once per ticket.

  **It is OFF by default.** `GOVERN_BATCH_MAX` defaults to `1`, which is exactly the previous
  one-ticket-per-worker behavior; set it above 1 in `scripts/lib/workspace.sh` to enable grouping.
  The conservative default is deliberate: grouping keys off a locality heuristic that has not yet
  been exercised on a real backlog, and a bad key would put unrelated work in one worker. Raise it
  once you have watched it group a run you can inspect.
- **Base-branch CI guard** (#95). The run-start preflight refuses to dispatch workers onto an
  unambiguously CI-red base branch. Measured motivation: two tickets in one wave each burned a full
  worker session producing correct code that could never go green, because the base was red at
  dispatch — under parallel-by-default a red baseline wastes the *entire* fan-out, not one ticket.
  Fail-**open** by design: absent CI, no auth, in-progress runs, and API errors all proceed exactly
  as before, so a fleet with no checks is unaffected. `GOVERN_SKIP_BASE_CHECK=1` opts out — for
  example when the ticket being worked *is* the CI fix.
- **Sizing decision recorded beside the cost** (#93). `ticket-history.jsonl` rows now carry `model`,
  `effort`, and `attempt` alongside the tokens and cost already logged, and usage is no longer lost
  on killed attempts. Previously you could see what a ticket cost but not which tier produced it,
  which made the data unlearnable — failures, the rows most worth studying, were also the ones
  most often missing usage.

### Changed

- **Worker context discipline** (#91). Three additions to the worker prompt, all targeting context
  growth: verbose commands are redirected and inspected in bounded slices rather than dumping full
  build/test output into context; every delegated subagent must be given an explicit **return
  contract** (an unbounded child reply defeats the delegation it was supposed to pay for); and local
  validation is scaled to the diff, so a docs-only change no longer triggers a full suite run whose
  output floods the session. The read path was already covered in v1.11.0 — the *run* path, which is
  the common case, was not.
- **Evidence-based retry escalation** (#94). A failed attempt is classified by failure signature
  instead of unconditionally re-betting at `GOVERN_WORKER_MODEL`. A CI failure caused by
  environment/portability retries at the **same** tier with the failing log injected; running out of
  token budget while still exploring means scope was underestimated and escalates; infrastructure
  errors retry identically without escalating at all. An unrecognized signature falls back to the
  previous escalate-always behavior.
- **Workers no longer load the slash-command surface** (#96). `--disable-slash-commands` keeps it
  out of a worker's baseline context; `GOVERN_WORKER_SLASH_COMMANDS=1` opts back in.

  Recorded so nobody retries them: `--allowedTools` does **not** shrink the prefix (it gates
  permission, not loading), and `--bare` fails without explicitly re-provided context and also skips
  hooks and LSP, so it is not a drop-in.

### Upgrade notes

Parallel execution remains the default from v1.11.1 (`GOVERN_PARALLEL_DEFAULT`, fallback 4), and
`--serial` still opts out per run. With locality batching, that default now fans out over disjoint
groups, so concurrent workers are substantially less likely to conflict than in v1.11.1.

### Still not here

Automatic model/effort right-sizing remains unbuilt — an unpinned ticket still runs at
`GOVERN_WORKER_MODEL` (default `opus`), and `GOVERN_WORKER_EFFORT` is inert unless set. A scout pass
that measures ticket scope and selects both knobs is tracked but deliberately not in this release:
tier selection mostly shifts list-price cost between models, and on a subscription plan its effect
on the binding constraint — quota — is far smaller than the raw price spread suggests.

## 1.11.1 — 2026-07-25

**Behavior change on upgrade — read this before updating.** Parallel backlog execution is now
genuinely the default. A workspace that has never set `GOVERN_PARALLEL_DEFAULT` goes from **one**
worker to **four concurrent** workers on its next plain `run-loop.sh` / `/govern` run. That
multiplies how much is in flight at once — it does not make any single ticket cheaper. If you are
rate-limited, or want a smaller blast radius, set `GOVERN_PARALLEL_DEFAULT=1` in
`scripts/lib/workspace.sh`, or pass `--serial` for a single run.

### Fixed

- **`GOVERN_PARALLEL_DEFAULT` was never actually wired, so 1.11.0 shipped serial.** The 1.11.0 notes
  stated twice that parallel execution was the default. That was wrong: `run-loop.sh` fell back to
  `1`, the seed template set `1`, and `--parallel=1` is documented as identical to `--serial`. Every
  1.11.0 install — new or upgraded — still worked one ticket at a time unless the operator passed
  `--parallel` by hand. The headline behavior of that release was inert. This release makes the
  claim true.

  The fallback in `run-loop.sh` (not just the seed template) is the load-bearing part:
  `/shiploop:update` deliberately **preserves** a workspace's `scripts/lib/workspace.sh`, so an
  already-installed fleet can never pick up a new default from a template bump. The fallback is the
  only path that reaches them.

### Precedence (unchanged)

An explicit `GOVERN_PARALLEL_DEFAULT` always wins over the fallback — including `=1`, which remains
the way to say "sequential, permanently". `--serial` opts out of any single run, and `--parallel=N`
still beats the env knob. Naming exactly one ticket stays sequential; there is nothing to fan out.

### Note on a reversed invariant

`test-run-loop-multi-target.sh` previously asserted that an unset knob stayed sequential, on the
principle that *"a template bump must never change an existing workspace's run shape."* That
assertion has been deliberately rewritten rather than removed, and the reasoning recorded inline.
The trade is explicit: silent-upgrade safety was given up so that already-installed fleets actually
receive parallel execution. Per-run and per-workspace opt-outs are preserved.

### Still not in this release

Parallel workers do **not** yet avoid collisions — two tickets touching the same file can be worked
concurrently and produce conflicting branches. Nor is model/effort right-sizing automatic: an
unpinned ticket still runs at `GOVERN_WORKER_MODEL` (default `opus`), and `GOVERN_WORKER_EFFORT` is
inert unless set by hand. Both are tracked and land in 1.12.0.

## 1.11.0 — 2026-07-25

The harness now applies its own orchestration doctrine to the
**worker** session — where ~98% of a run's tokens are actually spent — instead of only to the
operator session. Adds two independent sizing knobs (model tier and reasoning effort), a
per-attempt token ceiling, and makes parallel backlog execution the default.

Motivating measurement: a resolved ticket was a ~22M-token worker session that was **98% cache
reads** — i.e. ~200+ turns of a context that grew all session, inside one monolithic agent that
explored, edited, built, tested and PR'd without delegating anything. The starting prompt was only
~7k tokens, so cost was turn count × accumulated context, not prompt size or model tier alone.

### Added

- **ROUTER POSTURE in the worker prompt** (#82). The per-ticket worker now delegates reconnaissance
  — multi-file investigation, sweeps, log reading — to cheap subagents and keeps only the verdict,
  with explicit child model-sizing guidance (haiku = mechanical/extract/lookup, sonnet =
  search/investigation, inherit only for judgment). Hard rule: **delegate reconnaissance, never
  delegate the commit, the PR, or the report write** — reconciled with the pre-existing constraint
  that a subagent runs under a restrictive policy and cannot persist the evidence report.
- **Per-attempt token budget** (`GOVERN_WORKER_MAX_TOKENS`, #84). Previously the only ceiling on a
  worker was a 3600s wall clock, so a wandering attempt could burn tens of millions of tokens before
  anything stopped it. Exceeding the budget hard-kills the process tree and records a **distinct
  `budget-exceeded` outcome** — deliberately not `timeout`, because "ran out of room while still
  exploring" is the signal an escalation policy needs. Default `0` (unlimited) preserves existing
  behavior.
- **Reasoning effort as an independent sizing knob** (`GOVERN_WORKER_EFFORT`, ticket `Effort:` field,
  `file-ticket.sh --effort`, #86). Model tier and reasoning effort are separate controls; the harness
  previously set only the tier, leaving no rung between "sonnet" and "opus at several times the price
  on the dominant cache-read line". Effort is raised before tier, so it is the first rung on an
  escalation ladder. Unset means no flag is passed at all — no invented
  default.
- **Full-driver parallel backlog mode** (`--parallel[=N]`, `--serial`, `GOVERN_PARALLEL_DEFAULT`,
  #87). Children run the **whole backlog loop** rather than a single explicit ticket, which is what
  keeps the governor's gates alive: a child handed one explicit ticket is indistinguishable from an
  operator typing `run-loop.sh <N>` and silently inherits every explicit-target bypass — the
  dependency gate, the cross-driver re-verify, and the failure-streak circuit breaker — and can never
  reach the periodic supervisor.

### Changed

- **Supervisor reviews run history incrementally** (#83). Each pass previously re-sent the entire
  `state.jsonl` plus up to 500 lines of open ticket blocks; at the default cadence a 20-ticket run
  paid that four times over steadily growing input. Now each pass reads only what was appended since
  its own previous pass, carrying its prior verdict forward as the compressed summary of everything
  before — lossless, without the re-send.
- **Supervisor tail flush + one whole-run review under parallel** (#89). With N concurrent drivers
  each tracking its own review counter, the periodic supervisor's effective global cadence loosened
  by roughly the fan-out factor — a 12-ticket run split across 4 drivers could fire it zero times
  where a sequential run fired it twice — and no supervisor ever saw the run as a whole.
- **Worker prompt hygiene** (#85). The ticket block moved to the end of the prompt so the stable
  boilerplate forms a cacheable prefix; the redundant instruction to re-`Read` the already-auto-loaded
  root `CLAUDE.md` was dropped; duplicated validate-locally and branch-naming rules collapsed to one
  authoritative mention each.

### Fixed

- **Dependency scan anchored to the declared marker line** (#88). `govern::ticket_deps` harvested
  `#N` references out of ordinary prose, so a ticket that merely *mentioned* other tickets could
  become hard-gated on them by the pre-spawn dependency gate. Now only the line that actually starts
  with the `**Depends on:**` marker is read.
- **Run-start reconcile runs once per run, not once per driver** (#90). With parallel execution on
  by default, every child driver independently re-ran the whole run-start preflight — including a
  `git fetch`/rebase/push against the same meta checkout, serialized by nothing (the bookkeep lock
  covers only `tickets.md` edits). The exposure predates this release — the hand-launched
  multi-terminal recipe had the identical property — but parallel-by-default moved it from
  occasional to routine.

### Upgrade notes

- **Parallel execution is now the default.** `GOVERN_PARALLEL_DEFAULT` in `scripts/lib/workspace.sh`
  sets per-workspace concurrency; `--serial` opts any single run back out. Runs that depend on a
  strict sequential pick ORDER should pass `--serial` explicitly.
- `GOVERN_WORKER_MAX_TOKENS` and `GOVERN_WORKER_EFFORT` both default to preserving existing
  behavior (unlimited / no effort flag), so upgrading changes nothing until you set them.

## 1.10.0 — 2026-07-19

The validation-sink relocation release: the governor-owned validation sink moved out of the
co-tenant `.claude/context/` namespace to a dedicated `.claude/shiploop/validation/`, plus a
hand-port of the live-forward governor mechanisms from the reference instance.

### Added

- **Live-forward governor mechanisms ported from the reference instance** (#387 hand-port). The
  automated porter escalated because the drift is bidirectional — the templates are ahead on some
  files while the reference instance carries forward-improvements interwoven in the same files — so
  this is a surgical per-mechanism port: additive, genericized, and scoped to the listed mechanisms
  only (the template-only `harness_repo_slugs`/`is_harness_repo`/`harness_pr_verify` are preserved).
  - **Single `GOVERN_PROTECTED_PATTERNS` SSOT** in `common.sh` — self-apply and improve-triage now
    source it instead of each carrying its own list. Adds `_ndjson_validate`, and the escalations
    parser now requires the `— ` title separator and jq-validates every emitted object, so a `### #N`
    body reference no longer starts a spurious entry.
  - **`govern::sync_port_collision_tickets`** — excludes tickets touching a file that has an OPEN
    sync-port escalation; wired into `select-ticket.sh`.
  - **Implicit ticket dependencies** — `ticket_deps` now honors a blocker's `**Blocks:** #N` line,
    plus `govern::prose_dep_warnings`; wired into `lint-tickets.sh`.
  - **`govern::pull_rebase_autostash`** — recovers the rc-0-but-unmerged overlapping autostash-pop
    wedge; call sites switched in `commit_meta_to_main` and `govern-bookkeep.sh` (pre-edit sync +
    push-CAS retry).
  - **Co-tenant-safe commits** — `preflight-main.sh` and `escalations-apply-answers.sh` commit ONLY
    governor paths via pathspec, never a bare `git commit` that could sweep co-tenant staged WIP.
  - **`scaffold.sh` settings-merge is now per-hook** — each hook is checked and appended
    individually per event, so a newly-introduced hook (e.g. `validations-pending-hook.sh`) lands on
    an existing install even when a sibling hook is already wired (previously the whole event was
    skipped). Still idempotent.
  - `spawn-worker.sh` PR footer prefix → "🤖 shipped by".
  - Coupled tests ported alongside: `test-escalation-body-ref`, `test-lint-prose-deps`,
    `test-bookkeep-overlap-autostash-pop`, `test-select-ticket`, `test-pending-waits`,
    `test-update-channel`.

### Changed

- **A parallel run performs the run-start reconcile exactly once, not once per driver.** The run-start
  block — `escalations-apply-answers.sh` → `escalations-emit-pending.sh` → `preflight-main.sh` →
  `externalize-low-tickets.sh`, plus the NA-skip streak bookkeeping — is whole-run state
  reconciliation against the **one** shared meta checkout, and `preflight-main.sh` does
  `git fetch` / `pull --rebase` / `push` on it. Since parallel became the default, the orchestrator ran
  that block and then spawned N full backlog drivers that each re-ran all of it against the same
  checkout, concurrently: nothing serialized them (the bookkeep lock only covers `tickets.md` edits),
  and `GOVERN_PARALLEL_STAGGER_S` only narrowed the collision window. The orchestrator already
  reconciles once while holding the single-run lock, so each child is now spawned with a new
  **internal `--orchestrated` flag** and skips the block, logging one auditable
  `run-start reconcile: skipped` line. One reconcile per run is both correct and cheaper; a
  `--serial` / top-level driver is unaffected (it still reconciles itself), and the stagger stays for
  what remains genuinely concurrent (selector + claim locks + worktree creation). Never pass
  `--orchestrated` by hand — a driver run with it reconciles nothing. New test
  `templates/govern/test/test-parallel-run-start-reconcile.sh` locks it against a **real**
  origin-backed checkout: one `preflight: published` line + one skip line per child + `origin/main`
  actually reconciled on a 2-driver fan-out, the serial baseline still reconciling, and — under an
  enter/exit-recording preflight stub — exactly one entry and **zero overlaps** across a 3-wide
  fan-out (pre-fix: one entry per driver, with a recorded overlap).

- **The supervisor no longer skips a driver's tail, and a parallel run now gets one whole-run review.**
  `GOVERN_SUPERVISOR_EVERY` counts resolved tickets *per driver* (`since_review` is a shell variable in
  each driver process), so a driver that ends holding 1..`SUP_EVERY`-1 unreviewed resolves never
  reviewed them. Sequentially that tail is a rounding error; under `--parallel` it was the whole run —
  a 12-ticket backlog split 3-per-driver across 4 drivers reached the periodic pass **zero** times,
  where the same 12 worked sequentially fired it twice, and no supervisor ever saw the run as a whole
  (each child reviews only its own run dir). Two out-of-loop passes close both gaps:
  - a **run-tail flush** — one pass per driver at end-of-loop when `since_review > 0` (skipped on an
    infra/auth halt);
  - a **whole-run pool review** — one pass in the `--parallel` orchestrator over the *aggregated*
    `state.jsonl`, after every child is reaped.

  Both are **on by default** — this is a defect fix to an always-on mechanism, not a new lane, so a
  bump does change the review rhythm (and adds roughly one supervisor call per driver plus one per
  parallel run). **`GOVERN_SUPERVISOR_FLUSH=0` restores the previous periodic-only behaviour.** The
  per-driver cadence itself is deliberately unchanged: N drivers each firing every `SUP_EVERY` of their
  own resolves already totals ≈ K/`SUP_EVERY` passes over K tickets, so scaling the cadence down by the
  fan-out would over-fire by ~N× on a long run. Neither out-of-loop pass needs the in-loop verdict
  handling lifted out — at run-end only `concerns` are still actionable, since `skipThisRun` /
  `attemptNext` / `waitForMerge` / `halt` all steer a selection loop that has already finished. New
  test `templates/govern/test/test-supervisor-cadence-parallel.sh` pins the counts (sequential 6 @
  `SUP_EVERY=5` → 2 passes; the same 6 across a 2-driver fan-out → 3, split-independently) and the
  `GOVERN_SUPERVISOR_FLUSH=0` opt-out. Rationale documented in `commands/govern.md`.

- **`--parallel` backlog mode now fans out into N FULL backlog drivers, plus a `--serial` flag and a
  `GOVERN_PARALLEL_DEFAULT` workspace knob.** Previously a `--parallel` backlog pull picked the top-N
  eligible tickets, ran one single-ticket child per ticket, and exited — so it worked at most N
  tickets per run, and each child (being handed one explicit ticket) took the same bypasses
  `run-loop.sh <N>` deliberately takes: the dependency gate (#119), the cross-driver re-verify, the
  #60 failure-streak auto-escalation, the periodic supervisor cadence and its `attemptNext` priority
  queue were all skipped or never reached. A backlog pull now spawns N children that each run the
  ordinary sequential loop over the whole queue, contending on the per-ticket claim lock — the
  "launch N terminals" recipe, automated — so every one of those mechanisms keeps working, and the
  run grinds the WHOLE backlog N at a time instead of stopping after N tickets. An explicit ticket
  SET still fans out one single-ticket child per named ticket (unchanged).
  - `--serial` (alias `--no-parallel`) forces one-at-a-time. A resolved cap of 1 from ANY source
    (`--parallel=1`, `GOVERN_PARALLEL=1`, the knob) now collapses to the sequential driver instead of
    an orchestrator-of-one, which in backlog mode would have pulled a single ticket and quit.
  - `GOVERN_PARALLEL_DEFAULT` (new, `scripts/lib/workspace.sh`, **default `1` = sequential**) sets
    the concurrency of a plain `run-loop.sh` with no flags. Existing workspaces are unaffected until
    they set it; `N > 1` costs N× the spend, so it is a deliberate opt-in. Precedence is `--serial` ›
    `--parallel=N` › bare `--parallel` › `GOVERN_PARALLEL=N` › `GOVERN_PARALLEL_DEFAULT`.
  - **Fork-bomb fix:** children are now spawned with `--serial` and a cleared `GOVERN_PARALLEL`.
    Under `GOVERN_PARALLEL=4 run-loop.sh` a child inherited the env, resolved to parallel mode for
    its own ticket, became an orchestrator and spawned a grandchild — unbounded, and reachable on the
    shipped code.
  - The orchestrator now folds every child's `state.jsonl` rows into its OWN run dir and emits the
    same canonical `DONE — resolved=… parked=…` line the sequential path ends on, so a run dir stays
    the single place to read what a run did regardless of fan-out shape.
  - Backlog fan-out is sized to the eligible ticket count (never 4 drivers for a 1-ticket queue) and
    launches are staggered by `GOVERN_PARALLEL_STAGGER_S` (default 2s) so N drivers don't run the
    run-start git preflight against the same meta checkout in the same instant.
  - Coverage: `test-run-loop-multi-target.sh` gains the full precedence matrix, the "5 tickets at cap
    2 → all 5 processed" whole-backlog proof, and the full-driver fan-out assertion.
  - Note the hard bounds (`GOVERN_MAX_TICKETS`, `GOVERN_MAX_BAD_STREAK`, `GOVERN_MAX_RUNTIME`) are
    PER DRIVER, so a parallel backlog run's ceiling is N × `GOVERN_MAX_TICKETS`. It still always ends.

- **Validation sink relocated to `.claude/shiploop/validation/`.** The flow registry
  (`flows.md`), its evidence tree (`evidence/`), and the #252 promoted validation summaries now all
  live under `.claude/shiploop/validation/` instead of the root-level `validation/` + the co-tenant
  `.claude/context/validation/`. This keeps the governor-owned, git-tracked sink outside the
  `.claude/context/` namespace a co-tenant tool (e.g. vibelab) may sweep, so a governor commit no
  longer needs a per-path exclusion to avoid clobbering co-tenant WIP.
  - Every citing mechanism was repointed: `govern/lib/flows.sh` (`FLOWS_FILE`/`FLOWS_EVIDENCE_DIR`
    defaults), `govern-bookkeep.sh` (summary promotion path), `spawn-worker.sh`, `flows-*.sh`,
    `doctor.sh`, the worker prompt, the Stop-hook sweep reminder, and `commands/flows.md`.
  - `lint-validation-refs.sh` now scans BOTH `.claude/context` and `.claude/shiploop` as citation
    sources and flags any surviving `.claude/context/validation/*.md` reference as dangling, so a
    stale ref after the move fails the Stop-hook lint rather than passing silently.
  - `scaffold.sh` seeds the registry at `.claude/shiploop/validation/flows.md` (seed source moved to
    `templates/seed/.claude/shiploop/validation/flows.md`).
  - **Migration:** an existing workspace converging past this version must `git mv` its sink once —
    see the one-time step in `/shiploop:update` (Phase 3).

## 1.9.0 — 2026-07-11

The durable-validation-runner release: the harness's first durable-job primitive (jobs that survive
session caps and structurally cannot orphan a billable resource), plus native parallel ticket
execution in run-loop, plus the one-pause setup interview.

### Added

- **Durable validation runner — core launcher + job substrate.** Long, billable validation flows
  (deploy → provision → verify classes, 45-60 min) can now run as durable jobs:
  - `templates/govern/run-validation.sh` — `setsid`-detached launcher: returns a job-id
    (`val-<flowid>-<ts>`) immediately, exports `VAL_JOB_ID` so every deploy the flow creates is
    name-tagged, enforces a `GOVERN_VAL_TIMEOUT` wall cap (kills the job's process group and writes
    terminal `ERROR` — durable ≠ immortal), and prunes terminal job dirs on a retention window.
  - `templates/govern/lib/valjob.sh` — the substrate the runner and future fleet supervision share:
    a `deploys.jsonl` manifest written *before* provisioning (a box is trackable even if the job
    dies one line later), a runner-owned heartbeat (~30s, process liveness — not script
    cooperation), a sticky reap-tombstone check at every phase boundary (tombstoned job → terminal
    `ABORT`, touches nothing), and a deterministic orphan verdict exposed as data for the
    workspace-wired `GOVERN_DEPLOY_SWEEP_CMD` — the hub never closes resources itself. (#76)
- **Pending-results delivery + live-jobs surface.** A job's terminal record appends an atomically
  written pending-result entry consumed exactly-once (bookkeep mutex) by any of three readers — the
  governor supervisor, the SessionStart hook, or `flows status` on demand — so result delivery never
  depends on a governor happening to be live when the job finishes. The live surface lists job-id,
  phase, deploy-ids, and heartbeat age. (#78)
- **`govern::flows_stamp` terminal-verdict entry point.** The runner deterministically stamps
  `validation/flows.md` (Status / Validated repo@sha pins / Evidence pointer / Env) through
  `cas_edit` under the bookkeep mutex — safe against a concurrent governor run writing the same
  registry. (#75)
- **run-loop ticket sets + `--parallel[=N]`.** `run-loop.sh 152 153 154 155` now works — multiple
  numeric args previously kept only the LAST one silently — and `--parallel` fans the target set
  out over N concurrent single-ticket drivers on the existing per-ticket claim-lock + bookkeep-mutex
  machinery (`GOVERN_PARALLEL` is the env equivalent; the flag wins). (#73)
- **Workspace README generated on setup** — new workspaces get a landing page describing the
  harness layout.
- **`worktree:new --base <branch>`** + tolerance for a forwarded `--` from PM arg-passing. (#71)

### Fixed

- **Flow-block parser, lint, and Stop hook are comment-aware.** `govern::flow_ids` no longer parses
  `## <id>` headings inside multi-line `<!-- -->` HTML comments — the scaffolded example flows were
  linted as real flows, their placeholder globs tripped the zero-match FAIL, `flow_set_field`
  mutated `Status:` *inside* the comment blocks, and the Stop hook blocked every session end with a
  misattributed missing-evidence message. Regression tests cover the parser, the lint, and the Stop
  hook path. (#74, #77)
- **Harness PR adoption under `set -e`** — `collect_ticket_prs`' harness re-scan no longer aborts
  callers; duplicate-ticket flagging hardened. (#74)
- **Worker PR footer** now reads "PR shipped by shiploop".

### Changed

- **Driver-context hygiene is a documented anti-pattern.** The driver session never reads product
  source — it dispatches fixes to workers and relays verdicts (seed `CLAUDE.md` + `SKILL.md`). (#72)

- **Setup interview: ONE pause instead of six.** A live wrap-in-place onboarding paused six separate
  times over ~8 minutes (proceed? → config batch → more config → mid-wrap `NEEDS-CONFIRM` → remote?
  → install?), forcing the operator to babysit the run. `/shiploop:setup` now follows an explicit
  interview doctrine: detect EVERYTHING first (repos, ports, dev commands, org, root PM, worktree
  base, repo visibility), surface every wrap confirm-item up front via the new read-only
  `wrap.sh --preflight` mode, then ask everything in a SINGLE batched `AskUserQuestion` call — and
  run to completion without pausing. The root-remote choice, `install + doctor`, the starter ticket,
  and auto-externalization are all collected in that one batch; wrap.sh exit-5 mid-run is now a
  "should not happen" fallback rather than a guaranteed stop. Phase Z gains a `Decisions:` recap line.

- **Setup machine time: one-shot detection + sonnet.** Excluding user-wait, the same onboarding
  spent ~7 min on model round-trips vs ~30 s in actual tool execution — a bash probe per detected
  value (port, lockfile, org, visibility…) each costing a full opus turn. Detection is now ONE
  deterministic call (`templates/lib/detect-inputs.sh`, below) and setup.md's frontmatter drops
  from `model: opus` to `model: sonnet` — justified because every judgment-heavy step is delegated
  to guarded scripts (detect-inputs.sh, `wrap.sh --preflight`/`--yes`, scaffold.sh) with explicit
  exit codes, leaving the command pure orchestration.

### Added

- **`govern::flows_stamp` (durable validation runner, spec §5).** A runner-facing entry point over
  the existing `govern::flows_stamp_from_report`: takes a flow id, a settled terminal verdict
  (`PASS`/`FAIL`), and a `{pr, prs, validation}` record — translates `PASS`→resolve / `FAIL`→gate-park
  and reuses every existing guard (never-overwrite-fresher, ancestor-verify + squash-merge
  substitution, PII-park, evidence promotion under `validation/evidence/`, `cas_edit` under the
  bookkeep mutex) verbatim. `ABORT`/`ERROR` refuse to stamp (rc 1) — they carry no settled verdict
  and route to the pending-results escalation path instead. Lets the durable validation runner
  (once its job substrate lands) stamp the registry directly from a job's terminal record with no
  report.json/ticket-resolve context required. Covered by the new
  `test-flows-stamp-terminal.sh` (PASS/FAIL mapping, ABORT/ERROR refusal, exact-block isolation in a
  multi-flow registry, and a stamp racing a concurrent registry edit through the real CAS-retry path).
- **`detect-inputs.sh` (one-shot interview defaults).** Emits every setup default in a single
  call — `root_pm`, `worktree_base`, `org`, one `repo=<name>|<port>|<cmd>|<visibility>` line per
  sub-repo (ports de-collided to stable distinct values, dev command from lockfile/Makefile/
  Cargo.toml/go.mod signals, visibility `unknown` when `gh` is absent), plus a ready-to-pass
  `repos_spec=`. Setup-time tool like wrap.sh (templates/lib/, not installed into workspaces).
  Covered by the new `test-detect-inputs.sh` (19 assertions: collisions, lockfile signals,
  origin-vs-folder naming, arg errors).
- **`wrap.sh --preflight` (read-only).** Runs only the preflight checks — same exit codes (0/3/4/5)
  and the same `NEEDS-CONFIRM[--confirm-x]` lines, nothing moved or written; only `--name` required.
  This is the seam that lets setup fold every confirm-item into its single upfront interview.
  Covered by a new section 7 in `test-wrap-in-place.sh` (exit 5 list / exit 0 untouched-layout /
  hard-refusal and collision surfacing).

## 1.8.0 — 2026-07-08

The public-surfaces release: what outsiders see of a shiploop-run repo is now deliberately curated. Neutral `sl-<12hex>` branch names and zero internal ticket-ids on public-repo PRs (guards fully intact for private repos), and the externalization lane no longer publishes on your behalf — eligible tickets stage into a review queue behind ONE approve-all / decide-later / move-back questionnaire, with `Externalize: never` as a permanent per-ticket veto. Plus the five README staleness fixes.

### Added

- **Public-repo PR hygiene (no internal ticket-ids on public PRs).** On a repo that is public, a
  worker now names its branch with a neutral, deterministic `sl-<12hex>` token (`govern::neutral_branch`)
  instead of `ticket-<N>`, and is instructed to keep the internal ticket id out of the PR title, body,
  and commit subjects — an outsider can no longer infer a private tracker from the branch name. The
  neutral name is a stateless function of the ticket number, so the governor still discovers, tracks,
  and merges the PR (`find_pr`/`find_all_prs` match it alongside `ticket-<N>`). Repo visibility is set
  explicitly by the new **`GOVERN_PUBLIC_REPOS`** knob (space-separated short names; wins over
  detection) or auto-detected via `gh repo view` (cached once per run); a lookup failure is treated as
  **private** so an API hiccup never changes a private repo's branch mechanics. The three-factor
  auto-merge guard accepts the neutral branch **only** for public repos — the private-repo branch
  pattern is unchanged, so the guard is never weakened — and the `.githooks/pre-push` sanctioned-branch
  check accepts `sl-<12hex>` under `GOVERN_RUN`. The existing PR title/body scrub remains the
  unconditional backstop for both cases.
- **Externalization review gate (staged, operator-approved).** The externalization lane no longer
  auto-files public issues. Each run now **stages** eligible Low tickets out of `tickets.md` into
  `queue/tickets-externalize-review.md` and files ONE escalation questionnaire (Kind:
  `externalize-review`, deduped so exactly one is ever open) with three dispositions: **approve-all**
  files every staged ticket as a public issue and de-stages it; **decide-later** leaves them staged and
  re-nudges next run; **move-back:&lt;ids&gt;** returns the listed tickets to `tickets.md` stamped
  `**Externalize:** never` (honored by `govern::externalize_candidates`, so they never re-stage) while
  the rest stay staged. Dispositions are wired through `escalations-apply-answers.sh` (mirroring the
  flows `kill` path): the tokens are added to `govern::norm_disposition` **last and kind-gated**, so the
  generic do-the-work/defer/mitigated lifecycle cannot regress, and the queue edits are published by
  apply-answers' single atomic commit. Idempotence + partial-failure heal (the `externalized.md` ledger)
  and dry-mode inertness are preserved. `externalize-low-tickets.sh` gains `--approve` / `--move-back`
  modes; `file_open_escalation` gains optional Kind + disposition-hint args; `record-escalation-answer.sh`
  accepts the new tokens.

### Fixed

- **README/SKILL staleness.** Documented `/shiploop:flows` in the Commands table and corrected the
  slash-command count (six → seven); added `GOVERN_AUTONOMY` and `WSP_PR_FOOTER` to the opt-in knobs
  list; rewrote the "Trust and cost" ladder to match `GOVERN_AUTONOMY`'s real mechanics (`observe` runs
  real workers that open **draft** PRs — distinct from the separate `--dry-run` flag — and `auto`
  requires both `GOVERN_AUTONOMY=auto` *and* `GOVERN_MERGE_REPOS` membership); corrected the Act 1
  `/shiploop:flows file` gate description (dry-by-default + `--yes`, `--max-deploys N`, and the
  `GOVERN_DEPLOY_SWEEP_CMD` precondition on batch modes — not a generic "spend cap"); fixed the seed
  Components row (`CLAUDE.md`/`learnings.md` install at the workspace root, `tickets*.md` under
  `queue/`, `flows.md` under `validation/` — not all under `queue/`). Mirrored the `GOVERN_AUTONOMY`
  fix into `SKILL.md`'s governor section.

## 1.7.0 — 2026-07-07

The onboarding release: run setup inside your existing repo and shiploop wraps it in place — no empty-parent ritual. The transform is a single trap-guarded script with fail-closed preflights (linked worktrees, absolute git configs, escaping symlinks, cloud-sync roots), a manifest-based undo written before anything moves, and byte-identical post-move verification.

### Added

- **Wrap-in-place setup.** `/shiploop:setup` run *inside* an existing git repo now offers to wrap it
  in place instead of demanding the empty-parent ritual: the repo's contents move into a subfolder
  (`<name>/`) of the same path and the shiploop workspace scaffolds where the repo used to be, so the
  path you `cd` into stays stable (shell history, IDE recents, and Claude Code's path-keyed session
  identity all survive). Quickstart is now literally `cd your-project && /shiploop:setup`; the
  fresh-folder flow is demoted to the multi-repo / clean-start variant.
  - The transform is ONE trap-guarded script (`templates/lib/wrap.sh`) invoked in a single call —
    never a model-driven sequence of moves. Preflight is entirely fail-closed (clean tracked tree; no
    in-progress merge/rebase/cherry-pick/bisect; `.git` must be a directory; no linked worktrees; no
    stranding absolute-path git config — `core.worktree`/absolute `core.hooksPath`/`includeIf gitdir:/abs`,
    incl. submodule configs, read RAW so a poisoning `core.worktree` can't hide; escaping root symlinks;
    single-filesystem + cloud-sync guard; nested-repo guard; pre-existing wrap-artifact guard;
    case-insensitive name-collision; live-writer + `git maintenance` warnings). The move is rename-only
    (never copy), enumerated explicitly (never `mv * .*`), and verified **byte-identical** afterwards
    (HEAD, branch, `git status --porcelain` snapshot, and submodule SHAs). A `trap` rolls the layout
    back on any failure or `SIGINT`, and a manifest-based `.wrap-undo.sh` (written first, removed only
    after the full end-to-end verify) reverses even a completed scaffold without clobbering the user's
    same-named files.
  - Setup entry now dispatches on `wrap.sh --detect` (six-row table: fresh / upgrade / wrap /
    refuse-gitfile / refuse-below-root / refuse-bare). New shared interview additions in both modes:
    the autonomy rung (`GOVERN_AUTONOMY`: observe / pr-only / auto), "what else belongs to this
    product?" extra-repo cloning, and opt-in auto-externalization when a registered repo is public.
- **`doctor` + `config-check`: "root has no remote" is now a first-class status line** — a
  wrap-in-place scaffold that skips creating a root remote silently disables the governor's CAS ticket
  pushes and cross-driver ticket sync, so both surfaces call it out (config-check also exposes
  `root_remote` in `--json`) instead of burying it.

## 1.6.0 — 2026-07-07

The self-maintenance release: a full-harness adversarial audit fixed 23 findings across the sync, update, and governor mechanisms (remediation batches — N1–N17, K1–K6), a new **validation-flow registry** landed end-to-end (`validation/flows.md` + verdict pipeline + staleness sweep + `/shiploop:flows` extract/list/file + long-horizon effectiveness gates and the kill loop, Phases 1–5), the contribution channel gained the **auto-fork funnel** (#45) and the queue-isolation rule (#46), and onboarding was rebuilt around time-to-first-magic: extract-first quickstart, the **trust ladder** (`GOVERN_AUTONOMY`: observe → pr-only → auto, new workspaces start pr-only), a starter ticket at setup, per-run cost transparency, and the opt-out PR footer. Nearly every change in this release was implemented, validated, and merged by the harness's own agent pattern.

### Added

- **push v2 — the auto-fork contribution funnel (#45).** `/shiploop:push` (via `sync-port.sh`) no longer
  dead-ends adopters without push access, and no longer strands the PR inside the operator's fork. The
  push + PR step now derives the access posture from **git + GitHub** (not workspace config): it reads the
  templates clone's `origin`, resolves the **canonical hub** as that repo's `parent` (falling back to
  `origin` when there is no parent), and checks push permission — so the PR **always** targets the real
  hub. Three postures: **direct-access** (push to origin, same-repo PR — historical, unchanged),
  **fork** (origin is the operator's fork → push there, open a **cross-repo** PR `<you>:<branch>` against
  the hub), and **plain-clone** (no push access → `gh repo fork --clone=false` creates the fork, the
  branch is pushed there, and a cross-repo PR opens against the hub — no manual fork step). GitHub
  un-resolvable (offline / non-GitHub remote) **degrades safely** to the historical direct-to-origin push;
  the fork funnel is taken ONLY on an affirmative no-push signal, never an unknown one. The real `git push`
  honors `GOVERN_NO_PUSH`. `commands/push.md` documents the three postures and drops the manual-fork
  precondition. New hermetic regression `templates/govern/test/test-sync-port-fork-funnel.sh` covers all
  four paths (direct / fork / plain-clone / unknown-perm) with gh+git stubs.
- **Flow-registry long-horizon + kill loop + capability adapters + passive evidence (validations feature,
  Phase 5 — the final phase).** Closes the effectiveness/deletion half of the design:
  - **Kill loop (INEFFECTIVE → TOMBSTONED).** `common.sh` `govern::norm_disposition` learns a `kill`
    disposition; `run-loop.sh` adds `kill` to a gate-failed FLOW ticket's escalation options so it is
    discoverable end-to-end; `escalations-apply-answers.sh` acts on `kill` — marks the flow kill-pending
    (`govern::flows_mark_kill_pending`, so `list`/health show it in flight and the Phase-3 sweep can
    auto-withdraw it if the flow goes STALE first) and files a normal removal ticket via `file-ticket.sh`
    `--flow <id> --flow-op remove`; `govern-bookkeep.sh` pre-captures `Flow-op:` (`govern::ticket_flow_op`)
    and on the removal ticket's resolve TOMBSTONES the flow (`govern::flows_tombstone` — Status→TOMBSTONED,
    history preserved, `SupersededBy` reserved for supersession not a plain kill) instead of stamping a verdict.
  - **Capability adapters (generic — knob NAMES in the template, VALUES only in `workspace.sh`).**
    `govern::flow_cap_knob` / `flow_missing_caps` / `flow_missing_cap_blocker` map a flow's `Requires:`
    capabilities (`browser`→`WSP_BROWSER_CMD`, `analytics`→`WSP_ANALYTICS_QUERY_CMD`,
    `test-account`→`TEST_USER_EMAIL`, `deploy`→`GOVERN_DEPLOY_SWEEP_CMD`) to their env knobs; `flows-file.sh`
    degrades a flow requiring an UNSET knob to BLOCKED with the named blocker (anti-pattern #15) instead of
    queuing a runnable-then-billable ticket.
  - **Passive evidence + due advisories (surfaced, NEVER auto-filed — billable safety).** `flows.sh`
    `govern::flow_analytics_query` (generic `$WSP_ANALYTICS_QUERY_CMD <source>` read, rc 2 unwired),
    `govern::flows_passive_evidence` (a wired analytics adapter + a flow's `Usage-source:` → "0 usage"
    INEFFECTIVE-leaning advisory; `--attach` records a `Passive-note:`, never a Status/Disposition stamp),
    `govern::flows_due_advisories` (MEASURING `Sample-window:` elapsed + `Revalidate: every Nd` past-due).
    `run-loop.sh` surfaces all three as advisory lines in the periodic supervisor pass (logged + appended
    to the run review) — the arm→collect split's collect nudge, filing stays a human act.
  - Tests: `test-flows-kill-loop.sh` (norm_disposition kill, `--flow-op remove` field, `ticket_flow_op`
    parse, `flows_tombstone`, `flows_mark_kill_pending` + sweep auto-withdrawal, apply-answers kill →
    removal-ticket + validation-ticket-closed, bookkeep Flow-op:remove → tombstone),
    `test-flows-capabilities.sh` (cap→knob map, missing-cap detection/blocker, flows-file BLOCKED gate,
    unknown-key ignored), `test-flows-passive-advisories.sh` (analytics rc 2 unwired, passive 0-usage
    advisory + never-stamps + `--attach` note, MEASURING-window + Revalidate-due lines, no-registry no-op).
- **`/shiploop:flows` command UX (validations feature, Phase 4).** The operator surface over the flow
  registry — the model orchestrates + inventories, but every registry write goes through a script (bash
  owns bookkeeping under the governor lock):
  - **`commands/flows.md`** (hub global, defer-to-local preamble) + **`templates/.claude/commands/flows.md`**
    (workspace-local copy); frontmatter `allowed-tools: Bash, Read, Agent`.
  - **`flows-extract-merge.sh`** — merges a STAGED extraction diff (an Agent fan-out inventory) into the
    registry: ADDs new flows + REFRESHes Paths/Surface on existing ones, but never touches verdict state
    (Status/Validated/Disposition) and FLAGS a Kind/Gate change on an existing id for a manual decision,
    never auto-applying it. DRY without `--approve` — a hallucinated flow can't silently become a
    fileable, later-billable row.
  - **`flows-list.sh`** — the registry grouped by status (BLOCKED shows its blocker, MEASURING its
    window); read-only by default with a dry "would go STALE" annotation, `--sweep` to record the degrades.
  - **`flows-file.sh`** — the spend gate: DRY by default (files nothing without `--yes`), Resource-group
    batching (N flows → one ticket, one deploy), BLOCKED exclusion + in-flight-ticket guard, `--all-*`
    refusal without `GOVERN_DEPLOY_SWEEP_CMD`, cheapest/fastest-first ordering + `--max-deploys N`,
    slow-provision flagging near `GOVERN_WORKER_TIMEOUT`.
  - Tests: `test-flows-command.sh` (extract ADD/REFRESH/FLAG incl. Kind-change-not-applied + verdict
    state untouched, list grouping/blocker/window, file precondition-refusal/grouping/in-flight-guard/
    BLOCKED-exclusion/dry-vs-yes/max-deploys).
- **Flow-registry staleness sweep (validations feature, Phase 3).** Makes "validated" mean "validated
  at the current code state" — a flow degrades to STALE the moment any mapped path moves past the SHA it
  was validated at:
  - **`flows.sh`** — `govern::flows_sweep_file` (per-sub-repo `git log <pinned-sha>..origin/main -- <globs>`
    degrade of the staleable statuses PASS/FAIL/EFFECTIVE/INEFFECTIVE; MONOTONIC missing-repo semantics —
    a change in any present mapped repo stales even if another is missing, only "no present change + a
    missing/unpinned repo" leaves the status untouched with a warning, never silently fresh; negatives
    stale too; a pending `kill` Disposition on a freshly-stale flow is auto-withdrawn — a stale negative
    must not be acted on), `govern::flows_sweep` (persisting sweep via `cas_edit`), `govern::flows_sweep_scan`
    (report-only dry scan), `govern::flows_status_summary` (the doctor/health count line),
    `govern::flows_matching_paths` + `govern::flow_glob_prefix` (path→flow overlap ranked most-specific-first).
  - **`spawn-worker.sh`** — a NON-validation ticket touching paths mapped by a validated flow now gets a
    context-flat ONE-LINE "flows your change may STALE" heads-up (never full blocks; silent when nothing
    overlaps), complementing the Phase-2 full-block injection for validation tickets.
  - **`hooks/ticket-sweep-reminder.sh`** — a soft, never-blocking session-end advisory ("this session
    staled N flows"), folded into the reconcile reason; a cheap report-only dry scan (no writes, no network).
  - **`doctor.sh` / `govern-health.sh`** — a flow-registry status-count line
    (`flows: N total · … PASS-fresh · … STALE · … pending-disposition`).
  - Tests: `test-flows-sweep.sh` (degrade, no-false-STALE, negatives, non-staleable exclusion, missing-repo
    monotonicity, kill-withdrawal, dry scan, status summary, path-match ranking), `test-flows-spawn-stale-note.sh`
    (one-line heads-up on overlap, silence on no overlap, full-block path for a validation ticket).
- **Flow-registry verdict pipeline (validations feature, Phase 2).** Wires validation outcomes into
  the Phase-1 registry — a validation ticket tagged with a `Flow:` field now stamps `validation/flows.md`
  deterministically on resolve/gate-park:
  - **`governor/worker-prompt.md`** report schema: the `validation` object gains `gatePassed`,
    `measured`, `validatedShas` (map sub-repo folder → validated-at SHA), `environment`, `flowIds`.
  - **`file-ticket.sh`** — a `--flow <id[,id…]>` flag (parallel to `--model`, any order) emitting a
    `Flow:` ticket field.
  - **`spawn-worker.sh`** — latches the ticket's `Flow:` field (same anchored parse as the Model latch)
    and injects the full registry block(s) for a flow-validation ticket, reminding the worker to fill
    the new report fields. (The one-line "your change stales flows X, Y" summary for non-validation
    tickets is Phase 3.)
  - **`govern-bookkeep.sh`** — pre-captures the `Flow:` field before deleting the ticket block, then
    stamps the registry on resolve (Status per Kind: correctness→PASS, effectiveness→EFFECTIVE/MEASURING).
  - **`run-loop.sh`** — the `park-gate-failed` branch stamps a measured NEGATIVE (correctness→FAIL,
    effectiveness→INEFFECTIVE) from the original report before the PR is nulled for the park.
  - **`flows.sh`** — `govern::flows_stamp_from_report` (SHA ancestor-verify against origin/main,
    squash-merge merge-commit substitution, never-overwrite-fresher guard, PR-URL linkage, grouped
    multi-flow stamping, evidence-summary promotion committed atomically with the stamp; a PII hit in
    the summary returns 2 → the caller PARKs rather than aborting mid-resolve), plus
    `govern::flow_reachable_sha`, `govern::flow_recorded_sha`, `govern::ticket_flow_ids`; `cas_edit`
    gained an optional extra-path arg so the evidence summary lands in the registry-stamp commit.
  - Tests: `test-flows-stamp.sh` (every Status transition, ancestor-verify + substitution,
    never-overwrite-fresher, grouped multi-stamp, PII-park), `test-flow-pipeline.sh` (file-ticket →
    ticket_flow_ids → spawn-worker injection → bookkeep stamp on resolve).
- **Flow-registry substrate (validations feature, Phase 1).** A net-new `validation/flows.md` registry
  keyed by stable dot-kebab flow ids pinned to code SHAs — the durable inventory of which user-facing
  paths are proven at HEAD, stale, failed, or measured-ineffective. Ships as pure mechanism (no LLM):
  - **`templates/govern/lib/flows.sh`** — a net-new block parser (flow blocks anchor on `^## <id>`,
    disjoint from the ticket parser's `^## #<digits>`): `govern::flow_ids/flow_block/flow_field`
    (inline-HTML-comment stripping), `govern::flow_set_field` (field upsert that preserves unknown
    fields + comments verbatim), `govern::flow_validate` (grammar conformance), `govern::cas_edit`
    (a compare-and-swap registry write — sync → edit-fn → commit → CAS-push with rebase-retry, factored
    from bookkeep's step-0 sync + step-4/5 push, serialized under the bookkeep lock), glob-resolution
    helpers, and `govern::flows_lint` (the lint matrix). Sourced by `common.sh` (guarded on existence).
  - **`templates/govern/lint-validation-refs.sh`** extended additively with the flow-registry lint
    matrix: a `logs/` evidence reference fails; a dangling `Evidence:` ref fails; a `Paths:` glob that
    resolves to 0 tracked files fails **and auto-degrades the flow to `STALE`** (an empty git-log must
    never read as "no changes"); oversized assets warn (>300 KB/file, >2 MB/dir); a PII/secret shape in
    tracked evidence fails, suppressible with a `<!-- lint:allow <pattern> -->` marker.
  - **`templates/seed/validation/flows.md`** — a seed registry documenting the block grammar; scaffold
    installs it (+ `validation/evidence/assets/`) via `component_seeds` (never overwritten).
  - Tests: `test-flows-parser.sh` (parser round-trip + unknown-field preservation + grammar validation),
    `test-flows-cas-edit.sh` (CAS retry under an injected concurrent push), `test-flows-lint.sh` (every
    lint row). Scaffold now copies all of `govern/lib/*.sh` (not just `common.sh`).

- **`templates/govern/test/test-spawn-worker-sweep.sh`** (N11) — regression test for the #239 orphan-resource sweep: asserts `spawn-worker.sh` fires `GOVERN_DEPLOY_SWEEP_CMD` on BOTH the clean-resolve and the hard-KILLED (timeout, exit >128, no report) exit paths — the #3001 leak class where a killed worker never runs its own cleanup — and that the sweep is handed the worker's start epoch + ticket number. Fails if the trap wiring is removed.
- **`templates/govern/test/test-pr-hygiene-api.sh`** (N12) — stub-`gh` coverage for the two PR-hygiene wrappers that talk to the GitHub API (previously only their pure sub-helper `_strip_ticket_ref` was tested): `govern::scrub_pr_ticket_ref` (asserts the `-X PATCH repos/<slug>/pulls/<pr>` endpoint + scrubbed `.title`/`.body`, the idempotent no-op, and the non-object defensive no-op) and `govern::pr_spec_files` (asserts the `pulls/<pr>/files --jq '.[].filename'` leak grep). Red on endpoint/jq-path regressions.

- **Onboarding mechanisms — trust ladder, viral PR footer, cost transparency.** Four adopter-facing
  mechanisms so a new fleet starts safe and cheap and grows autonomy on the operator's schedule:
  - **Trust ladder (`GOVERN_AUTONOMY` in `workspace.sh`): `observe` → `pr-only` → `auto`.** `observe`
    = workers open **draft** PRs, governor never merges (visible but inert); `pr-only` = normal PRs,
    governor never merges (a human clicks merge); `auto` = today's full auto-merge. `merge-pr.sh` gates
    at the outermost layer (fail-closed, distinct exit 6) and `run-loop.sh`'s merge loop leaves every PR
    open under the lower rungs. **Backward compatible:** an absent/empty knob (any workspace.sh predating
    the ladder) resolves to `auto`, so existing installs are unchanged; the scaffold **template** seeds
    `pr-only` for new adopters. `spawn-worker.sh` instructs workers to open draft PRs in `observe`.
    Documented in `commands/govern.md` + `templates/governor/README.md`.
  - **Viral PR footer (`WSP_PR_FOOTER`, on by default).** Governor-worker PR bodies end with one
    attribution line — `🤖 shipped by [shiploop](https://github.com/anshss/shiploop)` — injected via the
    worker prompt (`spawn-worker.sh`), replacing the old generated-with line. Opt out with `WSP_PR_FOOTER=off`.
  - **Starter ticket at setup** (`commands/setup.md`, fresh path, doc-only). After verification the setup
    flow offers to file ticket #1 — a small, guaranteed-tractable item detected during scaffold (a doctor
    warning, a missing `.env.example` key, a README TODO) via `file-ticket.sh` with a cheap model — so the
    adopter's first `/shiploop:govern` run is short and ends in a visible green PR.
  - **Cost transparency.** The governor run summary gains a **Spend** line — tokens and, when the worker
    JSONL carried it, dollar cost, per ticket and summed — derived from the stream-json `usage` /
    `total_cost_usd` that `history_enrich` already records. Token-only fallback when cost is absent; never
    invents a pricing table.

### Fixed
- **Ticket-queue isolation half-propagated to the hub (#46).** The queue-isolation fix reached `templates/govern/lib/common.sh` (`govern::out_of_scope_tickets`) but nothing wired it and the seed template lacked the behavioral rule, so a scaffolded workspace never flagged an external tool's ticket. Now (a) `templates/seed/CLAUDE.md`'s tickets-row carries the two-scopes rule (the queue admits only the current project's sub-repos and the harness itself; an external tool's follow-ups belong in its own tracker) so every new scaffold inherits it, and (b) the Stop-hook sweep (`templates/hooks/ticket-sweep-reminder.sh`) folds a **soft, never-blocking** advisory into its reconcile reason for any ticket whose `**Where:**` targets neither a sub-repo nor the harness — allowlist-based, so a Where-less ticket is never flagged and deletion stays the operator's call. New hermetic regression `templates/govern/test/test-queue-isolation-advisory.sh` (out-of-scope flagged / in-scope + no-Where not flagged / no advisory when all in-scope).
- **N3 — sync-port forbidden-identity gate no longer treats dictionary words as identity strings.** `templates/govern/sync-port.sh` derived its forbidden-token list from raw `$GITHUB_ORG` + `$META_NAME` + `${REPOS[@]}` with no filter, so a reference workspace with repos named `docs`, `console`, `website` (or a 2-letter `aq`) would block a correctly-genericized ported line like "see the docs" as a fake leak. The repo-derived tokens are now filtered (minimum length, default 4, via `GOVERN_FORBIDDEN_MIN_LEN`, plus an embedded common-word stop list); `$GITHUB_ORG` and `$META_NAME` remain **always** forbidden and unfiltered (real org/name leaks still caught even when short). Added a curated `GOVERN_FORBIDDEN_TOKENS` override that **replaces** the derived org/meta/repo list; `GOVERN_FORBIDDEN_EXTRA` keeps its extend semantics. New regression `templates/govern/test/test-forbidden-tokens.sh` proves: "see the docs" passes with a repo named `docs`, org/meta names still fail, a distinctive repo name (`mjolnir`) still fails, and the override replaces the derived list.
- **N1 — escalation boilerplate pinned the SHA, not `HEAD`.** `sync-port.sh`'s generic escalation body and the merge-failure message told the human to run `sync-templates.sh --mark HEAD`; a human resolving it days later would advance the marker over never-examined commits (silent drift-tracking loss). Both sites now interpolate the captured `$MARK_TO`, matching the other messages. No literal `--mark HEAD` remains.
- **N2 — `/shiploop:push` now advances the marker after a human merges the PR.** The `NO_MERGE` review path exited before the marker advance, so after a merge the next run re-cut the same branch and re-spawned a full porter against an already-ported tree (fails the "committed nothing" gate → escalates forever). `sync-port.sh` now checks for a MERGED PR on the drift branch BEFORE spawning the porter; if found it advances the marker (`--mark $MARK_TO` + CAS-commit) and exits 0. Regression test with a `gh` stub (`test-sync-port-merged-marker.sh`).
- **N4 — TOCTOU on the enumeration upper bound.** `sync-port.sh` resolved `HEAD` three independent times (`--check`, `--files`, `rev-parse`), so a mirrored-file commit landing on live main mid-run could be excluded from the port yet swept into the marker advance. `MARK_TO` is now captured ONCE, first, and threaded as a new `GOVERN_SYNC_UPPER_BOUND` env into `sync-templates.sh` (bounds `--check`/`--files`/`--diff` to `base..$MARK_TO` instead of `base..HEAD`; defaults to `HEAD`, unchanged behavior). Regression test (`test-sync-templates-upper-bound.sh`).
- **K6 — hub→workspace pulls no longer conflate with local improvements.** `sync-templates.sh` `drift_commits()` was purely commit-based, so a `/shiploop:update` converge counted as harness→hub drift (verified live: 3 of 5 "unported" commits were pulls). `drift_commits()` is now content-aware — a commit whose post-state for a mirrored file already matches the template is a convergence and is skipped. Complemented by a converge-time marker-advance instruction (Phase 3.5) in `commands/update.md`, guarded to only auto-advance when there was no pre-existing local drift. Regression test (`test-sync-templates-converge.sh`).
- **N5 — `workflows` orphaned from the update channel (permanent "behind" loop).** `scaffold.sh --diff-only` tracks `core-scripts worktrees govern githooks commands workflows`, but the bump loops in `commands/update.md` (Phase 3) and `commands/setup.md` (B1/B2) iterated only the first five — a pre-v1.5.0 workspace reported `workflows` drift forever. Added `workflows` to both loops (and a `workflows` row to setup.md's B1 inventory). Documented `.gitignore`'s deliberate exclusion from the drift set (it is placeholder-filled + merge-only, never overwritten, so not byte-comparable).
- **N7 — `.harness-version` stamp conflated "any scaffold run" with "fully in sync".** `scaffold.sh` wrote the hub VERSION stamp unconditionally at the end of ANY invocation, incl single `--component` runs — so a partial run left doctor/govern-health false-reporting "up to date" while another component was behind. `component_stamp` now stamps ONLY when the workspace is fully converged against the templates (new `workspace_converged` gate, sharing one `probe_files` + `MECH_COMPONENTS` source of truth with `--diff-only`). Fresh `--component all` runs and the converging final bump of an `/update` loop still stamp; partial/non-converged runs do not.
- **N8 — `commands/update.md` documented the wrong governor lock path.** The Phase 1 guard referenced `governor/.govern.lock/` (or `scripts/govern/.locks/*`); corrected to the real paths — single-run lock `governor/.govern.lock`, per-ticket claim locks `governor/.locks/ticket-<N>` (both under `governor/`, never `scripts/govern/`).
- **N9 — `scaffold.sh --verify` skipped `.githooks/pre-commit`.** The `bash -n` find-sweep covered `*.sh`, `pre-push`, `prepare-commit-msg` but not `pre-commit` (a bash hook activated via `core.hooksPath`); a syntax-broken `pre-commit` would ship green. Added `-o -name 'pre-commit'`.
- **K5 — `/shiploop:update` trusted a stale device clone.** Added a Phase-0.5 best-effort hub-freshness probe: when `$HUB` is a git clone, `git fetch -q origin` + `git rev-list --count HEAD..origin/main` warns with the behind-count and offers to `pull --ff-only` before any bump; degrades gracefully offline / non-git.

- **husky (and any framework that regenerates its hooks dir on `npm install`) silently wiping
  sub-repo attribution/pre-commit hooks — now audited AND re-asserted.** Each sub-repo is an
  independent git repo that does not inherit the harness root's `core.hooksPath`; the harness
  installs `prepare-commit-msg` (attribution) + `pre-commit` (optional lint-fix) into each
  sub-repo's *resolved* hooks dir (husky's `.husky/_/` when applicable). Previously that install
  happened only at fresh setup and at worktree creation — and in `worktree/new.sh` it ran BEFORE
  the bootstrap step, so a bootstrap `npm install` triggering husky's `prepare` regenerated
  `.husky/_/*` and wiped the hook. `doctor.sh` audited only the root's `core.hooksPath`, so a
  stubbed sub-repo was invisible. Empirically confirmed with a real `npm install`: husky
  regenerates `.husky/_/prepare-commit-msg`, replacing the attribution hook with its stub.
  - **`templates/doctor.sh`** gains a "sub-repo commit hooks" section that diffs each sub-repo's
    resolved `prepare-commit-msg`/`pre-commit` against `.githooks/` and flags a stubbed/stale/absent
    hook (warn, never fail), pointing at the re-install path.
  - **`templates/worktree/new.sh`** re-asserts both hook installers AFTER the bootstrap step, so a
    bootstrap `npm install`/husky reinstall can no longer leave the worktree's sub-repos stubbed.
  - **`commands/update.md` (Phase 3b)** and **`commands/setup.md` (Phase B2b)** now re-run the hook
    installers across every sub-repo on update/bump — not fresh-setup-only — restoring a wiped hook
    on each converge.
  - **`templates/lib/githooks.sh`** extracts the shared `resolve_subrepo_hooksdir` resolver (both
    installers now share it, byte-consistent) and adds the read-only `audit_subrepo_hooks` seam the
    doctor check uses.
  - Regression: **`templates/govern/test/test-subrepo-hook-resilience.sh`** proves the audit flags a
    husky-stubbed sub-repo and that a re-assert after a simulated husky regeneration restores the
    hook byte-identical to `.githooks/`.

- **`templates/govern/spawn-worker.sh`** (N11) — the post-worker orphan sweep's test seam was dead: the genericization refactor moved the explicit `GOVERN_DEPLOY_SWEEP_CMD` fire BELOW a `-z "${GOVERN_WORKTREE_CMD:-}"` guard, so the sweep could never fire under a test worktree override (i.e. in any test). Dropped that clause from the guard (kept the DRY-mode skip); a live governor run never sets `GOVERN_WORKTREE_CMD`, so real behavior is unchanged while the #239 trap is now regression-testable.

- **Docs/commands truth (Batch G — K4, N13, N14, N15, N17).**
  - **K4** — `commands/govern.md`, `commands/investigate.md`, `commands/resolve.md` now open with a
    defer-to-local preamble: if `.claude/commands/<name>.md` exists in the workspace, follow that
    live, locally-improved copy instead; the global copy is the fallback for un-scaffolded workspaces.
  - **N13** — `commands/govern.md` no longer claims a `GOVERN_MAX_RUNTIME (~4h)` default; corrected to
    match `run-loop.sh` and `templates/governor/README.md` (`0` = no cap by default).
  - **N14** — `jq` promoted from "handful of tests use it" to an explicit hard prerequisite in
    `README.md` (`run-loop.sh` fails closed at startup without it, and it's pervasive across the
    governor); `templates/doctor.sh`'s warning text corrected to match.
  - **N15** — `commands/govern.md`'s escalation-answer step now shells out to a new
    **`templates/govern/record-escalation-answer.sh <N> --answer "…" --disposition <token> [--rule
    "…"]`** instead of hand-editing `governor/escalations.md` — the command's `allowed-tools` stays
    `Bash, Read` (no Edit-tool ask). Rewrites only an OPEN `### #N` entry's Answer/Disposition/Make-a-
    rule fields, idempotent, commits via the shared CAS-safe escalations path. New regression
    `templates/govern/test/test-record-escalation-answer.sh`.
  - **N17** — `SKILL.md`'s Hooks section now lists all five wired hooks (was 3 of 5), adding
    `UserPromptSubmit → router-posture-reminder.sh` and `PreToolUse → router-posture-guard.sh` to
    match `README.md`'s table.

### Removed
- **`govern::retarget_pr_base`** (N10) — a fully-implemented REST-PATCH workaround for the `gh pr edit --base` GraphQL-deprecation bug (#116) with ZERO callers anywhere (hub + live workspace verified). Deleted as dead code; the #116 workaround knowledge is preserved as a concise NOTE comment in `templates/govern/lib/common.sh` where a future base-retargeting caller (select-ticket dependency-reorder / preflight-main base reconciliation) would look.

### Tests
- `templates/govern/test/test-update-channel.sh`: rewrote assertion 2 (partial run on a non-converged workspace writes no stamp), added the convergence-stamp assertion to 3, and added assertion 9 — N7's done-when end-to-end (a partial `--component` run does not flip doctor to "up to date" while a component is behind; the converging bump then advances the stamp).

### Docs
- **Extract-first onboarding (README restructure).** The README now leads with time-to-first-magic: Install moved up, and a two-act Quickstart is the first hands-on section. **Act 1 — "10 minutes: see your product's risk map"** (`/shiploop:setup` on a repo you already have → `/shiploop:flows extract` → `list`); the truthful minimal path is documented as setup → extract, because `extract` needs the scaffolded `scripts/govern/flows-*.sh` helpers + `validation/flows.md` (it is not runnable cold), and it deploys/merges nothing. **Act 2 — "file one ticket, watch it ship"** (starter ticket → `config-check.sh` → `/shiploop:govern`, pr-only). Requirements pulled up and made prominent (git/gh/jq; Act 1 needs only Claude Code + git + jq).
- **Explicit trust ladder** (README `Trust and cost` + SKILL.md governor section): **observe → pr-only → auto**. New workspaces start pr-only; you graduate one repo at a time by adding it to `GOVERN_MERGE_REPOS` once you've watched its PRs behave. The three-factor merge guard, green-or-no-checks CI, and hard-stop doctrine are framed as why graduation is safe.
- **N=1 is a first-class adopter.** README, SKILL.md, and the `commands/setup.md` interview now state that one repo is a fine meta-repo — the queue, governor, worktrees, and lesson-accretion all pay off at N=1; add sub-repos later. No assumption of microservices.
- **Coherent wedge line.** README, SKILL.md, and `commands/flows.md` all describe `extract` as inventorying "every user-facing path that might break" so the risk-map framing reads identically everywhere.

## 1.5.1 — 2026-07-05

Positioning reframe — job-first, self-improving multi-agent harness (every resolved ticket writes a lesson into your git-tracked CLAUDE.md). No mechanism changes.

### Changed
- **README** reframed around the operator's job split: humans do specs and systems engineering, shiploop ships the code. New tagline block; new section order (how it ships → how it ships without shipping slop → why it gets better over time → proof → contrast, demoted). Every operational fact preserved (install commands, requirements, opt-in knobs including the v1.5.0 `Model:` field, component table, three-factor guard, hooks). The v1.4.1 Devin/Cursor/Copilot contrast paragraph survives, demoted to a "How it compares" section.
- **`.claude-plugin/plugin.json`** description + keywords aligned to the job-first frame; added `self-improving`, `multi-agent`, `orchestration`, `model-routing`, `backlog` keywords.
- **`.claude-plugin/marketplace.json`** outer + inner descriptions and tags aligned.
- **`SKILL.md`** frontmatter description + "What it is" opening reframed; trigger phrases and mechanism prose intact.
- **`commands/{govern,setup,update,push,resolve,investigate}.md`** frontmatter descriptions aligned to the frame (`govern` = "ships your backlog"; `update` / `push` = "the self-improvement channel, pull/push direction"; `resolve` = the lesson-promotion step where the harness gets smarter). Trigger semantics preserved verbatim.

Claims discipline: every "self-improving" carries its mechanism clause in the same breath (lesson → git-tracked CLAUDE.md). Every number is checkable (the 400+ tickets figure is attested by the maintainer, with a public evidence artifact tracked as follow-up work).

## 1.5.0 — 2026-07-05

Brain-decided model routing — the interactive session (the "brain") decides which cheap tier
handles each delegated worker, and the harness executes the decision. Three components:

### Added

- **Per-ticket `Model:` field, honored by the governor.** `templates/govern/spawn-worker.sh`
  now reads an optional `**Model:** haiku|sonnet|opus` line inside the ticket block and passes
  it to `claude -p --model <tier>` — but **only on the ticket's first attempt**. Any retry
  (preserved worktree at `$WORKTREE_BASE/ticket-N/` OR a prior `worker.jsonl` at
  `$LOG_ROOT/ticket-N/`) escalates to `GOVERN_WORKER_MODEL` unconditionally, because a
  cheap-tier bet that didn't land the first time shouldn't be re-bet on retry. Unknown /
  absent values are dropped fail-safe → the entire existing backlog behaves exactly as
  before. `scripts/govern/file-ticket.sh` gains a `--model <tier>` flag that prepends the
  field to the ticket body.
- **`templates/workflows/deep-research.js`** — model-tiered override of the built-in
  `deep-research` workflow (adapted from Claude Code's session-persisted script). Ships
  `.claude/workflows/deep-research.js` into scaffolded workspaces, registered under the
  distinct `meta.name: 'deep-research-tiered'` so it never collides with the built-in by
  name (an in-session probe on 2026-07-05 confirmed a same-named workspace copy did NOT
  shadow the built-in — the distinct name is robust regardless of fresh-session precedence).
  The 5 `agent()` sites now accept a brain-decided plan via `args.models = {scope, search,
  verify, synthesize}` with a clear null-semantics contract: absent OR explicit `null` →
  the tiered default (`scope=sonnet`, `search=sonnet`, `fetch=haiku effort:low`,
  `verify=sonnet`, `synthesize=inherit`); the literal string `"inherit"` → no model pinned
  (session model); any other string pins that stage. `args.models` non-object → ignored,
  defaults used. A brainless invocation never repeats the all-inherit token burn. New
  `component_workflows` in `scaffold.sh` also installs a paired
  `.claude/skills/deep-research-tiered/SKILL.md` whose description carries the built-in
  deep-research trigger language plus a preference note, so `deep-research`-shaped
  requests in a scaffolded workspace route to the tiered workflow. Both are covered by
  `--diff-only`.
- **Router-posture hooks gain the model rule.** `templates/hooks/router-posture-reminder.sh`,
  `router-posture-guard.sh`, and `templates/seed/CLAUDE.md`'s delegation section each carry
  the same 3-4 line guide: haiku = mechanical/extract/lookup · sonnet =
  search/investigation/standard edits · inherit only for judgment-heavy synthesis. So the
  posture the driver adopts on turn 1 already includes sizing children, not just delegating.

### Test suite

- Grew 70 → 71 hermetic tests (`test-spawn-model-routing.sh`) — first-attempt honor,
  retry-escalation, no-`Model:` unchanged, unknown-tier fail-safe, PLUS a fenced-`Model:`-in-
  body case that locks in the leading-field-block anchor (a `Model:` line in prose or a code
  fence later in the body cannot spoof the routing field). Auth-free; drives a new
  `GOVERN_SPAWN_DRY_RUN=1` observation seam in `spawn-worker.sh` (no worker cost, no auth).

### Compatibility

- Fully additive. Backlogs with no `Model:` line keep running under `GOVERN_WORKER_MODEL`
  unchanged (same route path). Workspaces scaffolded pre-v1.5.0 pick up the tiered workflow
  file on the next `/shiploop:update`.

## 1.4.2 — 2026-07-05

Fix cold-install doc bugs — correct ticket path (`queue/tickets.md`), honest `--dry-run` cost framing + `config-check.sh` as the free smoke, standalone `scaffold.sh --verify`, test-count consistency.

### Fixed
- **Quickstart pointed at the wrong ticket path.** README + SKILL.md + `commands/govern.md` + `commands/resolve.md` said tickets live in a root-level `tickets.md`, but the scaffolder installs them at `queue/tickets.md` (and every runtime script — `select-ticket.sh`, `file-ticket.sh`, `dry-run.sh` — reads that path). Every reference to the queue location is now `queue/tickets.md`. Only the setup-md legacy-migration line (`git mv tickets.md queue/`) is left as-is, since it deliberately references the pre-scaffold path.
- **`--dry-run` was framed as free but spawns a real billable worker.** README Quickstart §5 read as "prove the loop, ship nothing" — technically true (nothing lands in git) but misleading (the plan-mode worker is still a live `claude -p --model opus` process consuming tokens). Quickstart now leads with `bash scripts/govern/config-check.sh` as the genuinely-free ($0, no auth, no worker) smoke, and reframes `--dry-run` as an end-to-end rehearsal that spends worker tokens. The "Trust and cost" section carries the same distinction so the two sections agree.
- **`scaffold.sh --verify` failed standalone.** Running `scaffold.sh --verify` (or `--diff-only`) alone died with `ERROR: --org is required for workspace.sh` because the default `COMPONENT=all` re-ran the `workspace.sh` writer even though the caller was only asking for a read-only check. `scaffold.sh` now detects verify-only invocations (any of `--verify` / `--diff-only`, with no `--org`, `--repos`, or explicit `--component`) and skips the entire writer phase — running just `verify_scripts` + `verify_relocations` against the existing install. `--workspace-dir` defaults to the current directory in that mode, so `scaffold.sh --verify` works from inside the workspace. Explicit `--component X --verify` still runs its normal writer path. Locked in by `test-scaffold-verify-standalone.sh`.
- **CI header comment claimed a 65-test suite.** The real count is 70 after this release. The CI comment now references "the full govern test suite" without a brittle count; the README follows suit ("the hermetic test suite") so the number doesn't rot every time a new regression lands.

### Test suite
- Grew from 69 → 70 hermetic tests (`test-scaffold-verify-standalone.sh`). Full suite green locally + CI.

## 1.4.1 — 2026-07-05

README rewrite — reposition as autonomous backlog governor; no code changes.

## 1.4.0 — 2026-07-05

Renamed `meta-repo-harness` → `shiploop` (product / plugin / command namespace / repo slug). No mechanism changes; every prior release's behavior is preserved. Historical CHANGELOG entries below still reference the old name — that is intentional (they record what the release was called at the time).

### Changed
- Plugin manifest `name` + `displayName` → `shiploop`; homepage / repository URLs → `github.com/anshss/shiploop`.
- Marketplace manifest name + inner plugin `name` → `shiploop`.
- Slash-command namespace: `/meta-repo-harness:{setup,update,push,govern,resolve,investigate}` → `/shiploop:{…}`.
- Install commands in README + `install.sh`: `/plugin marketplace add anshss/shiploop`, `/plugin install shiploop@shiploop`; clone path `~/.claude/skills/shiploop/`.
- SKILL.md frontmatter `name: shiploop`; description references the new command namespace.
- Docs, prompts, and error messages that referenced the old product name updated to `shiploop`.
- Test fixtures that mocked the harness repo as `meta-repo-harness` now mock it as `shiploop`.

### Unchanged (deliberately)
- Env var NAMES: `GOVERN_UPSTREAM_HARNESS_REPO`, `GOVERN_UPSTREAM_HARNESS_DIR`, and every other `GOVERN_*` name. Their default *values* (empty) also unchanged; example values in comments updated to `shiploop`.
- Workspace stamp filename `scripts/lib/.harness-version`.
- Generic-noun prose: "meta-repo workspace", "the meta-repo pattern", "multi-subrepo / meta-repo" — shiploop is still a tool *for meta-repos*.

### Compatibility
- Existing installs pick up the new name on plugin update. The install command changes to `/plugin install shiploop@shiploop`; the old marketplace add now needs `anshss/shiploop`. GitHub redirects the old repo URL, so links continue to resolve until you re-`marketplace add`.

## 1.3.0 — 2026-07-05

Reconcile-commands release. The two-way update channel that shipped in v1.2.0 gains its user-facing surface: fleet reconciliation is now a one-command action in each direction, matching the `git pull` / `git push` mental model.

### Added
- **`/meta-repo-harness:update`** — pull the latest hub templates into THIS workspace. Wraps `scaffold.sh --diff-only` (detect what's behind) → component-by-component bump (mechanism scripts only, PRESERVES `scripts/lib/workspace.sh`) → `config-check.sh` + `bash -n` verify + stale-relocations sweep → concise per-component `in-sync | bumped | skipped` report. Idempotent (up-to-date workspace prints "up to date" and exits). Fail-closed on dirty tree / live governor. Resolves the hub in priority order: `CLAUDE_PLUGIN_ROOT` → `GOVERN_UPSTREAM_HARNESS_DIR` (workspace.sh knob) → `~/.claude/skills/meta-repo-harness/` → plugin-cache glob. Regression-locked by `test-reconcile-update.sh` (12 assertions).
- **`/meta-repo-harness:push`** — push local mechanism-script improvements back to the hub. Requires `GOVERN_UPSTREAM_HARNESS_REPO` set. Reuses the existing v1.2.0 `sync-templates.sh --check` + `sync-port.sh` pipeline verbatim — same fail-closed gates (bash -n + forbidden-identity-strings on ADDED lines + scaffold-suite baseline diff), same single-owner lock, same EXIT-trap restore, same fingerprint-deduped escalations. Invokes `sync-port.sh` with `--no-merge` unconditionally: this is an INTERACTIVE command, so the PR opens for HUMAN review, never auto-merges. Workspace-specific files (workspace.sh, package.json, repo lists, operator-owned governor files) intentionally NEVER pushed — `sync-templates.sh` filters them at the pathspec level. Dry-run by default; `--run` or `--yes` in `$ARGUMENTS` skips the confirmation. Regression-locked by `test-reconcile-push.sh` (17 assertions).

### Scaffold-reachability decisions
- **`/update`** needs `scaffold.sh`. It lives at the hub root and is NOT copied into scaffolded workspaces; `/update` resolves it from the plugin/hub root (same resolution as `/setup`).
- **`/push`** needs `sync-port.sh` + `sync-templates.sh`. Both were already scaffolded into `scripts/govern/` via `component_govern` starting v1.2.0 (no install change needed). Workspaces scaffolded pre-v1.2.0 must run `/update` first to install the sync channel.

### Docs
- README "Updating" section rewritten to lead with the two commands (the pull/push mental model); deeper scaffold detail moved below.
- `commands/setup.md` cross-references `/update` (ongoing maintenance) and `/push` (contribute back) so operators know when to reach for which.
- The Components table gains the two new command files.

### Test suite
- Grew from 65 → 67 hermetic tests. Full suite green locally + CI.

### Compatibility
- Fully additive. Existing installs pick up the new commands on plugin update or `/meta-repo-harness:update`. Both commands are opt-in — nothing runs at scaffold time.
- Pairs with issue #35 (retire the reference instance's bespoke sync-port wrapper) and closes the loop on fleet drift being a monitored problem.

## 1.2.1 — 2026-07-05

Adopter-friction patch surfaced by the reference-instance convergence to v1.2.0.

### Fixed
- **`assert.sh` back-compat seam.** v1.2.0 moved `_GOVERN_ASSUME_MERGE_ALLOWED=1` from top-level into `mk_ws_stub()`. Any adopter test that sources `assert.sh` WITHOUT calling `mk_ws_stub` lost the merge-allowed seam → `merge-pr.sh` exited 5 with `external-author` → ~14 red tests on the reference instance. v1.2.1 emits the seam at BOTH sites — top-level for adopters, re-set inside `mk_ws_stub` for callers that unset it earlier. Locked in by `test-assert-merge-seam-top-level.sh`.
- **Exit-77 SKIP handling for naive runners.** `test-update-channel.sh` and `test-sync-port.sh` exit 77 (SKIP) when the enclosing hub / porter-prompt isn't present. A naive `for t in test-*.sh` loop read that as a hard failure. v1.2.1: (a) `commands/setup.md` documents the copy-pasteable idiom with an rc==77 branch that prints `skip`; (b) `templates/govern/govern-self-apply.sh` and `templates/govern/sync-port.sh` — the two suite-runners shipped in templates — now treat rc==77 as skip. (The CI workflow already tallied 77 correctly.)

## 1.2.0 — 2026-07-05

Update-channel release. Ships the two-way channel that lets an adopter know a bump is due AND lets them contribute back — plus a batch of upgrade-friction fixes distilled from three real convergence runs (claude-keepalive, splito, tokenjam).

### Added — the update channel core
- **`VERSION` file at hub root.** Records the hub's current version (`1.2.0`); readable by `scaffold.sh --version`. Existed nowhere before this release — convergence reports depended on a floating string in setup.md.
- **Workspace stamp.** `scaffold.sh` writes `scripts/lib/.harness-version` on every run and every component bump. The stamp is the version this workspace was last synced against.
- **Staleness warning in `doctor.sh` + `govern-health.sh`.** Both compare the stamp against the installed hub's `VERSION` (resolved via `CLAUDE_PLUGIN_ROOT` → `~/.claude/skills/…` → the plugin cache). If behind: "harness N releases behind — run the setup upgrade". Graceful when the hub is unresolvable (offline / cache-only install): degrades to a soft "cannot compare" notice, never an error.

### Added — generalized sync channel
- **`templates/govern/sync-templates.sh`.** Ports the drift reporter into the templates. Detects which live files have drifted from the templates repo (by MIRROR PRESENCE — files with a template counterpart are drift-relevant, workspace-specific files are filtered out). Read the file — it documents the mapping (govern, worktree, lib, .githooks, .claude/commands, hook scripts, CLAUDE.md seed) + the exclusions (workspace.sh config sink, runtime artifacts). Regression-locked by `test-sync-templates.sh` (25 assertions).
- **`templates/govern/sync-port.sh`.** Auto porter that opens + validates + merges a template-sync PR. Fail-closed at every step: bash -n on changed shell files, forbidden-identity-strings gate on ADDED diff lines (org + repo names + `$META_NAME` + `$GOVERN_FORBIDDEN_EXTRA`, all lowercased/deduped), scaffold suite baseline-diff, empty-diff / strand / uncommitted-work guards, EXIT-trap restore of the templates repo to `main`, escalation dedup by branch fingerprint. `--no-merge` mode for safe first rollout. Regression-locked by `test-sync-port.sh` (44 assertions).
- **Genericized via workspace.sh knobs.** `GOVERN_UPSTREAM_HARNESS_REPO` (short repo name) and `GOVERN_UPSTREAM_HARNESS_DIR` (local working dir of the fork clone). BOTH empty (default) → the whole mechanism is inert (sync-port exits 0 with "feature off"). Adopters who don't contribute back pay zero cost. Adopters who do point them at their fork.
- **`run-loop.sh` auto-trigger.** At the end of every governor run, if `GOVERN_UPSTREAM_HARNESS_REPO` is set AND `sync-port.sh` is present in the workspace, sync-port fires. Best-effort; never overrides the run's exit code. `GOVERN_SYNC_PORT_ON_END=0` disables.
- **`templates/governor/sync-porter-prompt.md`.** Genericized porter prompt (worker instructions).

### Added — upgrade-friction fixes
- **`scripts/govern/lock-release.sh`** (from tokenjam friction #1). Inspects the run lock, verifies holder pid liveness, reclaims iff dead — the scripted path that was missing when a prior worker crashed. `--status` (holder info), `--force` (bypass — prints holder for the record). Setup.md B-pre calls it out.
- **Knob-type migration guard** (tokenjam friction #2). `scaffold.sh --component workspace-sh` detects the legacy `GOVERN_MERGE_REPOS=(...)` / `GOVERN_LOCAL_FIRST_REPOS=(...)` array shape and warns with the exact mechanical migration to the v1.1.0+ space-separated string form. Setup.md B2 documents it too.
- **`--component settings-merge`** (tokenjam friction #3). Idempotent jq-driven insertion of the harness hook stanzas (SessionStart / UserPromptSubmit / PreToolUse / Stop / SessionEnd) into an EXISTING `.claude/settings.json` — one script call replaces the "merge missing hook entries yourself" hand-edit. Re-run is a no-op (each event is skipped if a harness marker script is already referenced there).
- **`templates/lib/relocations.txt`** (tokenjam friction #4). Machine-readable manifest of file relocations. Seeded with the v1.1.0 test relocation (`scripts/worktree/test/test-base-ref.sh` → `scripts/govern/test/test-base-ref.sh`). `scaffold.sh --verify` reads it and warns about stale copies still living at the old path. When you move a template file, add a line here.
- **`scripts/govern/config-check.sh`** (tokenjam friction #5). Cheap no-auth smoke — sources workspace.sh + common.sh, resolves every knob, calls every helper (`wsp_repo_slug`, `wsp_repo_localdir`, `wsp_repo_port`, `wsp_is_merge_repo`, `wsp_is_local_first_repo`, `govern::next_ticket_number`, `govern::meta_root`), prints values, exits nonzero on any missing required. `--json` mode. Setup.md B3 points here first; dry-run.sh (which spawns a live worker) is the second step.
- **`scaffold.sh --diff-only`** (tokenjam friction #7). Per-component sync report without writing — `in-sync` (all installed files match template) or `behind (N file(s) drift)` per component. Also prints the hub VERSION + workspace stamp. Exit 0 if in sync, exit 3 if any component is behind.
- **Pipe-stall test idiom in setup.md** (tokenjam friction #6). Documents the `timeout … bash test.sh </dev/null > file.log 2>&1 & wait` idiom for headless environments where the piped `... | tail` form stalls.
- **BUMP-mode caveats in setup.md** (splito frictions #4, #6, #8, #9). Adds: test-suite step (was omitted in the doctrine), `--run-tests` escape hatch mention, dry-run auth caveat in B3 (was only mentioned in fresh mode), `--component all` warn-and-continue behavior for `workspace.sh` / `package.json` / `.claude/settings.json`, structured commit-message body template.

### Changed
- `scaffold.sh` gains `--version` and `--diff-only` flags.
- `component_govern` also copies `governor/sync-porter-prompt.md` when present (v1.2.0+).
- `templates/lib/workspace.sh` gains two new opt-in knobs: `GOVERN_UPSTREAM_HARNESS_REPO`, `GOVERN_UPSTREAM_HARNESS_DIR`.
- `templates/govern/run-loop.sh` calls `sync-port.sh` at run-end (guarded by knob + script presence).

### Compatibility
- Existing installs pick up the update channel by re-running `scaffold.sh --component <name>` — the stamp gets written; doctor.sh + govern-health.sh start comparing vs the hub VERSION.
- The sync channel is OFF by default (both `GOVERN_UPSTREAM_HARNESS_REPO` and `GOVERN_UPSTREAM_HARNESS_DIR` empty). Zero-cost for pure-consumer instances.
- Adopters carrying the legacy bash-array `GOVERN_MERGE_REPOS=(...)` / `GOVERN_LOCAL_FIRST_REPOS=(...)` are warned at `--component workspace-sh` with the exact rewrite. Multi-element arrays SILENTLY BROKE in v1.1.0; this release makes the migration visible.

### Test suite
- Grew from 60 → 62 hermetic tests (added `test-sync-templates.sh` + `test-sync-port.sh`).

## 1.1.0 — 2026-07-04

Fleet-harvest release. Two production instances (a tokenjam-shaped workspace and the splito workspace) fed a batch of hardening fixes and small-but-load-bearing features back into the templates. Every added mechanism is OFF by default; existing installs upgrade cleanly with `scaffold.sh --component <name>`.

### Added (from tokenjam harvest, PR #30)
- **Validation-gate action ladder.** Worker's `## Validation` block now carries an explicit action (`retry` / `escalate` / `park`) that the governor honors, replacing string-heuristic disposition. Locked by `test-validation-gate-action.sh`.
- **Opt-in externalization lane.** Every governor run can file each OPEN Low-severity ticket whose Where targets `GOVERN_EXTERNALIZE_SUBREPO` as a public GitHub Issue on `GOVERN_EXTERNALIZE_REPO`. Sibling-repo name containment is excluded. Auto-label mode when `GOVERN_EXTERNALIZE_LABELS` is empty. 42-assertion `test-externalize.sh`.
- **Local-first migration classification.** `GOVERN_LOCAL_FIRST_REPOS` marks sub-repos that ship schema changes as self-applying code, so additive migrations merge normally instead of parking for a manual prod apply. Destructive migrations still escalate. Regression: `test-local-first-migration.sh`.
- **PR-hygiene scrubbing.** Worker PR bodies are scrubbed of the harness-internal disposition/validation blocks before opening. `test-pr-hygiene.sh`.
- **Worktree base-ref fix.** `worktree/new.sh` now resolves the sub-repo's actual default branch instead of assuming `main`, so worktrees created against `master`/`develop`/etc. no longer fail to pick a base. `test-base-ref.sh`.
- **`govern-improve` lib discovery fix.** The self-improve triage no longer walks past the meta root looking for its lib.

### Added (from splito harvest, this PR)
- **Workspace pre-commit lint-fix hook.** `templates/githooks/pre-commit` runs `WSP_LINT_FIX_CMD` (any idempotent formatter/linter fixer) in each sub-repo before commit, then `git add -u`'s the touched tracked files. Failures are soft (commit proceeds). Chain-safe: sub-repos that already have a pre-commit hook (husky, lefthook, hand-rolled) are left untouched. Empty CMD (default) = the hook is a no-op. `install_subrepo_pre_commit_hook()` in `templates/lib/githooks.sh` propagates it into sub-repos alongside the attribution hook. 12-assertion `test-pre-commit-hook.sh`.
- **Cross-repo file-conflict warning in `push-prs.sh`.** Before opening PRs, warn when two sub-repos have touched the same relative path — the operator can review before both PRs go out. Uses `grep -F` for bracket-safe filenames and a trap-cleaned tmpfile. (Feature already ported into templates; this changelog records its provenance.)
- **`merge-pr.sh` local-branch cleanup guard.** When deleting the post-merge local ticket-`<N>` branch, skip silently if the branch is checked out in any worktree, instead of leaving noise on every merge. Worktree teardown handles that case. Locked by `test-merge-pr-branch-cleanup.sh`. (Feature already ported into templates; this changelog records its provenance.)

### Changed
- Test suite grew from 54 → 60 hermetic tests.
- CI scaffold-and-test job now exercises all 60 tests against a freshly-scaffolded workspace on every PR.

### Compatibility
- Every new mechanism is OFF-by-default. Existing installs pick up the new hook by re-running `scaffold.sh --component githooks` plus `install_subrepo_pre_commit_hook` in the sub-repo loop from `commands/setup.md` Phase 3.
- No migrations required; `workspace.sh` gains one new opt-in variable (`WSP_LINT_FIX_CMD`).

## 1.0.0 — 2026-07-04

First Claude Code **plugin** release. Prior to this, the repo installed as a skill via a symlink installer. That path still works; the plugin path is now the recommended install method.

### Added
- **Plugin packaging.** `.claude-plugin/plugin.json` manifest + `.claude-plugin/marketplace.json` marketplace catalog. Users install via `/plugin marketplace add anshss/meta-repo-harness` + `/plugin install meta-repo-harness@meta-repo-harness`. Slash commands appear as `/meta-repo-harness:*` under the plugin namespace.
- **Deterministic `scaffold.sh`.** All mechanical file operations (template copies, placeholder fills, chmod, git init, initial commit, verification) extracted from `commands/setup.md` into a top-level bash script. Idempotent, non-interactive (`--yes`), component-scoped (`--component <name>` refreshes one part), verifiable (`--verify` runs `bash -n` + sources `workspace.sh`). `setup.md` now interviews the operator, invokes `scaffold.sh`, and does only judgment work (detection, disambiguation, migration decisions).
- **Real CI.** New `scaffold-and-test` job runs `scaffold.sh` against 2 fake sub-repos and executes all 54 govern tests in the throwaway workspace on every PR. A `validate-manifests` job asserts the plugin + marketplace JSON parse and carry required fields. Existing `bash -n` and conflict-marker gates preserved.
- **`CHANGELOG.md`** + this version tag.

### Ported from the reference deployment (2026-06 → 2026-07 hardening batch)
The templates absorbed a run of production-driven fixes ahead of this release:
- Fail-closed CI lane + escalation lifecycle + ticket-block parser + claim-lock heartbeat + worktree rm-guard + port SSOT (batch of 2026-07-03).
- Round-2 drift: supervisor / self-improve input fidelity (#122), duplicate-heading hook (#73), wakeup-guard (#308), +6 new govern tests bringing the suite to 54.
- Round-1 drift: ROI telemetry (#272), interrupted-retry (#34b), worktree-leak fix.
- Git-hooks enforcement, router-posture guard, `/investigate` command, CLAUDE.md core/appendix split.

### Fixed
- `templates/govern/test/test-validation-promote.sh` — hardcoded template-layout path replaced with the existing `GOVERN_HOOKS_DIR` resolver so the test passes in both template and scaffolded-workspace layouts. Without this fix the scaffold-and-test CI job would be red on 1 test.

### Compatibility
- Legacy `install.sh` (clone → symlink into `~/.claude/commands`) continues to work.
- `scaffold.sh` resolves the templates directory from `${CLAUDE_PLUGIN_ROOT}` first, then from its own script directory, so the same command runs correctly in both install modes.
- `commands/setup.md` no longer hardcodes `~/.claude/skills/meta-repo-harness/templates/` — it resolves `PLUGIN_ROOT` at runtime.
