# Configuration

Every knob shiploop reads lives in one file: `templates/lib/workspace.sh` in this hub repo, seeded
into each workspace as `scripts/lib/workspace.sh` by `/shiploop:setup`; `/shiploop:update` appends a
knob the workspace lacks and never rewrites one it has. Advanced lanes that change dispatch behaviour ship **off** so a
fresh install is inert until you opt in.

## Install profile and component switches

`SHIPLOOP_PROFILE` picks which shiploop components run in a workspace, and each component's switch
overrides it. A new install writes `SHIPLOOP_PROFILE="thin"`; a `workspace.sh` with no profile line
is `full`, so every workspace scaffolded before profiles runs as it did. `templates/lib/profile.sh`
holds the table below; the hook runner (`lib/hub-resolve.sh`) and `lib/workspace-lib.sh` resolve it
for every hook and script, and a hook whose component is off exits before it starts. `npm run doctor`
prints what is on.

Each switch resolves, in order: a non-empty value in the environment (a `settings.json` `env` block,
the shell), then a literal assignment in `workspace.sh` (`export SHIPLOOP_ROUTER_POSTURE=1`; the
commented lines `workspace.sh` ships are the list), then the profile's default. The
`KNOB="${KNOB:-default}"` lines `workspace.sh` carries for the `GOVERN_*` knobs below are the
template's defaults, not a choice, so they never beat the profile. `/shiploop:update` never writes
or changes the profile line.

| Component | Switch | thin | full | What it covers |
|---|---|---|---|---|
| Worktrees | `SHIPLOOP_WORKTREES` | on | on | `worktree:new/rm/reap/status`, port slots, the SessionEnd cleanup hook |
| Learnings digest | `SHIPLOOP_LEARNINGS` | on | on | the newest `learnings.md` entries at session start |
| Ability habit | `SHIPLOOP_ABILITY_HABIT` | on | on | one `[ABILITY]` note per session when the same command runs `SHIPLOOP_ABILITY_REPEAT` times (default 3) or the same file is edited `SHIPLOOP_ABILITY_EDITS` times (default 6); the first session after setup is asked to offer one repeated action as a script or skill; doctor lists the workspace's own scripts, skills and commands nothing calls and no transcript ever shows in use. Never blocks |
| Model profiles | `SHIPLOOP_MODEL_PROFILE` | on | on | unset = passthrough (see Model choice) |
| Child-usage line | `GOVERN_CHILD_USAGE_LINE` | on | on | a fact line after each subagent |
| Background-task hold | `GOVERN_BG_LEDGER`, `GOVERN_BG_WAIT_GUARD` | on | on | the ledger, and the hold that stops a child ending with tasks running |
| Workers | `SHIPLOOP_WORKERS` | on | on | filing, `ticket-set`, lint; dispatch, gates, packets; the worker agents; resolve/ship/merge; report capture; the one deny (a worker spawning a worker) |
| Router posture | `SHIPLOOP_ROUTER_POSTURE` | off | on | the reminder banner and the guard's nudges (fan-out count, ticket-route line, verify-filter, inline work) |
| Stop bookkeeping | `SHIPLOOP_STOP_BOOKKEEPING` | off | on | the end-of-turn reconcile prompt (`ticket-sweep-reminder.sh`) |
| Rule packs by hook | `GOVERN_RULES_ON_TOUCH` | off | on | `rules-on-touch.sh`. A thin install carries the path packs as native `.claude/rules/shiploop-*.md` instead; with both, the hook leaves a path pack to its native copy |
| Steer report | `SHIPLOOP_STEER_REPORT` | off | on | `advisor-steer-guard.sh`, a fact line per message the advisor sends a worker |
| Escalations | `GOVERN_SESSION_RECONCILE` | off | on | the SessionStart reconcile, escalation emit/apply, the stale-queue warning; off, a gate that would file an escalation logs it instead |
| Spend record | `SHIPLOOP_SPEND_AWARENESS` | on | on | `session-spend.sh`, a Stop hook that appends one row per Stop to `governor/session-spend.jsonl` (the session's tokens per model and duration, and the change since its last Stop); a resolved ticket's history row also carries its elapsed time, turns and PR times. The same component prints one fact line at resolve: the ticket's tokens, worker minutes, CI-wait minutes and retries, omitted when its data is absent, with no threshold or verdict. Nothing is printed at Stop, where added context would start a new model turn; the session's line is `npm run govern:spend -- --session-line` |
| Lesson pipeline | `SHIPLOOP_LESSONS` | off | on | a report's root `lessonPatch` routed into `CLAUDE.md` at resolve; off, resolve prints it |
| Main-checkout check | `SHIPLOOP_MAIN_CHECK` | off | on | the SessionStart warning when the main checkout leaves its default branch |
| Post-merge gate | `GOVERN_POST_MERGE_GATE` | off | as configured | the check resolve runs on the merged tree, before it merges |
| Externalize lane | `GOVERN_EXTERNALIZE_LANE` | off | as configured | the public-issue lane |
| Worktree bootstrap | the file `scripts/lib/worktree-bootstrap.sh` | absent | as configured | absent, `worktree:new` prints each repo's install command and how to make it automatic |

Always on, no switch: locks, the hook runner, `doctor` (in a thin install, a missing `gh`, missing
`gh` auth and a missing root remote are information lines), the `lookup`/`investigator` agents, the
deep-research workflow (passive until invoked), `/shiploop:compress` (manual). Plugin agents load in
every session whatever the profile, since Claude Code has no per-workspace agent switch; a component
being off means no hook or seed points at it.

`doctor` also lists, as information, every `GOVERN_*` or `SHIPLOOP_*` name the workspace's `scripts/lib/workspace.sh` sets that no file of the hub mentions (no template, hook, command, tool, `scaffold.sh`, `SKILL.md` or this file), computed from the hub at run time; a name nothing reads configures nothing and can be deleted. It prints nothing when every name is read.

## Every other knob

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_AUTONOMY` | `pr-only` | Trust-ladder rung (`observe` / `pr-only` / `auto`), written at setup by `scaffold.sh --autonomy`; absent = `auto` for pre-knob installs. `npm run doctor` prints the rung in effect, and warns when `GOVERN_MERGE_REPOS` is set on any rung but `auto` |
| `git config shiploop.hooks false` (in a sub-repo, not `workspace.sh`) | unset (hooks installed) | Leaves that repo's git hooks alone: setup, `worktree:new`, `/shiploop:update` and doctor all read it. Hooks already installed stay until you delete them |
| `GOVERN_KEEP_BLOCK_UNTIL_MERGE` | `0` (off) | A PR left open by `GOVERN_AUTONOMY` observe/pr-only keeps its ticket block: resolve reports the PR as still unmerged and lands nothing until a resolve after the merge |
| `GOVERN_MERGE_REPOS` | empty | Per-repo auto-merge allowlist (requires `auto`) |
| `SHIPLOOP_MODEL_PROFILE` | unset | The model family the session runs on, as the name of a `scripts/lib/model-profiles/<family>.conf` file (`glm`, `claude`). Set, shiploop speaks roles: the agent type is the role and the plugin's model-router mod decides each spawn's model from the family and the session's own model; `govern:dispatch` takes `--role` and a `--model` that names a family model (an alias is refused); the packet records `Role:`, and `Model:` when one was named; the model ceiling reads the profile's `PICKER`. A profile may also carry `PRICE_<model>="<input>/<cached input>/<output>"` lines (the vendor's list price, USD per 1M tokens, the key being the id without `[1m]`, lowercased, non-alphanumerics as underscores) and `PRICES_READ` (the date they were read): the session-start line prints each priced model's cost relative to the top model. Unset, no profile is read and every one of those paths behaves as before. A launcher exports it; never put it in a `settings.json` `env` block for one workspace only |
| `GOVERN_MODEL_PROFILE_DIR` | empty | Where `<family>.conf` files live. Empty: the workspace's `scripts/lib/model-profiles/`, then the hub's `templates/lib/model-profiles/`. Mainly a seam for tests and for a launcher keeping profiles outside any workspace; `tools/launcher-setup.sh` honors it too |
| `GOVERN_WORKER_ROLE` | `worker` | Under a profile, the role `govern:dispatch` dispatches unless `--role` says otherwise (`worker` or `worker-retry`). Ignored with no profile active |
| `GOVERN_VALIDATION_ATTACH_MAX_MB` | `20` | Cap on the evidence files `validation-record.sh` copies into `.claude/shiploop/validation/ticket-<N>-<slug>/` for one record; a cited file past it is listed `NOT PRESERVED (over size cap)` |
| `GOVERN_VERIFY_FILTER` | `1` (on) | Collapse a passing build/test run to one line. `0` restores the verbatim output |
| `GOVERN_VERIFY_FILTER_MAX_LINES` | `200` | Line cap on the collapsed passing output; output past it is counted and elided |
| `GOVERN_WORKER_FANOUT_NUDGE` | `1` (on) | The fan-out count the router posture guard adds after each `Agent` call this session made. `0` silences it (the whole guard still answers to `SHIPLOOP_ROUTER_POSTURE`) |
| `GOVERN_LESSON_SINK` | `claude-md` | Where `lesson-route.sh` routes a lesson: `claude-md` (the root file, admission rules applying) or `appendix` (always to `CLAUDE-APPENDIX.md`) |
| `GOVERN_SYNC_PREFLIGHT_MAIN` | `1` (on) | `npm run sync` runs `preflight-main.sh` first (reconcile the root checkout onto `origin/main`). `0` skips it; exit 2 still stops the sync either way |
| `GOVERN_MAX_TICKET_FAILS` | `2` | Consecutive failed/timed-out/budget-exceeded dispatches of one ticket after which `pre-dispatch-check.sh` skips re-spawning and files a systemic-blocker escalation |
| `GOVERN_NA_NUDGE_AFTER` | `3` | Consecutive `not govern-automatable` verdicts on one ticket after which `pre-dispatch-check.sh` nudges toward a human, while an escalation is still open |
| `GOVERN_SKIP_ISSUE_TICKETS` | `1` (on) | Tickets already filed as public issues (`govern::tickets_already_issues`) are skipped at dispatch: reserved for external contributors. `0` lets them dispatch |
| `GOVERN_MERGED_PR_PROBE` | `1` (on) | The dispatch-time probe that catches a PR merged on origin from outside `govern:resolve` (its queue block left open): the verdict names it bookkeeping-only, re-run resolve. `0` skips the probe |
| `GOVERN_ALLOW_EMPTY_RESOLVE` | `0` (off) | `1` lets `resolve-ticket.sh` land a report that changed nothing (no PR, no root-scope commit, no lessonPatch); off, such a resolve is refused before bookkeeping (exit 11) and the ticket stays queued |
| `GOVERN_VALIDATION_GATE` | `1` (on) | A validation-shaped ticket needs a `.claude/shiploop/validation/ticket-<N>-*.md` record: `resolve-ticket.sh` refuses to land it without one, and the Stop hook names a removed validation-shaped ticket that left no record. `0` drops both checks |
| `GOVERN_VALIDATION_NUDGE` | `1` (on) | The Stop-hook line naming open validation-shaped tickets with no validation record. `0` silences it |
| `GOVERN_WORKTREE_CMD` | empty | The worktree command the dispatch gates and resolve call. Empty: the workspace's own `npm run worktree`. A harness under test points it elsewhere |
| `GOVERN_GH_BIN` | `gh` | Binary `ci-log.sh` and `sync-port.sh` shell out to (a wrapper or a test double) |
| `GOVERN_LESSON_MAX_CHARS` | `600` | Char cap on a single lesson promoted into `CLAUDE.md`; overflow keeps the lead rule inline and parks the full text in `CLAUDE-APPENDIX.md` |
| `GOVERN_LESSON_EVICT` | `1` (on) | Forced eviction at budget: once root `CLAUDE.md` is at/over `GOVERN_LESSON_BUDGET_CHARS`, a new always-on lesson must name the existing entry it displaces (`lessonPatch.evicts`, text found in exactly one paragraph or bullet, which goes whole with its wrapped lines; a heading is never evicted) or it is routed to `CLAUDE-APPENDIX.md` instead of growing the always-on file. `0` restores the old always-insert-into-`CLAUDE.md` behaviour |
| `SHIPLOOP_CLAUDEMD_MAX_CHARS` | `14000` | Total budget for root `CLAUDE.md` (alias `GOVERN_LESSON_BUDGET_CHARS`); checked by `doctor`. Past the ceiling the evidence-based trim CLASSIFIES and PROPOSES candidates: it never edits `CLAUDE.md`, automatically or otherwise. `/shiploop:compress` is the operator path |
| `GOVERN_CLAUDEMD_SUGGEST` | `1` (on) | Emit the one-line `trim: CLAUDE.md <size>/<budget> chars, <N> compression candidate(s) - run /shiploop:compress` suggestion when root `CLAUDE.md` is over budget. `0` silences the line; the ranked candidates are still written to `governor/claudemd-trim-proposals.md`. Nothing automatic ever edits `CLAUDE.md` either way |
| `WSP_LINT_FIX_CMD` | empty | Pre-commit lint/format fix across sub-repos |
| `GOVERN_LOCAL_FIRST_REPOS` | empty | Repos with no prod DB: additive migrations merge instead of parking |
| `GOVERN_PR_TICKET_REF` | `0` (ids suppressed) | `1` puts the internal ticket id back in PR titles/bodies/commit subjects. By default every worker is told to keep `#N` off the PR and `resolve-ticket.sh` scrubs title+body as a backstop; branches stay `ticket-<N>` either way. The opt-out never applies to a **public** repo |
| `GOVERN_EXTERNALIZE_LANE` | `1` (on; off in thin) | Master switch for the externalization lane itself; `0` disables it outright even if the vars below are set. Still a no-op until `GOVERN_EXTERNALIZE_REPO`/`_SUBREPO` are also configured |
| `GOVERN_EXTERNALIZE_REPO` | empty | `owner/repo` the externalization lane files public "good first issue"s on, only on your approval. The lane no-ops unless this and `GOVERN_EXTERNALIZE_SUBREPO` are both set |
| `GOVERN_EXTERNALIZE_SUBREPO` | empty | The short sub-repo name matched against each low-severity ticket's `**Where:**` line; only tickets targeting it are staged. A sibling repo whose name merely contains it (`myproject-website` for `myproject`) is excluded |
| `GOVERN_EXTERNALIZE_LABELS` | empty | Manual label override applied verbatim to filed issues. Empty means auto-decide: the lane fetches the target repo's existing labels and picks from them per issue |
| `GOVERN_UPSTREAM_HARNESS_REPO` | empty | Short repo name of your hub fork (or the canonical hub) that the `/shiploop:push` sync channel opens its port PR against. Empty together with `GOVERN_UPSTREAM_HARNESS_DIR` leaves the channel inert |
| `GOVERN_UPSTREAM_HARNESS_DIR` | empty | Local clone of the hub or your fork of it: `/shiploop:push` (`sync-port.sh`) cuts its port branch from that clone's `origin/main`, in a worktree under its own log directory, and opens the PR from it. The clone's checkout is never touched, so it may be dirty or on any branch. `doctor` and `/shiploop:update` also use it to find the hub when `CLAUDE_PLUGIN_ROOT` is unset |
| `WSP_PR_FOOTER` | on | "shipped by shiploop" attribution line on worker PRs (`off` to suppress) |
| `GOVERN_VF_NUDGE` | `1` (on) | Driver-session advisory: an unwrapped test/build command (`npm test`, `pytest`, `go test`, `cargo test`, `vitest`, `jest`, `tsc`, ...) gets a one-line nudge toward `npm run vf -- <cmd>`. The runner must be the command word of a pipeline stage (quoted text, heredoc bodies and `echo`/`printf` payloads never match) and its output not already bounded (`| tail`, `| head`, `| grep`, a redirect to a file). Advisory only, capped per session, silent for workers and sub-agents; `0` disables it |
| `GOVERN_POST_MERGE_CMD` | empty | Merged-tree check command. Before `resolve-ticket.sh` merges a PR, `post-merge-check.sh` builds the tree that merge would produce (freshly fetched `origin/main` plus the PR's head) in a throwaway checkout and runs this command there. A failure, a conflict or a tree that cannot be built leaves that PR open and merges nothing after it, so a break never reaches main ("post-merge" in the name is the tree, not the timing). Building the tree needs git 2.38 or newer; an older git refuses. A fresh checkout has no `node_modules`, so use a dependency-free command or one that installs its own. Empty means nothing to run and the gate passes |
| `GOVERN_POST_MERGE_GATE` | `1` (on; off in thin) | Kill switch for that check: `0` makes it always pass. While `GOVERN_POST_MERGE_CMD` is empty the gate is inert either way |
| `GOVERN_POST_MERGE_SELECT` | empty | Path inside the repo of a script that picks which tests that check runs. It is called as `<script> --changed <file>` (a `.js`, `.cjs` or `.mjs` file through `node`, anything else directly), where `<file>` lists the paths the merge changes; it prints one test per line, and the check command gets that output as the file named by `GOVERN_LABS_FILE`. Empty, a repo without the file, or a selector that fails means the full check. A workspace whose repo holds `eval/labs/select.js` must name it here: it is not looked for on its own |
| `GOVERN_POST_MERGE_CACHE` | `1` (on) | A recorded PASS is reused for the identical merged tree with the identical check (command, selected tests, env-strip config), so resolving the same PR again on the same main does not run it twice. `governor/.post-merge-cache/<repo>` (runtime state, gitignored) is an append-only log with one line per real run, pass or fail: tree, key, time, PR, test count, exit code, seconds. Only a pass is ever reused; a corrupt or non-matching line is ignored. `0` always runs the check and logs nothing |
| `GOVERN_POST_MERGE_CACHE_TTL` | `0` (no expiry) | Seconds a recorded PASS stays reusable. A pass answers for one exact tree, and any other merge makes another tree, so by default it does not expire. A positive value caps its age |
| `GOVERN_RM_CLEANUP_GATE` | `0` (off) | `1` makes a failing `scripts/lib/session-cleanup.sh` hook refuse the `worktree:rm` teardown (waive per run with `--force-unclean`) instead of warning and continuing. Opt in only when worktrees hold billable or deployable resources the hook must close. Without the hook it changes nothing |
| `GOVERN_GATE_ENV_STRIP` | empty | Comma-separated extra variable prefixes (no spaces, e.g. `AWS_,STRIPE_`) stripped from the check command's environment on top of the fixed `GOVERN_`/`WSP_` strip. The check command must judge the merged tree, not the merged tree as seen through the calling session's knobs, so every variable in those namespaces (kill switches included) is removed from the child's env. The gate's own knob reads still come from the parent env untouched, and `GOVERN_LABS_FILE` is the one deliberate handoff to the child. List a workspace's own knob prefix here |
| `wsp_post_merge_cmd()` | (unset) | Optional `workspace.sh` function taking the repo name and printing that repo's check command. When defined, its output is the command for every repo and `GOVERN_POST_MERGE_CMD` is not consulted (the function falls back to it itself if it wants to), so a workspace can give the meta repo and a sub-repo different gates. An empty result makes that repo's gate inert |
| `wsp_pre_dispatch_gate()` | (unset) | Optional `workspace.sh` function, the workspace's own dispatch gate. `pre-dispatch-check.sh` calls it with the ticket number after every hub gate passes: return 0 to proceed, 1 to skip or 2 to refuse, with the reason on stdout. Any other exit, or a skip or refuse with no reason, proceeds and prints the function's stderr as information. Read the ticket with `govern::ticket_block "$N" "$TICKETS_FILE"`, never a parser of its own |
| `GOVERN_POST_MERGE_SYNC` | `0` (off) | After a merge, fast-forward (`--ff-only`) the sub-repo's local checkout from `origin`. Runs only when this is `1`, the PR merged, and the checkout is on its default branch (otherwise it skips and names the branch on stderr). A dirty or diverged checkout is left untouched with a note to run `npm run sync`. A sub-repo that runs work from its main checkout (a long-lived process, or a run a session drives) should turn this on only together with `GOVERN_RUN_PROBE`; every skip or failure leaves a marker (see below) |
| `GOVERN_RUN_PROBE` | empty (off) | Path, relative to the workspace root, to an executable the workspace provides, called as `<probe> <repo> <checkout-dir>`. Exit 0 means a product run is live in that checkout. Live means a run is open, not that a process is running: a run a session drives between driver invocations has no process to find, so a probe that only greps the process table answers not-live mid-run and the sync moves code under it. Read a durable marker the product writes when a run opens and closes, and treat a marker that names a missing run record as live. While one is, `npm run sync` and the post-merge sync (`GOVERN_POST_MERGE_SYNC=1`) skip that checkout instead of moving its code, and write `governor/.pending-sync/<repo>` (one line: `<origin sha> <ISO time> <live-run\|ff-failed>`). The SessionStart and Stop hooks catch a checkout up on their own once no run is live, the tree is clean and it sits on its default branch (`merge --ff-only` to the marker's sha, local git only, one `<repo>: caught up to <sha7> after a held sync` line); `GOVERN_PENDING_SYNC_DRAIN=0` turns that off. The SessionStart hook prints one line per marker it could not drain until the checkout contains that sha, and a successful fast-forward deletes it. A probe that is declared but missing, not executable or slower than 5s counts as live. The probe machinery (`wsp_run_live` and the marker helpers) ships in `scripts/lib/run-probe.sh`, which `/shiploop:update` installs and refreshes like every other mechanism script; a workspace that has not yet updated since it shipped treats a declared probe as live |
| `GOVERN_QUEUE_FOREIGN_GUARD` | `1` (on) | Behavior change on update: resolve and filing refuse when the queue file has uncommitted edits they did not make (for example another session's unfinished hand edit). They name the changes; commit them if yours, discard them if not, then re-run. `0` turns off the refusal to commit `queue/tickets.md` while it holds uncommitted changes the committing script did not make. On, `land-resolution.sh`, `file-ticket.sh` (commit mode), `ticket-set.sh`, `escalations-apply-answers.sh`, `externalize-low-tickets.sh`, `govern::cas_edit` on the queue file and the `resolve-ticket.sh` pre-flight (before any merge) list the changes and exit `12` without stashing, discarding or committing anything. A refusal after a merge reads "PR merged; queue not booked": clean the file, then run `resolve-ticket.sh <N> --no-merge` with the same report |
| `GOVERN_QUEUE_STALE_GUARD` | `1` (on) | Refuse to write `queue/tickets.md` when its working copy looks like an older copy saved over newer work: it deletes a ticket block HEAD has with no later resolve commit, or brings back a block a resolve commit already landed. Every script that writes the queue (`land-resolution.sh`, `file-ticket.sh`, `ticket-set.sh`, `escalations-apply-answers.sh`, `externalize-low-tickets.sh`, `govern::cas_edit`) prints the findings plus the head of the diff and exits `12`; `session-reconcile.sh` warns at SessionStart. `0` turns the check off |

| Surface | What it is | How to get it |
|---|---|---|
| `npm run govern:status` | One-shot reader over the newest session's subagent transcripts: what each live worker is doing, when it last called a tool, what it waits on, its PR state. No model call, no lock, so it is safe from inside a session, from CI, or over SSH | Ships with the harness |
| `npm run govern:focus` | What the operator has said they care about and what their picks show: the focus, leanings and declined leans in `queue/focus.md`, every dispatch of the last 60 days marked `--over` (the operator chose it over the advisor's list), and the last ten dispatches with how many open tickets each left behind. The picks come from `governor/picks.jsonl`, one row per dispatched batch, written by `govern:dispatch` on this machine and gitignored. Read only | Ships with the harness. Delete `queue/focus.md` to turn the session printout off |
| `npm run govern:spend` | What sessions and tickets have spent, from the files that already hold it. Session hours and tokens (in total and per model) come from this workspace's transcripts for the last 30 days (hours run from a session's first to its last transcript entry, idle time included, so sessions that ran side by side each count theirs) (so it needs no shiploop file), then from `governor/session-spend.jsonl`; ticket tokens, worker minutes, CI-wait minutes and retries come from `governor/ticket-history.jsonl`. Output is two windows of aggregates, the five most expensive tickets, the CI wait share (CI wait over elapsed, per ticket and the mean) and the retry rate (attempts per resolved ticket, per repo and per model), each printed with its inputs and never a verdict. `-- --ticket <N>` prints one row, `-- --json` the same data as one object | Ships with the harness |
| Plugin monitor | The in-session channel. Prints one line per state *transition* (never a raw tail), which Claude Code turns into a notification in your session | Automatic with the plugin; silent in any session with no event log. `GOVERN_MONITOR=0` to disable |

The monitor is deliberately stingy: every line it prints costs context in the very session shiploop
exists to keep cheap. It dedupes repeated states, caps itself at 6 lines/minute
(`GOVERN_MONITOR_MAX_PER_MIN`, with everything over it in one poll joined into one line that names each subagent), attaches at the *end* of the log so history is never replayed, and
prints nothing at all when there is no fleet. It polls every `GOVERN_MONITOR_POLL_S` seconds
(default 15) and holds a state for `GOVERN_MONITOR_DEDUPE_S` seconds (default 120) before repeating
it.

### Permissions

| Knob | Default | Turns on |
|---|---|---|

### Hard bounds: how a worker is guaranteed to end

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_MIN_FREE_GB` | `5` | Free-disk floor checked by `pre-dispatch-check.sh` before spawning; below it, dispatch refuses rather than filling the volume |

### Doctor and health

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_DOCTOR_BASE_CI` | `1` (on) | The base-branch-CI advisory in `doctor`'s summary: a red `origin/main` gets one warning line before a session builds on it. `0` silences it |
| `GOVERN_DOCTOR_WORKTREE_TRUST` | `1` (on) | The worktree-base trust check in `doctor` (reads `~/.claude.json` for the trust-dialog state when the worktree base sits outside the workspace root). `0` skips it |
| `GOVERN_CLAUDE_SCRIPT_IGNORE` | empty | Space-separated npm script keys `doctor`'s govern-config section may see named in CLAUDE.md without existing in `package.json` (the declared-exemption escape for optional modules) |
| `GOVERN_CONFIG_DRIFT_ACK` | empty | Space-separated knob names the hub-default knob-drift advisory in `doctor` should stop warning about (a fleet pinning a deliberate value the hub no longer defaults to) |
| `GOVERN_SKIP_BASE_CHECK` | `0` (off) | `1` skips the base-branch CI refusal in `preflight-base-ci.sh` (the ticket being worked IS the fix for the red base) |
| `GOVERN_BASE_BRANCH` | `main` | Branch name `preflight-base-ci.sh` treats as the base |
| `GOVERN_RESOLVE_TICKET` | `1` (on) | Kill switch for `resolve-ticket.sh` entirely: `0` refuses to run before any landing |
| `GOVERN_RESOLVE_STDIN_WAIT_S` | `10` | Seconds `resolve-ticket.sh` waits for the first line of a report on stdin before it uses `governor/reports/<N>.json`. An open stdin that never sends anything no longer blocks it. `file-ticket.sh` and `ticket-set.sh` wait the same time for the first line of the ticket body or field value, then write nothing and say so |
| `GOVERN_SESSION_RECONCILE` | `1` (on; off in thin) | Kill switch for the escalations component: the SessionStart reconcile hook (`templates/hooks/session-reconcile.sh`), and the escalations a gate files. `0` disables it |
| `GOVERN_SEQ_PEEK` | unset | Read-only contract for `govern::next_ticket_number`: set to `1`, the allocator computes and prints the next number WITHOUT bumping `governor/.ticket-seq` (health probes must never mutate the operator's tree) |

### CI and cadence

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_CI_INTERVAL` | `30` | Seconds between CI polls while awaiting checks |
| `GOVERN_CI_MAX_TRIES` | `60` | Polls before CI is treated as never-settling (≈30 min at the default interval) |
| `GOVERN_CI_NONE_GRACE` | `6` (s) | Gap between polls while no checks have registered yet (the first seconds of a push) |
| `GOVERN_CI_NONE_CONSEC` | `2` | Consecutive empty polls required before `await-ci.sh` concludes a PR carries no checks |
| `GOVERN_CI_ERR_MAX` | `3` | Consecutive `gh` errors before `await-ci.sh` concludes `error` instead of retrying |
| `GOVERN_OVERLAP_NUDGE` | `1` (on) | Dispatch-time hint, zero model calls: `pre-dispatch-check.sh` prints up to 5 `[overlap]`/`[overlap-dir]` lines naming any OTHER open ticket that shares a file (or, weaker, a directory) with the one you named. Log line only, never blocks and never touches the queue; `0` silences it |
| `GOVERN_GROUP_MAX` | `6` | Largest batch `pre-dispatch-check.sh` accepts in a plan (`12,14 17`: comma = one worker, space = parallel workers). A batch over the cap keeps its first `GOVERN_GROUP_MAX` members and prints every dropped ticket with its reason |
| `GOVERN_BATCH_MEMBER_TURNS` | `60` | Stop valve for a batched worker, written into its dispatch packet when a batch has more than one member: once the worker has spent this many turns on the batch, it starts no new member, finishes the one in progress, and reports the rest `parked` (not started) for a fresh dispatch |

### Worktrees

| Knob | Default | Turns on |
|---|---|---|
| `WORKTREE_BASE` | `.wt/` under the workspace root (`$SHIPLOOP_WORKTREE_HOME/<workspace folder>.wt` when that is set at setup); the scaffold writes the absolute path | Where worktrees live: `$WORKTREE_BASE/<slug>/`, one per slot. A base outside the workspace root needs the workspace trusted once (`doctor` says so) |
| `SHIPLOOP_WORKTREE_HOME` | unset | An environment variable, not a `workspace.sh` knob: one folder for every workspace's worktrees. Set when setup or a scaffold runs, it makes the default worktree base `<home>/<workspace folder>.wt`. An explicit `--worktree-base`, or the base already in `workspace.sh`, wins |
| `WORKTREE_DRIFT_GUARD` | `0` (off) | `worktree/new.sh` drift self-heal: with `1`, each freshly created worktree is compared against `origin/main`. A reused branch that is merely behind is fast-forwarded; one with real diverged commits refuses creation (exit 5) instead of surfacing as conflicts at PR time. Off by default because it mutates a fresh checkout and can refuse creation |
| `STACK_KILL_NAMES` | `node tsx npm npx next go air esbuild vite` | The command allowlist `worktree/rm.sh`'s cwd-scoped kill pass may kill inside a worktree being removed (a process dies only when its cwd sits under that worktree). The port pass cannot see a watcher child that stopped listening, and once the directory is gone the cwd string is the only identification left. Override to add your own stack's binaries; keep the operator's shell and editor out of the list |
| `WT_MAX_SLOT` | `99` | Highest allocatable worktree slot (`worktree/lib/registry.sh`). Each slot owns a `SLOT_PORT_STEP` (10)-wide port band, so the stock ceiling covers ports up to base+990 and raising it only widens the port space; it never overlaps an existing slot. Raise it only when the workspace genuinely runs that many concurrent worktrees |

All three are read via `${VAR:-default}`: uncomment the matching example in
`scripts/lib/workspace.sh`, or export the variable in your environment. The seed ships them
commented, because `/shiploop:update` appends every live assignment the hub seed carries that a
workspace lacks into every fleet on update, and each of these is a per-workspace decision.

### Where the mechanism is served from

Every hook, npm script and git hook is served from the plugin through `lib/hub-resolve.sh`; the
workspace holds no copy (a workspace scaffolded before that sheds its copies once through
`templates/migration/migrate.sh`, which parks an edited copy in `.shiploop/overrides-pending/<path>`,
served by nothing until the operator moves it to `.shiploop/overrides/`). Two things change where a
file comes from:

| Knob | Default | Effect |
|---|---|---|
| `SHIPLOOP_PLUGIN_ROOT` | unset | A hub checkout to serve every hook and npm script from instead of the installed plugin, for example a hub worktree under test (`SHIPLOOP_PLUGIN_ROOT=~/code/shiploop.wt/fix npm run govern:status`, or exported before launching `claude` for the hooks). A value with no `templates/lib/hub-resolve.sh` is refused. Unset, the plugin is found at run time: the live plugin root inside a hook, else the install Claude Code records in `installed_plugins.json`, else `~/.claude/skills/shiploop` |
| `<workspace>/.shiploop/overrides/<path>` | none | A workspace's own version of one plugin file, at its `templates/` path (`govern/verify-filter.sh`, `hooks/rules-on-touch.sh`). It runs in place of the plugin's file, and the plugin's other files are served beside it, so its sibling lookups still resolve. An override shadows every upstream fix to its file until it is removed. A session in a workspace other than the hub never edits the plugin dir: a local improvement is written as an override. SessionStart (`check-main-on-main.sh`) deletes an override once it equals the plugin's file, and reports one that differs while the plugin's file changed since the override was first seen (`override shadows a newer upstream version`; the plugin's file at that first sight is kept at `.shiploop/override-base/<path>`, delete it to re-baseline) and one not yet pushed (`unpushed override`). `/shiploop:push` sends the overrides upstream as a reviewed PR. Agent files are not served this way: Claude Code loads the plugin's agents from the plugin |

A workspace's own script (a Stop hook, a guard, a test) reaches plugin code through the same
resolver, never through a `scripts/govern/` or `scripts/hooks/` path, which the workspace no longer
holds. To run a plugin script: `bash "$ROOT/scripts/lib/hub-resolve.sh" --run govern/<x>.sh [args]`.
To source a plugin library:

```bash
export GOVERN_WS_ROOT="$ROOT"
source "$ROOT/scripts/lib/hub-resolve.sh"
export SHIPLOOP_PLUGIN_ROOT="$(shiploop_plugin_root)"
source "$(shiploop_resolve "$ROOT" govern/lib/common.sh)"
```

The two exports are what `--run` sets for a served script: without them the library takes the plugin
directory for the workspace root and never loads the workspace's helpers.

`npm run doctor` lists each tracked workspace file that still names a path that no longer exists.

### Script-level overrides (not seeded in workspace.sh)

A handful of toggles are read straight out of the environment by the one script that uses them,
via `${VAR:-default}`, and are never written into `scripts/lib/workspace.sh`. Set them as plain
environment variables if you need to change one.

| Knob | Default | Turns on |
|---|---|---|
| `GOVERN_MONITOR` | `1` (on) | The in-session plugin monitor (`tools/fleet-monitor.sh`). `0` is the kill switch: a session that wants nothing from the fleet log idles out immediately instead of staying half-alive |
| `GOVERN_WORKER_STALE_S` | `7200` (2h) | How long a subagent transcript may show no activity before `govern:status` stops listing that worker as live. A worker is an in-session subagent with no pid of its own, so this age bound is the liveness test, not `kill -0` |
| `GOVERN_SKIP_CI` | `0` (off) | Skips the CI wait before merging a PR (`templates/govern/merge-pr.sh`). `1` merges without polling `await-ci.sh` at all; the base and head checks (the PR targets the expected branch, its head is the worker's branch head) still run |
| `GOVERN_BASE_FETCH_GATE` | `1` (on) | `worktree/new.sh` and `lib/base-ref.sh` fetch from `origin` before deriving a worktree base, and refuse to create the worktree when that fetch fails, because a base taken from a stale ref is how a later merge drops an earlier PR's lines. `0` restores the best-effort fallback (branch off local main) |
| `GOVERN_SHIP_PRIMARY_GUARD` | `1` (on) | `ship.sh` refuses to run when its workspace root resolves to the primary checkout instead of a linked worktree, since it would stage and push the primary checkout's stale sub-repo HEAD in place of the worker's work. `0` disables the guard |
| `GOVERN_CI_LOG_MAX_LINES` | `120` | Tail bound on the failing-CI excerpt `templates/govern/ci-log.sh` prints (`gh run view --log-failed`, already filtered to failing steps only). `resolve-ticket.sh` prints this excerpt on stderr alongside a red-CI refusal; raising the bound defeats the point, which is bytes, not completeness |
| `GOVERN_TICKET_ROUTE_GUARD` | `1` (on) | The one-line ticket advisory `templates/hooks/router-posture-guard.sh` adds on a ticket-shaped `Agent` call that is not a worker (Router posture: off in thin). `0` silences it. The guard's one deny, a worker spawning another worker, belongs to Workers and has its own switch, `SHIPLOOP_WORKERS` |
| `GOVERN_WORKER_ALERTS` | `1` (on) | The stuck-worker alerts in `tools/fleet-monitor.sh`, active only in a session whose directory has a `scripts/lib/workspace.sh` at or above it. For any running subagent of that session, at any depth and of any type, the monitor prints one line per episode when it is silent (inside one tool call longer than that call's timeout plus `GOVERN_WORKER_SILENCE_GRACE_S`, default 300, or, outside a call, nothing written for `GOVERN_WORKER_SILENCE_S`, default 600) or repeating a failure (its last `GOVERN_WORKER_REPEAT_N`, default 5, tool calls are the same Bash command back to back, each with an error result). The line names the subagent and the command or wait, and says the advisor can `SendMessage`, `TaskStop` or leave it. A stopped subagent, a call still inside its timeout, a parent waiting on a running child, and identical commands that succeed never alert. They share the monitor's dedupe and rate limit. A Bash call with no `timeout` is measured against `BASH_DEFAULT_TIMEOUT_MS` (Claude Code's default is 120000 ms), capped at `BASH_MAX_TIMEOUT_MS`. `0` turns off only these alerts |
| `GOVERN_SWEEP_MIN_AGE` | `86400` (1 day) | The age a worktree must reach before `templates/worktree/rm.sh --sweep` may remove it: a packet-bearing worktree ages by its packet's creation timestamp, a packetless unregistered directory by its mtime. Every other sweep gate (clean, no commits beyond base that did not land through the ticket's merged PR, no unsaved commit on the branch it would delete, no live process inside) still applies, so a worktree `govern:resolve` kept because a process was running in it goes once it is idle |
| `GOVERN_BG_WAIT_GUARD` | `1` (on) | The background-task wait guard (`templates/hooks/agent-progress-guard.sh`, on `SubagentStop` and `TeammateIdle`): a child that stops while a background task it started is still unreported (read from the ledger `bg-task-ledger.sh` writes, through `govern::pending_bg_tasks_for`) is not allowed to lose that result. The hook waits for the task to finish (see `GOVERN_BG_WAIT_HOLD`) and blocks with its id, exit status and last 20 output lines, or blocks with the wait-inside-your-turn remedy. It fires even under `stop_hook_active`; Claude Code's own cap of 8 consecutive stop blocks bounds it. On `TeammateIdle` the reason goes to stderr with exit 2. `0` turns the whole check off. Scaffolded settings also set it in `.claude/settings.json` `env` |
| `GOVERN_PROPOSAL_GATE` | `1` (on) | `templates/govern/pre-dispatch-check.sh` prints `refuse:` for a ticket that carries no `**Proposed solution:**`, which `govern:dispatch` shows and which the spawn hook reports in `additionalContext` while the spawn proceeds. Deciding what the change is belongs to the advisor session, so a worker handed a bare problem statement re-derives it at the wrong tier. `0` turns the check off |
| `GOVERN_MERGE_BRANCH_GUARD` | `0` (off) | Opt-in third check of the auto-merge guard (`govern::pr_automerge_allowed`); the author and fork checks always apply. `1` requires the PR head branch must match `GOVERN_MERGE_BRANCH_RE` (default `^(ticket-[0-9]+\|sync-auto-.*)$`), or on a public repo `GOVERN_MERGE_BRANCH_RE_PUBLIC` (default adds `sl-<12 hex>`); a mismatch blocks as `bad-branch` (`merge-pr.sh` exit 5). Unset or `0` leaves only the author and fork checks |
| `GOVERN_RULES_ON_TOUCH` | `1` (on; off in thin) | The advisory PreToolUse hook (`templates/hooks/rules-on-touch.sh`) that delivers a rule pack just-in-time when you touch the surface it governs (`shell`, `worklist`, `git`, `pr`, `release`, `govern`). A path pack whose native copy is in `.claude/rules/` is left to Claude Code. `0` silences it entirely |
| `GOVERN_RULES_MAX_PACKS` | `2` | Per-call cap on how many rule packs `rules-on-touch.sh` may deliver at once. A pack the cap skips is not stamped, so it still fires on a later call |
| `GOVERN_RULES_ON_TOUCH_PACKS` | _(unset)_ | Comma-list restricting `rules-on-touch.sh` to the named packs (debugging and tests) |
| `GOVERN_RULES_STATE_DIR` | the session's state dir, `$TMPDIR/shiploop-<session>/` | Where `rules-on-touch.sh` and `claudemd-on-touch.sh` write their delivery stamps, one per session, agent and rule (tests point this at a scratch dir) |
| `GOVERN_CMD_STATE_DIR` | `GOVERN_RULES_STATE_DIR` | The same for `claudemd-on-touch.sh` alone |
| `GOVERN_RULES_LOCAL` | `scripts/rules-on-touch.local.sh` | This workspace's own rule packs: define `rules_local_triggers` and `rules_local_pack_text` there to extend the hook without editing the template |
| `GOVERN_DISPATCH_GATE` | `1` (on) | The dispatch preparer in `templates/hooks/router-posture-guard.sh`: an `Agent(subagent_type: "shiploop:worker")` call (or a workspace's own bare `worker`) whose prompt names no fresh packet (one that exists, lists every ticket in the call, and is younger than `GOVERN_DISPATCH_FRESH_HOURS`) gets one cut by the hook (`dispatch-packet.sh`). The pre-dispatch gates run beside it read-only (`GOVERN_PDC_NO_RECORD=1`: no counter bump, no escalation) and any verdict other than `proceed` is reported in `additionalContext` with the packet path while the spawn proceeds. `0` turns it off |
| `GOVERN_DISPATCH_FRESH_HOURS` | `6` | How old a dispatch packet may be before the gate above treats it as stale and asks for a fresh `govern:dispatch` |
| `GOVERN_STATUS_WORKERS` | `1` (on) | The live-worker section of `templates/govern/status.sh`, read from the newest session's subagent transcripts: dispatched-at, last tool call, idle time, pending background tasks, PR state and the tail of a gate log the worker named. `0` omits it. `GOVERN_STATUS_SUBAGENTS_DIR` points it at a specific `subagents/` directory |
| `GOVERN_STATUS_PR` | `1` (on) | Whether that section asks `gh` for the PR state of each worker's ticket: the PRs its dispatch record holds, else the ticket's head branch in each sub-repo its worktree checks out (one bounded call each). `0` skips the network call |
| `GOVERN_BG_WAIT_HOLD` | `1` (on) | Whether the background-task wait guard holds the stop while it waits for a task to finish. `0` keeps the block (the wait-inside-your-turn remedy) and never holds |
| `GOVERN_BG_WAIT_MAX_S` | `1740` | How long one stop may be held waiting. It stays under the 1800s timeout the scaffold gives the guard on `SubagentStop` and `TeammateIdle`, so the hook answers before Claude Code kills it. A task still running at the deadline, or whose output file cannot be found, gets the remedy instead. Completion is read from the line Claude Code appends to the task's output file when it ends (`[exited with code N]` or `[killed]`), an undocumented internal: a file without it reads as still running, never as an error |
| `GOVERN_BG_LEDGER` | `1` (on) | The `PostToolUse` hook (`templates/hooks/bg-task-ledger.sh`, matcher `Bash\|Monitor`, subagent calls only) that records each background launch in `governor/.bg-ledger/<agent_id>.tsv` (gitignored). `0` stops the recording, which leaves the wait guard nothing to wait on |
| `GOVERN_SESSION_SPEND` | `1` (on) | `0` stops `templates/hooks/session-spend.sh` from appending its row at Stop. The row holds the session's tokens per model, summed from its transcripts, and the change since the last Stop |
| `GOVERN_CHILD_USAGE_LINE` | `1` (on) | The hook `templates/hooks/child-usage-line.sh` (`PostToolUse` matcher `Agent`, and `UserPromptSubmit`) that gives the advisor one line per child: agent type, model, turn count and whole-run input / cache-read / cache-write / output tokens, read from the child's transcript. A background child gets a launch line naming its model, and its completion line arrives with the notification that reports it back. Numbers only. `0` silences every line |
| `GOVERN_REPORT_CAPTURE` | `1` (on) | The `SubagentStop` hook (`templates/hooks/worker-report-capture.sh`) that writes a worker's structured report to `governor/reports/<N>.json` (gitignored), one file per ticket in its dispatch, for `govern:resolve -- <N>` to read. Prose is never written. `0` turns it off |
| `BASH_DEFAULT_TIMEOUT_MS` / `BASH_MAX_TIMEOUT_MS` | `1800000` / `3600000` | Claude Code's own settings, written into `.claude/settings.json` `env` by the scaffold (an existing value is never overwritten): how long a foreground Bash runs before it is moved to the background, and the ceiling an explicit `timeout` may ask for. Raised so a long command stays in the foreground, where its result cannot be stranded |
| `GOVERN_SESSION_OPTOUT_DIR` | empty (off) | A directory of per-session markers. When set, `router-posture-reminder.sh` and `ticket-sweep-reminder.sh` exit silently for a session whose marker `<dir>/<session_id>` exists and is younger than `GOVERN_SESSION_OPTOUT_HOURS`, checked before their once-per-session marker. For a workspace whose own tooling drives some sessions. The check runs before `workspace.sh` is sourced, so set it in `.claude/settings.json` `env`, not in `workspace.sh`. Settings `env` is inherited by every subprocess the session starts (tests, eval gates, the post-merge check), so a test that spawns a reader of this folder must set the variable itself; prefer a per-user absolute path over a shared `/tmp` one, which a different session or run can match by accident |
| `GOVERN_SESSION_OPTOUT_HOURS` | `6` | How fresh a `GOVERN_SESSION_OPTOUT_DIR` marker must be to count. Same placement rule: settings `env` |
| `GOVERN_SYNC_PUSH_AHEAD` | `0` (off) | `npm run sync` pushes a sub-repo's local `main` when it is ahead of `origin/main` and not behind. Ahead and behind: it prints both counts and the `git log` command to inspect them, and pushes nothing |
| `GOVERN_PRE_DISPATCH_CHECK` | `1` (on) | Kill switch for `pre-dispatch-check.sh` entirely: `0` prints `proceed` without running any gate |
| `GOVERN_PRE_PUSH_HUB_TESTS` | `1` (on) | The hub checkout's `pre-push` git hook runs the hub's own context checks. `0` skips them (a doc-only push) |
| `GOVERN_GOTCHA_INJECT` | `1` (on) | The "Recorded gotchas" block `govern::gotcha_block` prepends to a worker's packet: `**Paths:**`-tagged entries in CLAUDE.md / learnings.md (root and per-repo) matching the files the ticket touches. `0` disables the injection |
| `GOVERN_GOTCHA_MAX` | `3` | Per-source-file cap on how many gotcha entries one block may match |
| `GOVERN_GOTCHA_MAX_BYTES` | `3000` | Byte cap on the whole injected block; past it the block is truncated with a pointer to read the files directly |
| `GOVERN_FORBIDDEN_EXTRA` | empty | Distinctive identity tokens the sync port's scrub adds to the derived org/meta/repo list (your product names, a fork's name) |
| `GOVERN_FORBIDDEN_TOKENS` | empty | When non-empty, REPLACES the whole derived token list with this curated set |
| `GOVERN_FORBIDDEN_MIN_LEN` | `4` | Repo-token length filter: derived tokens shorter than this are dropped as too generic to scrub |

### Internal contracts (not operator knobs)

Names the mechanism exports or reads across its own scripts. They carry the `GOVERN_` prefix so
they are visible and strippable as a namespace (`GOVERN_GATE_ENV_STRIP` above); none is meant for
operator use, and a test seam is marked as one.

| Name | Contract |
|---|---|
| `GOVERN_WS_ROOT` / `GOVERN_RUN` | The workspace root the resolver serves from, and the marker (`GOVERN_RUN=1`) that a process is a mechanism run, not the driver. `--run` exports both; every driver-scoped hook exits when `GOVERN_RUN` is set, and the git hooks treat a commit or push under it as a govern op (attribution trailer, harness branch-name enforcement). Only tests and an operator deliberately acting as the governor set `GOVERN_RUN` today |
| `GOVERN_MODE` | Test seam: any value other than `live` makes `pre-dispatch-check.sh` report-only — no counter bumps, no escalations, no disk or worktree probes |
| `GOVERN_NO_PUSH` | Every script's commit-push step (`file-ticket.sh`, `ticket-set.sh`, `land-resolution.sh`, `resolve-ticket.sh`, `lesson-route.sh`, `externalize-low-tickets.sh`, `sync.sh`, `sync-port.sh`, `preflight-main.sh`) stops before pushing when `1`. Tests run everything with it |
| `GOVERN_RUN_DIR` / `GOVERN_EVIDENCE_ROOT` / `GOVERN_REPORT_PATH` | Run-scoped directory override for per-ticket worker logs and the repo-visibility cache, and the evidence root a resolve exports for its validation record |
| `GOVERN_LIB_DIR` / `GOVERN_MECH_DIR` / `GOVERN_HOOKS_DIR` / `GOVERN_PROMPTS_DIR` / `GOVERN_LANDED_LIB_DIR` / `GOVERN_FACTS_WS_ROOT` / `GOVERN_FACTS_LIB_DIR` / `GOVERN_FACTS_MECH_DIR` | Where the sourced mechanism trees live, derived from the script's own path (or `GOVERN_MECH_DIR`'s override when the runner serves from elsewhere): `lib/common.sh`'s dir, the mechanism root, the hooks tree, the governor prompt scaffolds, `lib/landed.sh`'s dir, and the same three for `lib/facts.sh`. Tests point them at their fixture copies |
| `GOVERN_TICKETS_FILE` | Override for the queue file path (default `<meta-root>/queue/tickets.md`) |
| `GOVERN_TICKET_SEQ_FILE` | Override for the monotonic high-water-mark file (default `governor/.ticket-seq`) |
| `GOVERN_BOOKKEEP_LOCK` / `GOVERN_BOOKKEEP_LOCK_HELD` | Path of the bookkeeping lock (default `governor/.bookkeep.lock`) and the marker that the caller already holds it (nested writers) |
| `GOVERN_ALLOW_CONCURRENT` | Test seam: a live governor session exports it; `land-resolution.sh` uses it to relax the cross-driver re-verify |
| `GOVERN_ASSUME_MERGE_ALLOWED` | Test seam (`_GOVERN_ASSUME_MERGE_ALLOWED`): `govern::pr_automerge_allowed` short-circuits to allowed when `1` |
| `_SUITE_LOCK_TIMEOUT` | Test seam: shortens every lock wait so a test can watch a caller refuse on a held lock |
| `GOVERN_ECHO` | Dry-run marker read by `merge-pr.sh`, `post-merge-check.sh` and `externalize-low-tickets.sh` (`1` = print what would happen) |
| `GOVERN_FILE_TICKET_NO_COMMIT` / `GOVERN_EXTERNALIZE_NO_COMMIT` | `1` makes the writer stop after writing the file, before committing |
| `GOVERN_SUPPRESS_EMIT_PENDING` | `sync-port.sh` sets it so a ported session's escalations are not re-emitted |
| `GOVERN_TICKET_PART` / `GOVERN_TICKET_RAW_AWK` | The ticket field labels (`**Severity:**` …) and the awk program `lib/tickets.sh` scans a queue file with; tests re-seed them to assert field placement on the wire |
| `GOVERN_TICKET_HEADING_RE` / `GOVERN_TICKET_QUAL_RE` / `GOVERN_TICKET_GENERIC_RE` / `GOVERN_TICKET_FIELD_LABELS` | The heading, qualification and generic-block regexes, and the strict field-label list, behind `lib/tickets.sh`'s parsing |
| `GOVERN_PR_STATE_JQ` | The jq program `lib/facts.sh` reads a PR's state with (a test seam for `gh` doubles) |
| `GOVERN_EDP_PROBE_TIMEOUT_S` | Wall-clock bound (default 5s) on the cached `claude -p <flag> <value>` parse probe; `_GOVERN_EDP_TIMED_OUT`/`_GOVERN_EDP_SUPPORTED` report its verdict |
| `GOVERN_INTERRUPTED_ERROR_RE` / `GOVERN_LABEL_PERM_ERROR_RE` / `GOVERN_LESSON_CROSSCUT_RE` / `GOVERN_VALIDATION_PROSE_RE` | The mechanism's own error/regex constants (mid-stream API errors, label-permission failures, cross-cutting lesson detection, validation-shaped prose); `set` at source, so an env value never overrides them |
| `GOVERN_NA_SKIP_FILE` | Where the not-automatable counter persists (default `governor/na-skip-counts.json`) |
| `GOVERN_HUMAN_MERGE_REPOS` / `GOVERN_SELFREF_REPOS` | Derived at source time, never set by hand: which repos auto-merge does NOT cover (the merge allowlist's complement, from `wsp_is_merge_repo`), and which repos are shiploop's own; `preflight-base-ci.sh` scopes its base-CI check with the first |
| `_GOVERN_OWN_LOGIN` | Test seam: pre-seeds `govern::own_login`'s memo so a 100-PR pass never re-queries `gh api user` |
| `GOVERN_WORKER_ALERTS_STATE` | Where `worker-alerts.sh` keeps its per-session alert state (default under `$TMPDIR`) |
| `GOVERN_VALIDATION_RECORD` | Kill switch for `validation-record.sh`: `0` refuses to write a record |
| `GOVERN_SYNC_PORT_LOCK` / `GOVERN_SYNC_PORT_LOGDIR` / `GOVERN_SYNC_PORTER_PROMPT` / `GOVERN_TEMPLATE_REPO_DIR` / `GOVERN_OVERRIDES_DIR` / `GOVERN_SCAFFOLD_TEST_CMD` | `sync-port.sh`'s own seams: lock path, log directory (the port's worktree is `port-<digest>` inside it), the porter prompt override, and where the hub clone, the workspace overrides and the scaffold test command resolve |
| `GOVERN_SUITE_NO_ORPHANS` / `GOVERN_SUITE_RUN_STAMPS` | The govern test-suite runner's own knobs (`tools/run-suite.sh`): orphan-process detection (`0` skips it) and where run stamps are written |
| `GOVERN_SOME_SESSION_KNOB` / `GOVERN_TEST_AMBIENT_KNOB` / `GOVERN_ZOMBIE_KNOB` / `GOVERN_FIX_CI` / `GOVERN_ADVISOR` | Test fixtures that deliberately sit IN the `GOVERN_` namespace: the first three prove the env-strip, sandbox sweep and doctor drift checks see a `GOVERN_` name; the last two are marker strings in fixture prose and doctrine checks |

### Harness workspaces

A worker goes only when the operator asks: they name the ticket or say go, and a ticket existing is not an ask. A chat that is running a harness keeps to the run: it notes problems for the operator, and if a harness defect blocks the run it stops and tells them, because the fix lands between runs. The seed `CLAUDE.md` carries this wording.

What may change during a run is the harness's own call, and its docs decide. A harness that runs from its repo checkout and must not change mid-run sets `GOVERN_RUN_PROBE` (a script that exits 0 while a run is open) together with `GOVERN_POST_MERGE_SYNC=1`. A harness that protects its runs itself sets neither.

A saved subagent type the workspace defines itself goes in `GOVERN_HARNESS_AGENT_TYPES` (a comma list in `workspace.sh`), which the router posture guard lets through where it lets `lookup` and `investigator` through. Every other way a harness extends shiploop is in "Specialize" below.

## Specialize

Every workspace is a harness built on shiploop's generic parts (worktrees, workers, packets, PRs,
resolve, learnings). What it builds is its own, and it extends shiploop only through the seams
below. A seam is declared (a file the scaffold reads, a function name, a header); a hand-edited
settings entry or a hook that re-parses what the hub already parses is not one.

Three words for what a workspace builds:

- A **kit** is a domain a session enters: its method, a binding to one project, and its tools
  (aquanode's `seo/` and `growth/`).
- An **adapter** is a script that calls something and returns facts (`posthog-stats.mjs`,
  `logs-vercel.sh`).
- A skill, command, agent or adapter is **workspace-owned** when it lives in the workspace: the hub
  never serves it, and promoting it into the hub is not a goal.

A heavy integration (a service with its own auth or a long-lived process) is a Claude Code plugin
installed at user level, not a workspace file.

| Seam | What the workspace writes | Implemented in |
|---|---|---|
| Identity and repos | `scripts/lib/workspace.sh`: `META_NAME`, `GITHUB_ORG`, `REPOS`, ports and the knobs in this file's tables | `templates/lib/workspace.sh` |
| Repo helpers | any of `wsp_repo_slug`, `wsp_repo_localdir`, `wsp_repo_port`, `wsp_repo_cmd`, `wsp_is_merge_repo`, `wsp_is_local_first_repo` defined in `workspace.sh`; the plugin's default stands aside | `templates/lib/workspace-lib.sh` |
| Own hooks | a file `scripts/hooks/<name>.sh` whose header declares `# event:` and optionally `# matcher:`, `# timeout:`, `# component:` (a switch name: the hook is on unless it is set to `0`) and `# what:`. `/shiploop:update` registers it in `.claude/settings.json`, the hook runner switches it by its component, and `npm run doctor` lists it with every hand-written entry it finds | `scaffold.sh` (settings-merge), `templates/lib/hub-resolve.sh`, `templates/lib/profile.sh` |
| Dispatch gate | `wsp_pre_dispatch_gate <N>` in `workspace.sh`, called after the hub's gates: return 0 to proceed, 1 to skip or 2 to refuse, the reason on stdout | `templates/govern/pre-dispatch-check.sh` |
| Session-scoped hook state | a hook sources the plugin's `lib/session-state.sh` and calls `govern::hook_payload_once` (the payload, read once) and `govern::session_marker <dir> <session_id> [<hours>] [--touch]` (`seen` or `new`) | `templates/lib/session-state.sh` |
| Rules on touch | `scripts/rules-on-touch.local.sh`, defining `rules_local_triggers` and the text each trigger delivers | `templates/hooks/rules-on-touch.sh` |
| Agents | an agent file under `.claude/agents/`, its type listed in `GOVERN_HARNESS_AGENT_TYPES` | `templates/hooks/router-posture-guard.sh` |
| Commands, skills, rules | workspace-owned files under `.claude/commands`, `.claude/skills` and `.claude/rules`, which Claude Code loads | Claude Code |
| Run probe | `GOVERN_RUN_PROBE`: a script that exits 0 while a product run is live in a checkout, so a sync never moves code under it | `templates/lib/run-probe.sh` |
| Post-merge check | `GOVERN_POST_MERGE_CMD`, or `wsp_post_merge_cmd <repo>` for a command per repo | `templates/govern/post-merge-check.sh` |
| Harness as a product sub-repo | nothing: the harness is one of `REPOS`, a product repo with its own runs, docs and tests, and the workspace around it uses no extension point (inference, yukon) | |

Recipes, one line each:

- A hook: write the script, put its header at the top, run `/shiploop:update` (or, from the plugin
  folder, `bash scaffold.sh --workspace-dir <workspace> --component settings-merge`), then `npm run
  doctor` shows it. Deleting the file and updating again removes its entry.
- A hook's switch: a `# component:` name of your own is on unless set to `0`, in the environment or by
  an assignment in the workspace config (`export MY_HOOK=0`). A hook with no `# component:` line always runs.
- Test a hook by hand from the workspace root, the way Claude Code runs it, with its payload on stdin:
  `echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | bash scripts/lib/hub-resolve.sh --hook scripts/hooks/my-hook.sh; echo $?`.
  It prints nothing and exits `0` when its switch is off.
- Commit the hook, the workspace config and `.claude/settings.json` together: the settings entry
  without the file does nothing, and the file without the entry never runs.
- A gate: define the function, then `npm run govern:pre-dispatch -- <N>` prints the verdict it
  produces. `govern:dispatch` prints no spawn call on a skip or refuse; a direct worker spawn gets
  the verdict as context.
- A Stop guard: read the payload with the helper, branch on `stop_hook_active` and on the marker
  word, and print `{"decision":"block","reason":"..."}` to block, built with `jq`.
- A kit: a folder in the workspace holding its method, notes and adapters, and a way in (a skill, a
  command, or a prompt hook declared in the hooks directory).

Not seams: `.shiploop/overrides/<path>` replaces one plugin file for a local fix that goes upstream
through `/shiploop:push`; a hook entry written into `.claude/settings.json` by hand still runs, and
doctor lists it as undeclared.

The worked example is aquanode's seo kit: its method and notes in `seo/kit/` (`google-engine/`,
`rules.md`), an adapter that reads search data (`seo/kit/tools/seo-stats.mjs`), and a prompt hook,
`seo-route.sh`, that points an SEO question at the notes. Nothing of it is in the hub.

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
| `PICKER` | The family's models, highest first, `\|-separated`. It is the `/model` lineup (`tools/launcher-setup.sh` renders it into the `modelPicker` settings file, see **Launching a family** below), the set of models an advisor may name (`Model: <id>`, `govern:dispatch --model <id>`), and the ladder a spawn is ranked on: a model's rank is its position here, with the `[1m]` suffix ignored |
| `WINDOW` | Optional. The context window every id in the family serves, in tokens. Set, the launcher exports it as `CLAUDE_CODE_MAX_CONTEXT_TOKENS` and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` and the settings file gives each bare id that `autoCompactWindow`; Claude Code knows the window only of its own model names, so without it a bare `glm-*` id is metered against 200k and compacts early. Left out (the shipped `claude.conf`), the launcher sets no window and the settings file carries none |
| `ROLE_<role>` | One model per shiploop role: `advisor`, `worker`, `worker_retry`, `investigator`, `investigator_retry`, `lookup`. The key is the agent type with dashes taken as underscores |
| `TIER_ORDER` | The roles highest first. The first role is the family's top model; no role's model may sit above the previous one's on `PICKER` |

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
  printed `Agent` call names the
  role's type, carries no `model` param, and its prompt starts with the `Model: <id>` line. `--model`
  takes a `PICKER` model; an alias is refused with the family's models listed. `worker-retry` is the
  worker on its one retry, on the family's top model; `investigator-retry` is the investigator's.
- **The ladder.** The router caps a spawn against the profile's `PICKER` order, highest first: every
  family model ranks whether or not a role runs on it. No shipped script launches a headless
  `claude`, so there is no launch-model clamp to cap beyond that.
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
family is wired the same way on any machine. It writes four things and nothing else:

| Writes | What |
|---|---|
| `~/.claude/settings-<family>.json` | Regenerated on every run, byte for byte the same for the same profile: `"model"` set to `SESSION_MODEL` (the start model), the `PostModelSwitch` hook below, a `modelPicker` row per `PICKER` id, `replaceBuiltInOptions: true`, and with `WINDOW` set an `autoCompactWindow` per bare id. The label is derived from the id (`glm-5.3-flash[1m]` is "GLM 5.3 Flash"); the description names the highest `TIER_ORDER` role that runs the id ("Advisor tier"), or says that no shiploop role does |
| `~/.shiploop/launchers/<family>.conf` | Created only when absent, mode 600, holding `BASE_URL`, `AUTH_TOKEN` and `API_TIMEOUT_MS` as placeholders. The installer never reads, prints or overwrites it: fill the two values in by hand |
| `~/.shiploop/launchers/remember-model.sh` | That hook, a copy of `tools/remember-model.sh` refreshed on every run. It needs `jq`; without it nothing is remembered |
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

A launched session starts on the model last picked with `/model` in that family. Claude Code saves a
pick to the user settings every family shares, so the hook also records it in
`~/.shiploop/last-model/<family>`, and `<family>()` exports that as `ANTHROPIC_MODEL`, which outranks
every settings file. Before a first pick, or when the recorded name is not on `PICKER`, the start
model is `SESSION_MODEL`. A pick for one session only (`s` in the picker) is not recorded, and
`--continue` or `--resume` keeps the resumed session's own model. To go back to `SESSION_MODEL`,
delete the file.

A plain `claude` launch has no installer, so a pick made in a family can still become its start
model. To give it the same memory, register `bash "$HOME/.shiploop/launchers/remember-model.sh"` as a
`PostModelSwitch` hook in `~/.claude/settings.json` (it records under `claude` when no profile is
active) and have a `claude()` wrapper export `ANTHROPIC_MODEL` from `~/.shiploop/last-model/claude`.

A run is validated before anything is written. An unknown family, a profile without
`SESSION_MODEL` or `PICKER`, a `WINDOW` that is not a whole number, an id
that is not a plain model name, or an rc whose markers are missing on one side, duplicated, or out
of order, leaves every file untouched. One finding does not block: a `<family>()` defined outside
the block, which shadows it or is shadowed by it depending on order. Remove that definition.

The hub checkout's path is resolved at install time, so after moving or re-cloning the hub, run the
installer again. The block calls `claude` by name, so a `claude()` wrapper already in the rc still
runs; the `claude` family's own function is the one exception and goes through `command claude`, or
it would call itself.
