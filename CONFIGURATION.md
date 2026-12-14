# Configuration

Every knob shiploop reads lives in one file: `templates/lib/workspace.sh` in this hub repo, seeded
into each workspace as `scripts/lib/workspace.sh` by `/shiploop:setup` and refreshed (never
clobbered) by `/shiploop:update`. Advanced lanes that change dispatch behaviour ship **off** so a
fresh install is inert until you opt in.

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_AUTONOMY` | `pr-only` | Trust-ladder rung (`observe` / `pr-only` / `auto`); absent = `auto` for pre-knob installs |
| `GOVERN_KEEP_BLOCK_UNTIL_MERGE` | `0` (off) | A PR left open by `GOVERN_AUTONOMY` observe/pr-only keeps its ticket block: resolve reports the PR as still unmerged and lands nothing until a resolve after the merge |
| `GOVERN_MERGE_REPOS` | empty | Per-repo auto-merge allowlist (requires `auto`) |
| `GOVERN_MODEL_CEILING` | `1` (on) | Session ceiling for headless `claude` launches: the sync porter's model is clamped to `max(opus, the model of the session that spawned it)` (under a model profile, to the session's own place on the profile's `PICKER` ladder): only a session above opus may spawn above opus, and never above itself. Agent spawns are capped by a different rail: under a profile the model-router mod caps every role type and every other type at the session's model, and a `Model: <id>` prompt line and the two retry types are raises the advisor chooses, which nothing caps. Without a profile a worker is not clamped: its model is the `model:` in `.claude/agents/worker.md` unless the advisor raises it per dispatch with `npm run govern:dispatch -- <N> --model <haiku|sonnet|opus>`. `0` disables the clamp |
| `SHIPLOOP_MODEL_PROFILE` | unset | The model family the session runs on, as the name of a `scripts/lib/model-profiles/<family>.conf` file (`glm`, `claude`). Set, shiploop speaks roles: the agent type is the role and the plugin's model-router mod decides each spawn's model from the family and the session's own model; `govern:dispatch` takes `--role` and a `--model` that names a family model (an alias is refused); the packet records `Role:`, and `Model:` when one was named; the model ceiling reads the profile's `PICKER`. Unset, no profile is read and every one of those paths behaves as before. A launcher exports it; never put it in a `settings.json` `env` block for one workspace only |
| `GOVERN_MODEL_PROFILE_DIR` | empty | Where `<family>.conf` files live. Empty: the workspace's `scripts/lib/model-profiles/`, then the hub's `templates/lib/model-profiles/`. Mainly a seam for tests and for a launcher keeping profiles outside any workspace; `tools/launcher-setup.sh` honors it too |
| `GOVERN_WORKER_ROLE` | `worker` | Under a profile, the role `govern:dispatch` dispatches unless `--role` says otherwise (`worker` or `worker-retry`). Ignored with no profile active |
| `GOVERN_VALIDATION_ATTACH_MAX_MB` | `20` | Cap on the evidence files `validation-record.sh` copies into `.claude/shiploop/validation/ticket-<N>-<slug>/` for one record; a cited file past it is listed `NOT PRESERVED (over size cap)` |
| `GOVERN_STALENESS_GATE` | `0` (off) | Skip a ticket before dispatch if its named paths are gone from the tree. Fail-open: it only acts on positive evidence, never on absence of evidence |
| `GOVERN_STALENESS_RUN_TESTS` | `0` (off) | On top of the staleness check, also execute a test command read out of `tickets.md`. A separate opt-in on purpose: the queue is partly machine-written, and a stat() is not a `bash -c` |
| `GOVERN_AGENT_SUPERVISION` | `1` (on) | Supervision of a worker subagent (`templates/hooks/agent-progress-guard.sh`, a `SubagentStop`/`TeammateIdle` hook). It reads the child's own transcript with no model call and blocks a stop that shows a doom signature (no file edit for many turns with an unchanged tree, the same command repeated, a rising tool-error rate), naming the signature once; it also holds a stop while a background task is outstanding. `0` is the kill switch |
| `GOVERN_EARLY_ABORT_TURNS` / `_REPEATS` | `30` / `5` | Thresholds `govern::early_abort_reason` applies for `GOVERN_AGENT_SUPERVISION`: assistant turns without a file edit before a stall verdict is possible, and identical Bash commands within the loop window that count as a loop |
| `GOVERN_EARLY_ABORT_LOOP_WINDOW` | `20` | How many of the most recent Bash calls the repeat check counts across |
| `GOVERN_EARLY_ABORT_ERROR_PCT` / `_ERROR_WINDOW` | `60` / `20` | Failing share (percent) of the last `_ERROR_WINDOW` tool results that counts as an error spiral, when it is also higher than the share before that window |
| `GOVERN_INDEX` | `1` (on) | Rebuild the deterministic codebase index after each resolved ticket. `0` stops the rebuild |
| `GOVERN_VERIFY_FILTER` | `1` (on) | Collapse a passing build/test run to one line. `0` restores the verbatim output |
| `GOVERN_DETERMINISTIC` | `1` (on) | Zero-model patch lane (`deterministic-apply.sh`): the advisor hands it a diff (`--patch <file>`\|`-`) for a ticket it already decided was mechanical, and it applies, verifies and PRs that diff with no `claude` invocation at all. This is an EMERGENCY DISABLE, not an opt-in — the advisor only ever invokes it on a ticket it has already judged mechanical, so an off-by-default would no-op every deliberate call. `0` turns it off; every ticket then falls straight through to a normal worker |
| `GOVERN_DETERMINISTIC_MAX_FILES` | `3` | A patch touching more files than this is not "mechanical" — the lane skips and falls through to a worker |
| `GOVERN_DETERMINISTIC_VERIFY_CMD` | empty | The verification command run inside the patched sub-repo before the lane commits. Operator-supplied only, never read out of the patch or the ticket: this lane never runs a command a model wrote |
| `GOVERN_DETERMINISTIC_VERIFY_REQUIRED` | `1` (on) | No `GOVERN_DETERMINISTIC_VERIFY_CMD` configured ⇒ the lane skips rather than land an unverified patch. `0` allows the unverified path; the report then records `verified:false` |
| `GOVERN_LESSON_MAX_CHARS` | `600` | Char cap on a single lesson promoted into `CLAUDE.md`; overflow keeps the lead rule inline and parks the full text in `CLAUDE-APPENDIX.md` |
| `GOVERN_LESSON_EVICT` | `1` (on) | Forced eviction at budget: once root `CLAUDE.md` is at/over `GOVERN_LESSON_BUDGET_CHARS`, a new always-on lesson must name the existing entry it displaces (`lessonPatch.evicts`, matching exactly one heading/rule line) or it is routed to `CLAUDE-APPENDIX.md` instead of growing the always-on file. `0` restores the old always-insert-into-`CLAUDE.md` behaviour |
| `SHIPLOOP_CLAUDEMD_MAX_CHARS` | `14000` | Total budget for root `CLAUDE.md` (alias `GOVERN_LESSON_BUDGET_CHARS`); checked by `doctor` and at every governor run-end. Past the ceiling the evidence-based trim CLASSIFIES and PROPOSES candidates: it never edits `CLAUDE.md`, automatically or otherwise. `/shiploop:compress` is the operator path |
| `GOVERN_CLAUDEMD_SUGGEST` | `1` (on) | Emit the one-line `trim: CLAUDE.md <size>/<budget> chars, <N> compression candidate(s) - run /shiploop:compress` suggestion when root `CLAUDE.md` is over budget. `0` silences the line; the ranked candidates are still written to `governor/claudemd-trim-proposals.md`. Nothing automatic ever edits `CLAUDE.md` either way |
| `SHIPLOOP_LEARNINGS_TTL` | `0` (off) | Age out `learnings.md` entries older than `SHIPLOOP_LEARNINGS_TTL_DAYS` (default `14`) when `npm run govern:context-budgets` runs |
| `WSP_LINT_FIX_CMD` | empty | Pre-commit lint/format fix across sub-repos |
| `GOVERN_LOCAL_FIRST_REPOS` | empty | Repos with no prod DB: additive migrations merge instead of parking |
| `GOVERN_MIGRATE_CMD` / `GOVERN_VERIFY_CMD` | empty | If a resolved ticket carries an additive prod migration, the governor runs MIGRATE then VERIFY after merge. Leave unset and a ticket like that escalates instead, asking you to apply the migration manually |
| `GOVERN_PUBLIC_REPOS` | auto-detect | Public repos get neutral `sl-<hex>` branches, no ticket ids on PRs |
| `GOVERN_PR_TICKET_REF` | `0` (ids suppressed) | `1` puts the internal ticket id back in PR titles/bodies/commit subjects. By default every worker is told to keep `#N` off the PR and `resolve-ticket.sh` scrubs title+body as a backstop; branches stay `ticket-<N>` either way. The opt-out never applies to a **public** repo |
| `GOVERN_EXTERNALIZE_LANE` | `1` (on) | Master switch for the externalization lane itself; `0` disables it outright even if the vars below are set. Still a no-op until `GOVERN_EXTERNALIZE_REPO`/`_SUBREPO` are also configured |
| `GOVERN_EXTERNALIZE_REPO` | empty | `owner/repo` the externalization lane files public "good first issue"s on, only on your approval. The lane no-ops unless this and `GOVERN_EXTERNALIZE_SUBREPO` are both set |
| `GOVERN_EXTERNALIZE_SUBREPO` | empty | The short sub-repo name matched against each low-severity ticket's `**Where:**` line; only tickets targeting it are staged. A sibling repo whose name merely contains it (`myproject-website` for `myproject`) is excluded |
| `GOVERN_EXTERNALIZE_LABELS` | empty | Manual label override applied verbatim to filed issues. Empty means auto-decide: the lane fetches the target repo's existing labels and picks from them per issue |
| `GOVERN_UPSTREAM_HARNESS_REPO` | empty | Short repo name of your hub fork (or the canonical hub) that the `/shiploop:push` sync channel opens its port PR against. Empty together with `GOVERN_UPSTREAM_HARNESS_DIR` leaves the channel inert |
| `GOVERN_UPSTREAM_HARNESS_DIR` | empty | Local clone of your hub fork: `sync-templates.sh` diffs the workspace against its `templates/` tree and `sync-port.sh` cuts its port branch there. `config-check.sh` and `/shiploop:update` also use it to find the hub when `CLAUDE_PLUGIN_ROOT` is unset |
| `WSP_PR_FOOTER` | on | "shipped by shiploop" attribution line on worker PRs (`off` to suppress) |
| `GOVERN_EVENTS` | `0` (off) | Fleet event log: append one JSON line per worker spawn/finish/escalation/park to `governor/events.jsonl`. Nothing reads it until you turn it on, and nothing about a run changes when you do. This is what `npm run govern:status`, the statusline segment, and the plugin monitor all fold; see **Fleet visibility** below |
| `GOVERN_EVENTS_FILE` | `governor/events.jsonl` | Where that log lives |
| `GOVERN_VF_NUDGE` | `1` (on) | Driver-session advisory: an unwrapped test/build command (`npm test`, `pytest`, `go test`, `cargo test`, `vitest`, `jest`, `tsc`, ...) gets a one-line nudge toward `npm run vf -- <cmd>`. Advisory only, capped per session, silent for workers and sub-agents; `0` disables it |
| `GOVERN_POST_MERGE_CMD` | empty | Post-merge check command: after `resolve-ticket.sh` merges a PR, `post-merge-check.sh` runs it in a fresh temp checkout of the freshly fetched merged `origin/main`, and a failure (or an unbuildable merged checkout) refuses to book the ticket as landed, since the merge itself already happened. A fresh checkout has no `node_modules`, so use a dependency-free command or one that installs its own. Empty means nothing to run and the gate passes |
| `GOVERN_POST_MERGE_GATE` | `1` (on) | Kill switch for that check: `0` makes it always pass. While `GOVERN_POST_MERGE_CMD` is empty the gate is inert either way |
| `GOVERN_POST_MERGE_CACHE` | `1` (on) | A recorded PASS is reused when repo, merged sha and the full check-command key (command, labs selector, env-strip config) all match and the record is younger than `GOVERN_POST_MERGE_CACHE_TTL`: a landing batch resolves several PRs against the same merged ref, and re-proving an unchanged ref is duplicated wall clock. PASSes only are recorded, one per repo in `governor/.post-merge-cache/` (runtime state, gitignored); a mismatched, expired or corrupt record runs the gate in full, never trusts the record. `0` always runs the gate |
| `GOVERN_POST_MERGE_CACHE_TTL` | `1800` | Seconds a recorded PASS stays reusable, sized to one landing batch whose resolves land minutes apart |
| `GOVERN_POST_MERGE_LABS_SELECT` | empty | A shell command replacing the conventional `eval/labs/select.js` selector, for repos that select tests without node. It runs in the post-merge temp checkout with `--changed <file>` appended and prints the selected test names on stdout, which the check command receives. A failing or missing selector falls back to the full suite. The hub's own selector is `tools/resolve-labs-select.sh` |
| `GOVERN_RM_CLEANUP_GATE` | `0` (off) | `1` makes a failing `scripts/lib/session-cleanup.sh` hook refuse the `worktree:rm` teardown (waive per run with `--force-unclean`) instead of warning and continuing. Opt in only when worktrees hold billable or deployable resources the hook must close. Without the hook it changes nothing |
| `GOVERN_GATE_ENV_STRIP` | empty | Comma-separated extra variable prefixes (no spaces, e.g. `AWS_,STRIPE_`) stripped from the check command's environment on top of the fixed `GOVERN_`/`WSP_` strip. The check command must prove merged main, not merged main as seen through the calling session's knobs, so every variable in those namespaces (kill switches included) is removed from the child's env. The gate's own knob reads still come from the parent env untouched, and `GOVERN_LABS_FILE` is the one deliberate handoff to the child. List a workspace's own knob prefix here |
| `wsp_post_merge_cmd()` | (unset) | Optional `workspace.sh` function taking the repo name and printing that repo's check command. When defined, its output is the command for every repo and `GOVERN_POST_MERGE_CMD` is not consulted (the function falls back to it itself if it wants to), so a workspace can give the meta repo and a sub-repo different gates. An empty result makes that repo's gate inert |
| `GOVERN_POST_MERGE_SYNC` | `0` (off) | After a merge, fast-forward (`--ff-only`) the sub-repo's local checkout from `origin`. Runs only when this is `1`, the post-merge check passed, and the checkout is on its default branch (otherwise it skips and names the branch on stderr). A dirty or diverged checkout is left untouched with a note to run `npm run sync`. A sub-repo that runs work from its main checkout (a long-lived process, or a run a session drives) should turn this on only together with `GOVERN_RUN_PROBE`; every skip or failure leaves a marker (see below) |
| `GOVERN_RUN_PROBE` | empty (off) | Path, relative to the workspace root, to an executable the workspace provides, called as `<probe> <repo> <checkout-dir>`. Exit 0 means a product run is live in that checkout. Live means a run is open, not that a process is running: a run a session drives between driver invocations has no process to find, so a probe that only greps the process table answers not-live mid-run and the sync moves code under it. Read a durable marker the product writes when a run opens and closes, and treat a marker that names a missing run record as live. While one is, `npm run sync` and the post-merge sync (`GOVERN_POST_MERGE_SYNC=1`) skip that checkout instead of moving its code, and write `governor/.pending-sync/<repo>` (one line: `<origin sha> <ISO time> <live-run\|ff-failed>`). The SessionStart and Stop hooks catch a checkout up on their own once no run is live, the tree is clean and it sits on its default branch (`merge --ff-only` to the marker's sha, local git only, one `<repo>: caught up to <sha7> after a held sync` line); `GOVERN_PENDING_SYNC_DRAIN=0` turns that off. The SessionStart hook prints one line per marker it could not drain until the checkout contains that sha, and a successful fast-forward deletes it. A probe that is declared but missing, not executable or slower than 5s counts as live. The probe machinery (`wsp_run_live` and the marker helpers) ships in `scripts/lib/run-probe.sh`, which `/shiploop:update` installs and refreshes like every other mechanism script; a workspace that has not yet updated since it shipped treats a declared probe as live |
| `GOVERN_QUEUE_FOREIGN_GUARD` | `1` (on) | Behavior change on update: resolve and filing refuse when the queue file has uncommitted edits they did not make (for example another session's unfinished hand edit). They name the changes; commit them if yours, discard them if not, then re-run. `0` turns off the refusal to commit `queue/tickets.md` while it holds uncommitted changes the committing script did not make. On, `land-resolution.sh`, `file-ticket.sh` (commit mode), `escalations-apply-answers.sh`, `externalize-low-tickets.sh`, `govern::cas_edit` on the queue file and the `resolve-ticket.sh` pre-flight (before any merge) list the changes and exit `12` without stashing, discarding or committing anything. A refusal after a merge reads "PR merged; queue not booked": clean the file, then run `resolve-ticket.sh <N> --no-merge` with the same report |
| `GOVERN_QUEUE_STALE_GUARD` | `1` (on) | Refuse to write `queue/tickets.md` when its working copy looks like an older copy saved over newer work: it deletes a ticket block HEAD has with no later resolve commit, or brings back a block a resolve commit already landed. Every script that writes the queue (`land-resolution.sh`, `file-ticket.sh`, `escalations-apply-answers.sh`, `externalize-low-tickets.sh`, `govern::cas_edit`) prints the findings plus the head of the diff and exits `12`; `session-reconcile.sh` warns at SessionStart. `0` turns the check off |

| Surface | What it is | How to get it |
|---|---|---|
| `npm run govern:status` | One-shot reader. Text, or `--json` for machines. A worker is an in-session subagent with no pid of its own, so its liveness is the AGE of its spawn event (`GOVERN_WORKER_STALE_S`) rather than `kill -0`; it reaps the phantoms that leaves behind. No model call, no lock, so it is safe from inside a session, from CI, or over SSH | Ships with the harness |
| Statusline segment | `⚙ 4/6 · agent_001 opus 22m` in your Claude Code statusline. Silent when no fleet is running | `/shiploop:statusline`; explicit, opt-in, and it **chains**: your existing `statusLine.command` is recorded verbatim and wrapped, never replaced. `uninstall` restores it byte for byte |
| Plugin monitor | The in-session channel. Prints one line per state *transition* (never a raw tail), which Claude Code turns into a notification in your session | Automatic with the plugin; silent in any session with no event log. `GOVERN_MONITOR=0` to disable |

The monitor is deliberately stingy: every line it prints costs context in the very session shiploop
exists to keep cheap. It dedupes repeated states, caps itself at 6 lines/minute
(`GOVERN_MONITOR_MAX_PER_MIN`), attaches at the *end* of the log so history is never replayed, and
prints nothing at all when there is no fleet.

### Permissions

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_PERMISSION_MODE` | `bypassPermissions` | The `--permission-mode` govern's other headless `claude` dispatches (`sync-port.sh` and friends) run under: the single widest grant in the harness. The worker subagent's `permissionMode` is fixed separately in `.claude/agents/worker.md`'s frontmatter (`bypassPermissions` by default, matching this), since a subagent has no per-run CLI flag to attach an env override to |

### Hard bounds: how a worker is guaranteed to end

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_WORKER_TIMEOUT` | `3600` (1h) | Not enforced and not exported into a worker's environment. Only `flows-file.sh` reads it, as the number a slow-provision flow is measured against for its scheduling estimate. |
| `GOVERN_MIN_FREE_GB` | `5` | Free-disk floor checked by `pre-dispatch-check.sh` before spawning; below it, dispatch refuses rather than filling the volume |

### CI and cadence

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_CI_INTERVAL` | `30` | Seconds between CI polls while awaiting checks |
| `GOVERN_CI_MAX_TRIES` | `60` | Polls before CI is treated as never-settling (≈30 min at the default interval) |
| `GOVERN_OVERLAP_NUDGE` | `1` (on) | Dispatch-time hint, zero model calls: `pre-dispatch-check.sh` prints up to 5 `[overlap]`/`[overlap-dir]` lines naming any OTHER open ticket that shares a file (or, weaker, a directory) with the one you named. Log line only, never blocks and never touches the queue; `0` silences it |
| `GOVERN_GROUP_MAX` | `6` | Largest batch `pre-dispatch-check.sh` accepts in a plan (`12,14 17`: comma = one worker, space = parallel workers). A batch over the cap keeps its first `GOVERN_GROUP_MAX` members and prints every dropped ticket with its reason |
| `GOVERN_BATCH_MEMBER_TURNS` | `60` | Stop valve for a batched worker, written into its dispatch packet when a batch has more than one member: once the worker has spent this many turns on the batch, it starts no new member, finishes the one in progress, and reports the rest `parked` (not started) for a fresh dispatch |

### Worktrees

| Knob | Default | Turns on |
|---|---|---|
| `WORKTREE_DRIFT_GUARD` | `0` (off) | `worktree/new.sh` drift self-heal: with `1`, each freshly created worktree is compared against `origin/main`. A reused branch that is merely behind is fast-forwarded; one with real diverged commits refuses creation (exit 5) instead of surfacing as conflicts at PR time. Off by default because it mutates a fresh checkout and can refuse creation |
| `STACK_KILL_NAMES` | `node tsx npm npx next go air esbuild vite` | The command allowlist `worktree/rm.sh`'s cwd-scoped kill pass may kill inside a worktree being removed (a process dies only when its cwd sits under that worktree). The port pass cannot see a watcher child that stopped listening, and once the directory is gone the cwd string is the only identification left. Override to add your own stack's binaries; keep the operator's shell and editor out of the list |
| `WT_MAX_SLOT` | `99` | Highest allocatable worktree slot (`worktree/lib/registry.sh`). Each slot owns a `SLOT_PORT_STEP` (10)-wide port band, so the stock ceiling covers ports up to base+990 and raising it only widens the port space; it never overlaps an existing slot. Raise it only when the workspace genuinely runs that many concurrent worktrees |

All three are read via `${VAR:-default}`: uncomment the matching example in
`scripts/lib/workspace.sh`, or export the variable in your environment. The seed ships them
commented, because `/shiploop:update` appends every live assignment the hub seed carries that a
workspace lacks into every fleet on update, and each of these is a per-workspace decision.

### Script-level overrides (not seeded in workspace.sh)

A handful of toggles are read straight out of the environment by the one script that uses them,
via `${VAR:-default}`, and are never written into `scripts/lib/workspace.sh`. Set them as plain
environment variables if you need to change one.

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_MONITOR` | `1` (on) | The in-session plugin monitor (`tools/fleet-monitor.sh`). `0` is the kill switch: a session that wants nothing from the fleet log idles out immediately instead of staying half-alive |
| `GOVERN_WORKER_STALE_S` | `7200` (2h) | How long a `worker_spawned` row may sit with no matching `worker_done` before `status.sh`/the statusline segment treat it as dead rather than live. A worker is an in-session subagent with no pid of its own, so this age bound is the liveness test, not `kill -0`. `GOVERN_STATUSLINE_STALE_CHECK=0` disables the check on the statusline segment specifically |
| `GOVERN_SKIP_CI` | `0` (off) | Skips the CI wait before merging a PR (`templates/govern/merge-pr.sh`). `1` merges without polling `await-ci.sh` at all |
| `GOVERN_BASE_FETCH_GATE` | `1` (on) | `worktree/new.sh` and `lib/base-ref.sh` fetch from `origin` before deriving a worktree base, and refuse to create the worktree when that fetch fails, because a base taken from a stale ref is how a later merge drops an earlier PR's lines. `0` restores the best-effort fallback (branch off local main) |
| `GOVERN_SHIP_PRIMARY_GUARD` | `1` (on) | `ship.sh` refuses to run when its workspace root resolves to the primary checkout instead of a linked worktree, since it would stage and push the primary checkout's stale sub-repo HEAD in place of the worker's work. `0` disables the guard |
| `GOVERN_CI_LOG_MAX_LINES` | `120` | Tail bound on the failing-CI excerpt `templates/govern/ci-log.sh` prints (`gh run view --log-failed`, already filtered to failing steps only). `resolve-ticket.sh` prints this excerpt on stderr alongside a red-CI refusal; raising the bound defeats the point, which is bytes, not completeness |
| `GOVERN_TICKET_ROUTE_GUARD` | `1` (on) | The blocking hook (`templates/hooks/router-posture-guard.sh`) that denies an `Agent` call for ticket-shaped work unless it targets `subagent_type: "worker"`. `0` turns the guard off |
| `GOVERN_WORKER_ALERTS` | `1` (on) | The stuck-worker alerts in `tools/fleet-monitor.sh`, active only in a session whose directory has a `scripts/lib/workspace.sh` at or above it. For any running subagent of that session, at any depth and of any type, the monitor prints one line per episode when it is silent (inside one tool call longer than that call's timeout plus `GOVERN_WORKER_SILENCE_GRACE_S`, default 300, or, outside a call, nothing written for `GOVERN_WORKER_SILENCE_S`, default 600) or repeating a failure (its last `GOVERN_WORKER_REPEAT_N`, default 5, tool calls are the same Bash command back to back, each with an error result). The line names the subagent and the command or wait, and says the advisor can `SendMessage`, `TaskStop` or leave it. A stopped subagent, a call still inside its timeout, a parent waiting on a running child, and identical commands that succeed never alert. The alerts do not depend on `GOVERN_EVENTS`; they share the monitor's dedupe and rate limit. A Bash call with no `timeout` is measured against `BASH_DEFAULT_TIMEOUT_MS` (Claude Code's default is 120000 ms), capped at `BASH_MAX_TIMEOUT_MS`. `0` turns off only these alerts |
| `GOVERN_SWEEP_MIN_AGE` | `86400` (1 day) | The age a worktree must reach before `templates/worktree/rm.sh --sweep` may remove it: a packet-bearing worktree ages by its packet's creation timestamp, a packetless unregistered directory by its mtime. Every other sweep gate (clean, no commits beyond base, no live session) still applies |
| `GOVERN_BG_WAIT_GUARD` | `1` (on) | The background-task wait guard (`templates/hooks/agent-progress-guard.sh`, on `SubagentStop` and `TeammateIdle`): a child that stops while a background task it started is still unreported (read from the ledger `bg-task-ledger.sh` writes, through `govern::pending_bg_tasks_for`) is not allowed to lose that result. The hook waits for the task to finish (see `GOVERN_BG_WAIT_HOLD`) and blocks with its id, exit status and last 20 output lines, or blocks with the wait-inside-your-turn remedy. It fires even under `stop_hook_active`; Claude Code's own cap of 8 consecutive stop blocks bounds it. On `TeammateIdle` the reason goes to stderr with exit 2. `0` turns the whole check off. Scaffolded settings also set it in `.claude/settings.json` `env` |
| `GOVERN_PROPOSAL_GATE` | `1` (on) | Refuses a worker dispatch on a ticket that carries no `**Proposed solution:**`: `templates/govern/pre-dispatch-check.sh` prints `refuse:`, and `templates/hooks/router-posture-guard.sh` denies the in-session `Agent` call. Deciding what the change is belongs to the advisor session, so a worker handed a bare problem statement re-derives it at the wrong tier. `0` turns both off. The hook degrades to allow whenever it cannot resolve the ticket, so it refuses only a ticket it can read |
| `GOVERN_MERGE_BRANCH_GUARD` | `0` (off) | Opt-in third check of the auto-merge guard (`govern::pr_automerge_allowed`); the author and fork checks always apply. `1` requires the PR head branch must match `GOVERN_MERGE_BRANCH_RE` (default `^(ticket-[0-9]+\|sync-auto-.*)$`), or on a public repo `GOVERN_MERGE_BRANCH_RE_PUBLIC` (default adds `sl-<12 hex>`); a mismatch blocks as `bad-branch` (`merge-pr.sh` exit 5). Unset or `0` leaves only the author and fork checks |
| `GOVERN_STEER_CAP` | `12` | Per-session cap on messages the advisor sends DOWN to workers it dispatched (`templates/hooks/advisor-steer-guard.sh`). Past this many, the next `SendMessage` to a worker is denied with instructions to rewrite the ticket's proposal and re-dispatch instead: turn-by-turn steering is the premium session implementing through a proxy. A worker messaging up, a message to `main`, and `lookup`/`investigator` children are never counted. `0` disables the cap |
| `GOVERN_ADVISOR` | `0` (off) | Master switch for the worker-to-advisor consult budget (`templates/govern/advisor-consult.sh`). While off, every `claim` denies with reason `disabled` and writes no ledger, so the mechanism is a complete no-op until an operator turns it on |
| `GOVERN_ADVISOR_PER_WORKER` | `2` | Consults one worker may claim for one ticket. The worker itself overrides it per dispatch via `GOVERN_ADVISOR_BUDGET`, derived from the ticket's precision grade (`open` 3, scoped 2, `stated` 1) |
| `GOVERN_ADVISOR_PER_SESSION` | `6` | Consults all workers sharing one session key may claim between them, the ceiling that stops a run of cheap workers from adding up to an expensive one |
| `GOVERN_RULES_ON_TOUCH` | `1` (on) | The advisory PreToolUse hook (`templates/hooks/rules-on-touch.sh`) that delivers a rule pack just-in-time when you touch the surface it governs (`shell`, `worklist`, `git`, `pr`, `release`, `govern`). `0` silences it entirely |
| `GOVERN_RULES_MAX_PACKS` | `2` | Per-call cap on how many rule packs `rules-on-touch.sh` may deliver at once. A pack the cap skips is not stamped, so it still fires on a later call |
| `GOVERN_RULES_ON_TOUCH_PACKS` | _(unset)_ | Comma-list restricting `rules-on-touch.sh` to the named packs (debugging and tests) |
| `GOVERN_RULES_STATE_DIR` | `$TMPDIR` | Where `rules-on-touch.sh` writes its per-session, per-pack delivery stamps (tests point this at a scratch dir) |
| `GOVERN_RULES_LOCAL` | `scripts/rules-on-touch.local.sh` | This workspace's own rule packs: define `rules_local_triggers` and `rules_local_pack_text` there to extend the hook without editing the template |
| `WSP_ANALYTICS_QUERY_CMD` | empty | Command a flow's passive-evidence check (`templates/govern/lib/flows.sh`) shells out to for analytics data; unset means the check degrades to "no passive evidence" |
| `GOVERN_DISPATCH_GATE` | `1` (on) | The dispatch preparer in `templates/hooks/router-posture-guard.sh`: an `Agent(subagent_type: "worker")` call whose prompt names no fresh packet (one that exists, lists every ticket in the call, and is younger than `GOVERN_DISPATCH_FRESH_HOURS`) gets one cut by the hook, running the same pre-dispatch gates and `dispatch-packet.sh` that `npm run govern:dispatch` runs. A `skip:` or `refuse:` verdict is the only deny and carries the verdict line. Without a profile the call's `model` param (none means the type's own default) is recorded in the packet's `Model:` line, never denied; under one the packet records `Role:` and, when the prompt starts with `Model: <id>` naming a family model, that id. Every allowed spawn returns the tickets' Proposed solution and Done when blocks and the packet path as `additionalContext`. `0` turns it off |
| `GOVERN_DISPATCH_FRESH_HOURS` | `6` | How old a dispatch packet may be before the gate above treats it as stale and asks for a fresh `govern:dispatch` |
| `GOVERN_STATUS_WORKERS` | `1` (on) | The live-worker section of `templates/govern/status.sh`, read from the newest session's subagent transcripts: dispatched-at, last tool call, idle time, pending background tasks, PR state and the tail of a gate log the worker named. `0` omits it. `GOVERN_STATUS_SUBAGENTS_DIR` points it at a specific `subagents/` directory |
| `GOVERN_STATUS_PR` | `1` (on) | Whether that section asks `gh` for the PR state of each worker's branch (one bounded call per sub-repo). `0` skips the network call |
| `GOVERN_STATUSLINE_IDLE_S` | `300` | Seconds of transcript silence after which the statusline segment appends `idle <duration>` for its oldest live worker. `0` turns the marker off |
| `GOVERN_BG_WAIT_HOLD` | `1` (on) | Whether the background-task wait guard holds the stop while it waits for a task to finish. `0` keeps the block (the wait-inside-your-turn remedy) and never holds |
| `GOVERN_BG_WAIT_MAX_S` | `1740` | How long one stop may be held waiting. It stays under the 1800s timeout the scaffold gives the guard on `SubagentStop` and `TeammateIdle`, so the hook answers before Claude Code kills it. A task still running at the deadline, or whose output file cannot be found, gets the remedy instead. Completion is read from the line Claude Code appends to the task's output file when it ends (`[exited with code N]` or `[killed]`), an undocumented internal: a file without it reads as still running, never as an error |
| `GOVERN_BG_LEDGER` | `1` (on) | The `PostToolUse` hook (`templates/hooks/bg-task-ledger.sh`, matcher `Bash\|Monitor`, subagent calls only) that records each background launch in `governor/.bg-ledger/<agent_id>.tsv` (gitignored). `0` stops the recording, which leaves the wait guard nothing to wait on |
| `GOVERN_REPORT_CAPTURE` | `1` (on) | The `SubagentStop` hook (`templates/hooks/worker-report-capture.sh`) that writes a worker's structured report to `governor/reports/<N>.json` (gitignored), one file per ticket in its dispatch, for `govern:resolve -- <N>` to read. Prose is never written. `0` turns it off |
| `BASH_DEFAULT_TIMEOUT_MS` / `BASH_MAX_TIMEOUT_MS` | `1800000` / `3600000` | Claude Code's own settings, written into `.claude/settings.json` `env` by the scaffold (an existing value is never overwritten): how long a foreground Bash runs before it is moved to the background, and the ceiling an explicit `timeout` may ask for. Raised so a long command stays in the foreground, where its result cannot be stranded |
| `GOVERN_SESSION_OPTOUT_DIR` | empty (off) | A directory of per-session markers. When set, `router-posture-reminder.sh` and `ticket-sweep-reminder.sh` exit silently for a session whose marker `<dir>/<session_id>` exists and is younger than `GOVERN_SESSION_OPTOUT_HOURS`, checked before their once-per-session marker. For a workspace whose own tooling drives some sessions. The check runs before `workspace.sh` is sourced, so set it in `.claude/settings.json` `env`, not in `workspace.sh`. Settings `env` is inherited by every subprocess the session starts (tests, eval gates, the post-merge check), so a test that spawns a reader of this folder must set the variable itself; prefer a per-user absolute path over a shared `/tmp` one, which a different session or run can match by accident |
| `GOVERN_SESSION_OPTOUT_HOURS` | `6` | How fresh a `GOVERN_SESSION_OPTOUT_DIR` marker must be to count. Same placement rule: settings `env` |
| `GOVERN_SYNC_PUSH_AHEAD` | `0` (off) | `npm run sync` pushes a sub-repo's local `main` when it is ahead of `origin/main` and not behind. Ahead and behind: it prints both counts and the `git log` command to inspect them, and pushes nothing |

### Harness workspaces

A worker goes only when the operator asks: they name the ticket or say go, and a ticket existing is not an ask. A chat that is running a harness keeps to the run: it notes problems for the operator, and if a harness defect blocks the run it stops and tells them, because the fix lands between runs. The seed `CLAUDE.md` carries this wording.

What may change during a run is the harness's own call, and its docs decide. A harness that runs from its repo checkout and must not change mid-run sets `GOVERN_RUN_PROBE` (a script that exits 0 while a run is open) together with `GOVERN_POST_MERGE_SYNC=1`. A harness that protects its runs itself sets neither.

A saved subagent type the workspace defines itself (an agent file under `.claude/agents`) goes in `GOVERN_HARNESS_AGENT_TYPES`, a comma list in `workspace.sh`. The router posture guard lets those types through where it lets `lookup` and `investigator` through.

## Model choice

The advisor chooses a child by agent type, and the model comes from the session's family. Nothing escalates the model automatically, and a ticket carries no `Model:` or `Effort:` field: `Model:` is a line in a dispatch packet and at the top of a spawn prompt, never a ticket field.

### The Claude defaults (no profile)

A plain `claude` launch has no profile. The worker subagent runs `sonnet` by default (`model:` in `.claude/agents/worker.md`), `investigator` runs `sonnet`, `lookup` runs `haiku`, and the two retry types run `opus`. The advisor raises the model for one dispatch with `npm run govern:dispatch -- <N>[,<N>...] --model <haiku|sonnet|opus>`, recorded in the dispatch packet as a `Model:` alias line, and sizes any other child by the `model` alias on the Agent call. `deep-research-tiered` runs its own tiered aliases (`scope`, `search` and `verify` on `sonnet`, `fetch` on `haiku`, `synthesize` inherited).

Under `SHIPLOOP_MODEL_PROFILE=claude` the model-router mod pins each role to the exact id in `claude.conf` instead, and the Agent tool's `model` is ignored like any other family's: a `general-purpose` spawn with `model: haiku` from an Opus session runs on Opus, and a cheaper child is chosen with a first prompt line `Model: claude-haiku-5-5`. A plain `claude` launch has no profile and sizes children by alias as above.

### Other model families: profiles and roles

A session on a model family other than Claude's has no Claude aliases to size a child with: an alias
would resolve to whatever one global alias map pointed it at. A **model profile** replaces that
guesswork. Shiploop learns each family from its profile, and nothing translates a Claude alias into
another family's model: not the router, not the launcher. It is one data file per family, `scripts/lib/model-profiles/<family>.conf`
(`glm.conf` and `claude.conf` ship; adding a family is adding one file), holding:

| Key | Holds |
|---|---|
| `SESSION_MODEL` | What `claude --model` gets for the advisor's own session |
| `PICKER` | The family's models, highest first, `\|-separated`. It is the `/model` lineup (`tools/launcher-setup.sh` renders it into the `modelPicker` settings file, see **Launching a family** below), the set of models an advisor may name (`Model: <id>`, `govern:dispatch --model <id>`, `GOVERN_SYNC_PORTER_MODEL`), and the ladder a spawn is ranked on: a model's rank is its position here, with the `[1m]` suffix ignored |
| `WINDOW` | Optional. The context window every id in the family serves, in tokens. Set, the launcher exports it as `CLAUDE_CODE_MAX_CONTEXT_TOKENS` and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` and the settings file gives each bare id that `autoCompactWindow`; Claude Code knows the window only of its own model names, so without it a bare `glm-*` id is metered against 200k and compacts early. Left out (the shipped `claude.conf`), the launcher sets no window and the settings file carries none |
| `ROLE_<role>` | One model per shiploop role: `advisor`, `worker`, `worker_retry`, `investigator`, `investigator_retry`, `lookup`. The key is the agent type with dashes taken as underscores |
| `TIER_ORDER` | The roles highest first. The first role's model is what a headless launch (the sync porter) defaults to; no role's model may sit above the previous one's on `PICKER` |

A launcher selects one with `SHIPLOOP_MODEL_PROFILE=<family>` (the installer below writes one; a hand-written launcher works the same). With it set:

- **The router.** The shiploop plugin carries a mod (`hooks/model-router.js`) whose `agent.spawn`
  hook decides every spawn's model from the profile and the spawning session's own model
  (`parentModel`); it never reads the `model` the call passed, so the Agent tool's `model` is
  ignored. The advisor picks a type, and the first matching rule wins:
  1. A prompt whose first line is `Model: <id>`, with `<id>` a `PICKER` model, is the advisor
     naming a family model: the spawn gets it, uncapped. Anything else on a `Model:` line is
     ignored.
  2. `worker-retry` and `investigator-retry` get their `ROLE_` model, uncapped: the one raise the
     profile itself makes. A retry is the one re-attempt after a cheap-tier miss, never a first
     attempt.
  3. Any other role type (`worker`, `investigator`, `lookup`) gets its `ROLE_` model, capped at the
     session: a role model that ranks above the session's model is replaced by the session's.
  4. Any other type (`general-purpose`, `Explore`, a custom or plugin agent, no type at all) gets
     the session's model, whatever its definition says.
  A session whose model is not on the `PICKER` means the profile and the session disagree, so
  there is nothing to cap against: a `Model:` line still applies, a role or retry type gets its
  `ROLE_` model uncapped, and any other type goes through unchanged. A resumed run, a fork and a
  workflow agent are left alone. The mod needs Claude Code 2.1.296 or later and a session that has
  the plugin loaded (`/plugin install shiploop@shiploop`, or `claude --plugin-dir <this checkout>`).
- **Workflows.** A workflow agent runs on its script's own `model` option, which no spawn hook can
  change, so a second hook (`tool.call` on `Workflow`) rewrites the arguments of the shipped
  `deep-research-tiered` workflow: each of the five stages keeps a `PICKER` model it names and
  otherwise becomes `'inherit'`, which the script reads as "pin nothing", so the stage runs on the
  session's model. A string `args` becomes `{ question }` first. Other workflows, and inline
  `script` or `scriptPath` calls, go through untouched: under a profile a script of your own names a
  family model or none. Claude Code's bundled `deep-research` pins no model and already runs on the
  session's.
- **Dispatch.** `npm run govern:dispatch -- <N> [--role <worker|worker-retry>] [--model <id>]`: the
  packet records `Role:` and, with `--model`, `Model: <id>`; the printed `Agent` call names the
  role's type, carries no `model` param, and its prompt starts with the `Model: <id>` line. `--model`
  takes a `PICKER` model; an alias is refused with the family's models listed. `worker-retry` is the
  worker on its one retry, on the family's top model; `investigator-retry` is the investigator's.
- **The ladder.** `govern::model_rank` ranks a model by its `PICKER` position, so every family model
  ranks whether or not a role runs on it, and `govern::model_ceiling` reads the same ladder. The
  router caps spawns on it; `govern::model_clamp` caps headless launches (the sync porter).
- **The advisor is told.** `scripts/model-family-line.sh` runs at SessionStart under a profile and
  prints the family and its models, highest first, plus the operator's `/model` hint: press `s` to
  switch for this session only, because `Enter` saves the id into the user settings every launch
  reads, a plain `claude` included. With no profile it prints nothing.

With `SHIPLOOP_MODEL_PROFILE` unset no profile is read: the router returns every spawn unchanged,
the definitions' own `model:` lines apply, `--model` takes a Claude alias as above, and the Claude
ladder is the whole ladder. The same workspace therefore runs on Claude with no per-workspace change.

### Launching a family: the launcher installer

The profiles say which models a family runs. Making Claude Code run on one took hand edits on each
machine: a `<family>()` function in the shell rc and a `~/.claude/settings-<family>.json`, both
written by hand and rediscovered per machine. `tools/launcher-setup.sh <family>`, run from a hub
checkout (`bash tools/launcher-setup.sh glm`), writes that wiring from the profile, so the same
family is wired the same way on any machine. It writes three things and nothing else:

| Writes | What |
|---|---|
| `~/.claude/settings-<family>.json` | Regenerated on every run, byte for byte the same for the same profile: `"model"` set to `SESSION_MODEL` (the start model), a `modelPicker` row per `PICKER` id, `replaceBuiltInOptions: true`, and with `WINDOW` set an `autoCompactWindow` per bare id. The label is derived from the id (`glm-5.3-flash[1m]` is "GLM 5.3 Flash"); the description names the highest `TIER_ORDER` role that runs the id ("Advisor tier"), or says that no shiploop role does |
| `~/.shiploop/launchers/<family>.conf` | Created only when absent, mode 600, holding `BASE_URL`, `AUTH_TOKEN` and `API_TIMEOUT_MS` as placeholders. The installer never reads, prints or overwrites it: fill the two values in by hand |
| `$SHELL_RC` (default `~/.zshrc`) | One marked block, `# >>> shiploop launcher (<family>) >>>` to `# <<< shiploop launcher (<family>) <<<`, defining `<family>()`. Re-running replaces the block in place; nothing outside the markers is touched, and the file keeps its inode and mode, so a symlinked rc stays a symlink |

`<family>()` opens a subshell, reads the conf, and refuses to launch while `BASE_URL` or
`AUTH_TOKEN` is still a placeholder (it names the file, never its contents). Otherwise it exports
the endpoint and the token, `API_TIMEOUT_MS`, `ANTHROPIC_DEFAULT_MODEL` (the profile's
`SESSION_MODEL`), `ANTHROPIC_DEFAULT_HAIKU_MODEL` (the profile's last `PICKER` entry, the family's
cheapest model) and `SHIPLOOP_MODEL_PROFILE=<family>`, with `CLAUDE_CODE_MAX_CONTEXT_TOKENS` and
`CLAUDE_CODE_AUTO_COMPACT_WINDOW` too when the profile has `WINDOW`, then runs
`claude --settings ~/.claude/settings-<family>.json --plugin-dir <hub checkout> "$@"`. None of it
reaches the calling shell. The block pins no `opus` or `sonnet` alias and passes no `--model`: the
start model comes from the settings file (`--settings` outranks the `model` the user settings
hold, which a `/model` switch in another family may have saved) and `ANTHROPIC_DEFAULT_MODEL`
(Claude Code 2.1.236 or later) makes the `/model` picker's Default row resolve to the family's
model. The haiku slot stays pinned because Claude Code uses it for its own background calls, not
for shiploop routing. An operator's own `--model` still wins. Because the plugin is loaded only through the launcher, its model-router
mod maps shiploop spawns to the family's models in a launched session and leaves a plain `claude`
session alone.

A run is validated before anything is written. An unknown family, a profile without
`SESSION_MODEL` or `PICKER`, a `WINDOW` that is not a whole number, an id
that is not a plain model name, or an rc whose markers are missing on one side, duplicated, or out
of order, leaves every file untouched. One finding does not block: a `<family>()` defined outside
the block, which shadows it or is shadowed by it depending on order. Remove that definition.

The hub checkout's path is resolved at install time, so after moving or re-cloning the hub, run the
installer again. The block calls `claude` by name, so a `claude()` wrapper already in the rc still
runs; the `claude` family's own function is the one exception and goes through `command claude`, or
it would call itself.
