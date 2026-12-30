---
description: Compress the files a session loads (CLAUDE.md, appendices, rule packs; reports MEMORY.md) without losing a rule. Operator-triggered, never automatic.
allowed-tools: Bash, Read, Edit, Write, Agent
---

# /shiploop:compress

> **The ONLY thing that compresses a file a session loads.** Nothing automatic ever edits one.
> `govern:trim` (`bash scripts/lib/hub-resolve.sh --run govern/claudemd-trim.sh`) measures, detects and
> audits; `doctor` reports what is over budget; `govern:trim --apply <hash>` moves one pre-approved block
> of the root `CLAUDE.md`. Everything else happens here, with an operator watching.

A `CLAUDE.md` exists to guide the session that enters its code. Past a size it backfires: the session
carries the whole file whether or not a line applies, and Claude Code's own guidance is to keep each file
under about 200 lines because longer ones are followed less reliably. shiploop holds several sub-repos, so
every one of these files is in scope, not just the root.

## How each file reaches a session

Every decision below rests on these mechanics. Do not compress a file before you know which row it is.

| File | When it loads |
|---|---|
| root `CLAUDE.md` (and `CLAUDE.local.md`, `.claude/rules/*.md` without `paths:`) | every turn, every session |
| a sub-repo's `CLAUDE.md`, or any `CLAUDE.md` deeper in a repo | in full, the first time the session reads, writes or edits a file in that directory, and it stays until compaction; only for paths under the directory the session was launched in |
| the same files inside a worktree outside the workspace root | never by Claude Code; `claudemd-on-touch.sh` delivers the chain on Read/Edit/Write (not on a Bash `cat`), and a file over 9,500 chars arrives as a pointer to read it, not as its text |
| `CLAUDE-APPENDIX.md` (root or sub-repo) | never; read when a line points at it |
| a rule pack | by `rules-on-touch` on Write/Edit/Bash (never Read), once per agent (the session and each subagent), and again for the session after a compaction. A hook string over 10,000 chars reaches the model only as a file path plus a 2,000-char preview, so a pack stays at or under 4,500 chars (two can fire on one call) |
| project `MEMORY.md`, `~/.claude/CLAUDE.md` | every turn; the operator's files, report only |

So a sub-repo file is paid by every session that touches that repo for any reason, and a rule about one
directory belongs in that directory's own `CLAUDE.md`, where it loads only for work there.

```bash
TRIM="bash scripts/lib/hub-resolve.sh --run govern/claudemd-trim.sh"
```

## Step 1 - Census: every loaded file, and what sessions actually received

```bash
$TRIM --targets            # every loadable file: chars, budget, state, load class
$TRIM --loaded --days 7    # what transcripts show sessions received, by path and by hook
$TRIM --sections <target>  # largest section first, for any row --targets printed
```

Budgets: root `SHIPLOOP_CLAUDEMD_MAX_CHARS` (default 14000), sub-repo root 15000, deeper files 8000, rule
pack 4500. Report both tables to the operator before touching anything. The scope of this run is every row
over budget. If `--loaded` prints a `worktree gap` line, say so: sessions editing in worktrees are not
getting these files at all, and fixing that is `claudemd-on-touch.sh`, not compression.

`MEMORY.md` and the user-global file are report-only: propose shorter index lines (one line per memory,
detail lives in the memory file) and let the operator edit them.

## Step 2 - Open the mechanism, then classify EVERY entry

Every numbered entry, bullet and section of every in-scope file, not just the large ones. For each, grep
every path, symbol, env var, route, script and knob it cites, and read what you find. `$TRIM --file <path>`
also lists candidates (`dead-citation`, `duplicate`, `jit-candidate`, `judgment`); it proves death only for
backticked citations, so this step still reads everything.

| Bucket | Rule |
|---|---|
| DEAD | everything it depends on is gone. Evidence required: the exact grep and its empty result, or `file:line` showing the removal. If any cited thing still exists and the rule still describes it, it is not dead. Unsure means not dead. |
| DUPLICATE | the same rule already stands elsewhere in this file or in the root `CLAUDE.md`. Name where. Partial overlap is not a duplicate. |
| SCOPED:`<dir>` | it governs files under one directory: the deepest existing directory that holds every file it concerns. A rule spanning two unrelated directories is GLOBAL. |
| GLOBAL | repo-wide, or no clean directory. |
| COMMAND (root only) | its trigger is readable from a Bash command (`git`, `gh pr`, a version bump): a rule-pack candidate. |

A partly stale entry is not dead: keep its original verbatim (Step 3) and drop the dead clause only in its
summary, listed as a fact fix.

## Step 3 - The levers, and the invariant they all keep

**The invariant.** Every paragraph of the file's pre-change version survives VERBATIM in exactly one loaded
or on-demand file, except paragraphs of DEAD entries and a listed set of cross-reference and fact fixes.
Condensing is allowed only in a summary that points at its verbatim original. Step 6 proves it.

| Kind | Lever |
|---|---|
| sub-repo root `CLAUDE.md` | SCOPED entries move verbatim into `<dir>/CLAUDE.md`. GLOBAL entries stay at the root: the original verbatim if it is at or under ~600 chars, else a summary (bold title, every imperative with its identifiers, a one-line why, as short as the rules allow) ending `Long form: <path> (<title>)`, whose original moves verbatim into the directory file that owns its shared code, or into `<repo>/CLAUDE-APPENDIX.md`. |
| deeper `CLAUDE.md` | the same, one level down |
| root `CLAUDE.md` | COMMAND entries become rule packs (at or under 4,500 chars, text moved verbatim); everything else follows the sub-repo lever, long forms in the root `CLAUDE-APPENDIX.md` |
| `CLAUDE-APPENDIX.md` | correctness, not size: delete dead entries and duplicates, cut an incident to its rule only where the rule itself survives verbatim elsewhere, fix stale claims |

Every sub-repo root that gains directory files ends with this index, one line per file. It is load-bearing:
a session editing in a worktree finds the directory files through it.

```markdown
## Directory rules

These load automatically when you touch a file in that directory, except inside a worktree: there, read the ones for the paths you edit.

- `path/CLAUDE.md`: what it covers, at most 15 words
```

A root that lost rules to packs keeps the one-line pack index (`N rule packs are delivered just-in-time by
the rules-on-touch hook ...: name, name. They fire when you touch that surface, in workers too.`), so a turn
where no pack fires still knows the rules exist.

## Step 4 - Preflight every new file location

```bash
$TRIM --preflight <dir>/CLAUDE.md
```

A markdown file in a new place can trip automation that watches paths: a workflow `paths:` filter (image
rebuilds, deploys), a deploy-drift or release-coverage script that diffs a path list, a `//go:embed` glob, a
Next.js route extension. Fix each in the same push, in the workspace's own automation (exclude `*.md`), or
pick another directory. A check that turns red for a docs-only change sends the next session into a
pointless ship or release.

## Step 5 - Move by script, never by retyping

Slice each original out of `git show <base>:CLAUDE.md` with a script and write it to its destination. The
only edits allowed inside moved text:

- cross-references the move breaks ("see gotcha 42", "above", "the section below"): name the rule by its
  title and file instead;
- fact fixes you proved against the code, each listed for the audit and the PR body.

Keep numbering that code comments cite. If a formatter renumbers ordered lists, write the number as `42\.`
so it survives. A new directory file starts with `# <dir>: rules` and the line `Loaded by Claude Code when a
file under this directory is touched.` If a workspace guard refuses moved text (a pre-commit check keyed on
file path), follow the fix the guard prints; never `--no-verify`.

## Step 6 - Audit, and do not commit without it

```bash
$TRIM --audit <repo> --dir <tree> --base <pre-change ref> --allow <allow-file>
```

`--dir` is the root of the tree holding the change: the worktree's root, the folder the repo sits in (for
`.`, the root repo itself). Without it the audit reads the main checkout, not your change. `git add` every new
`CLAUDE.md` or appendix first: only tracked files count.

The allow file holds one distinctive substring per DEAD paragraph and per listed fix. The audit must exit 0:
every other paragraph of the base version is verbatim somewhere, and every backticked identifier in a
`Long form:` summary exists in its long form. Always pass `--base` as the ref BEFORE your changes; auditing
against your own earlier commit checks the rewrite against itself. Then, yourself:

- read every root summary against its long form: it states every imperative and nothing the long form lacks;
- run the grep behind every DEAD claim;
- `$TRIM --targets` again and compare each touched row to its budget.

For rule packs, also prove both directions with the workspace's pack test (fires on a real invocation; silent
on a `grep`, an `echo`, a commit message that mentions the command, an unrelated edit), and replay recent
traffic through the hook: the per-call cap is 2, a leading search command never fires an action pack, and a
heredoc body is not command text.

## Step 7 - More than one repo: fan out

One worktree and one child per repo (`npm run worktree:new -- compress-<repo> --only <repo>
--skip-bootstrap`), every child handed the same contract:

```bash
PLUGIN="$(bash -c 'source scripts/lib/hub-resolve.sh && shiploop_plugin_root')"
cat "$PLUGIN/templates/compress/contract.md"
```

Give each child the contract path, its repo, its worktree, its base ref, its own scratch directory (children
sharing one overwrite each other's scripts) and a root target size. Children open PRs and never merge. Run
Step 6 yourself on every PR before merging, whatever the child reports: a child's own coverage check proves
only what it chose to check. Run loops over word lists under `bash`, not `zsh`, which does not split an
unquoted variable into words.

## Step 8 - Merge, then check what the merge touched

Merging needs the operator's go unless this workspace's rules let you merge. Squash-merge with a real
subject. Fast-forward each main checkout. Run `doctor` and the workspace's deploy and release checks: a
docs-only merge must read clean. Ship only where a real deploy path changed, and never let a ship start
anything billable (a post-ship smoke run that rents a machine) without the operator's go. Delete the
worktrees and branches.

## Step 9 - State the floor per target

Report before/after chars per file and the `--sections` table behind each root. Short originals and
summaries are the floor: judgment rules stay resident by design. Do not promise a second pass will find much
once a root holds only those.
