---
description: Compress this workspace's CLAUDE.md files (root, sub-repo, appendix) by cutting dead rules and moving mechanically-triggered rules into just-in-time rule packs. Operator-triggered, never automatic.
allowed-tools: Bash, Read, Edit, Write, Agent
---

# /shiploop:compress

> **The ONLY thing that compresses a `CLAUDE.md` or an appendix.** Nothing automatic ever edits those
> files. `govern/claudemd-trim.sh` (operator-invoked, as `govern:trim`; `doctor` reports what it
> classifies) detects and reports only (`trim: CLAUDE.md <size>/<budget> chars, <N> compression
> candidate(s) - run /shiploop:compress`), and `bash scripts/lib/hub-resolve.sh --run
> govern/claudemd-trim.sh --apply <hash>` moves one pre-approved block of the root `CLAUDE.md`.
> Everything else happens here, with an operator watching.

The rules-on-touch hook runs from the plugin. The file it runs (the plugin's, or this workspace's
override of it) is:

```bash
ROT="$(bash -c 'source scripts/lib/hub-resolve.sh && shiploop_resolve "$PWD" hooks/rules-on-touch.sh')"
```

## What is compressible, and the lever for each

Three kinds of file, each with its own lever. `--targets` lists the ones that exist, with bytes, the
budget (`SHIPLOOP_CLAUDEMD_MAX_CHARS`, default 14000, the budget `lesson-route` enforces on all of them),
under/over, and the load class:

| Target | Load class | Lever |
|---|---|---|
| root `CLAUDE.md` | every-turn | **Delivery**: move mechanically-triggered rules into rule packs |
| a sub-repo's `CLAUDE.md` | in-repo | The same method. Its edits land through that sub-repo's worktree PR, its packs go in `scripts/rules-on-touch.local.sh` keyed on that repo's paths, and a rule about one file may instead become a `**Paths:**` gotcha entry |
| `CLAUDE-APPENDIX.md` (root or sub-repo) | on-demand | **Correctness**, not delivery: it is not re-sent per turn, so delete dead entries, delete duplicates of pack text or of `CLAUDE.md`, cut an incident to its rule (git history keeps the story), fix stale claims |

`CLAUDE.md` is re-sent to the model in full on every turn, so a rule that only matters while editing a
shell script is charged to every session that never opens one. For the every-turn file this command
reduces that per-turn tax **without deleting a live rule**; a rule whose mechanism is gone is dead and
is cut (Step 3).

**The lever is delivery, not prose.** On the workspace this method came from, a wording-only pass over
the whole file bought 759 chars (2.9%) because the file was already at its hand-compressed floor. The
same file then dropped 26,511 -> 18,830 chars (-29%) with no live rule removed, purely by moving
mechanically-triggered rules into the rules-on-touch hook. Do not open this command by rewriting
sentences.

**Sort by DETECTABILITY, never by frequency.** Frequency was tested as a sort key and rejected: a rule
that fires rarely but prevents a destroyed box is high value *precisely because* nobody recalls it,
which argues for just-in-time delivery, not against it. The only question that decides a live block is
whether its trigger is mechanically detectable from a tool call.

**Measure with the script, never inline awk.** This body is substituted with the invocation's arguments
before you read it, so a positional-parameter snippet written here gets eaten. Every measurement below
is a `claudemd-trim.sh` mode.

---

## Step 1 - Measure every target and every section

Do not skip this. It is what proves where the mass actually is, and it usually contradicts the guess.

```bash
TRIM="bash scripts/lib/hub-resolve.sh --run govern/claudemd-trim.sh"
$TRIM --targets
$TRIM --sections                       # the root CLAUDE.md, largest section first
$TRIM --sections CLAUDE-APPENDIX.md    # any file --targets listed
```

`--sections` marks a section over `GOVERN_LESSON_MAX_CHARS` (default 600 bytes, the per-section cap
`doctor` reports as informational). Report both tables to the operator before touching anything, and
name the target(s) that are over budget: that is the scope of this run.

## Step 2 - Read the candidates the detector found

For the root file, `governor/claudemd-trim-proposals.md`. For any other target, run the same detection
against it (it prints, and writes nothing):

```bash
$TRIM --file <path as --targets printed it>
```

Each candidate carries a class:

| Class | Meaning |
|---|---|
| `dead-citation` | every path, knob or `npm run` script it cites is provably gone (a knob that only a `.md` still names is gone) |
| `duplicate` | an exact duplicate of another block |
| `jit-candidate` | mechanically detectable trigger: it can become a rule pack (never assigned in an appendix, which is not re-sent) |
| `judgment` | no checkable citation: never a candidate on the detector's say-so, see Step 3 |

The detector proves death only for backticked citations. A rule with no backticked citation is invisible
to it, so Step 3 is what catches the rest.

## Step 3 - Open the mechanism, then classify EVERY block into exactly one bucket

Not just the proposed ones: every block in every in-scope file.

**First, open the mechanism each resident rule describes**: the hook, script, knob or npm script it
names or relies on. A rule that exists to compensate for a mechanism that has since been removed or
changed is **dead**: cut it (root and sub-repo files move it to the appendix only when its history is
worth keeping, otherwise delete it, and git history keeps the text). Check at least: that a cited
`npm run <script>` exists in that repo's `package.json`, that a cited knob is still read by code and
not only by a doc, and that a guard a rule says "exists" still exists. **"Judgment" applies only to
live rules**; it is never the bucket for a rule you did not check.

Then, for each live block:

1. **Automatic already** - a hook or a guard already enforces it and the resident prose merely
   restates it. This is the strongest cut: the rule is not moving, it is already mechanical.
2. **Mechanically detectable trigger** - can become a rules-on-touch pack, keyed off
   something readable from the tool call itself (a `*.sh` path, a `git` command, `gh pr`, a `VERSION`
   write, a path under `scripts/govern/`).
3. **Pure judgment, no trigger** - **STAYS RESIDENT.** Name every one of these explicitly in your
   report so the operator sees what was deliberately kept, not what was overlooked. A judgment rule
   left in `CLAUDE.md` is a decision, not an omission.

For an appendix target the buckets are: dead (cut), duplicate of pack text or of `CLAUDE.md` (cut),
incident write-up (cut to its rule), stale claim (fix), keep.

## Step 4 - Safety-net audit, BEFORE cutting anything

For each candidate that is not dead, grep the hook text AND `CLAUDE-APPENDIX.md` and confirm the full
text exists somewhere recoverable:

```bash
grep -n "<distinctive token>" "$ROT" scripts/rules-on-touch.local.sh CLAUDE-APPENDIX.md
```

If a rule has no long form anywhere, **write the long form first, in its own commit, then cut.**
Never cut a live rule whose only copy is the one being cut.

**Check the appendix budget before moving a long form into it** (`--targets`). When a move would cross
the budget, trim the appendix first (Step 3's appendix buckets), and treat the pack text in the hook as
the recoverable copy instead of restating it in the appendix: the pack carries the imperative, and
copying it into a file that is itself over budget only relocates the cost.

## Step 5 - Move the text VERBATIM

Copy the imperative into the pack unchanged. Never paraphrase on the way out: a paraphrase is an
uncontrolled edit to a rule, made by whoever happened to run the compression, and it will not be
reviewed as one. Where the long form is worth keeping, it belongs in `CLAUDE-APPENDIX.md`; the pack
carries the imperative.

A rule that is specific to THIS workspace does not belong in the template. Put it in
`scripts/rules-on-touch.local.sh` (`rules_local_triggers` + `rules_local_pack_text`), which the hook
sources if present and nothing in shiploop ever writes. A rule for every workspace goes in the
plugin's hook through a PR against the hub (an override of `hooks/rules-on-touch.sh` and
`/shiploop:push`).

**Every workspace-local pack needs a both-direction test in the workspace**, because the hub's pack
test never sees `scripts/rules-on-touch.local.sh`. Write `scripts/test-rules-on-touch.local.sh`: pipe a
PreToolUse JSON probe through the real hook with one pack selected and a throwaway state dir, expect
FIRE on real invocations and silence on near-misses (a `grep` for the command, an `echo` of it, a
commit message that mentions it, an edit of an unrelated file):

```bash
# one row per case: <FIRE|silent>|<Bash|Edit>|<command or file path>
while IFS='|' read -r want tool target; do
  st="$(mktemp -d)"
  out="$(jq -nc --arg t "$tool" --arg c "$target" \
    '{tool_name:$t, session_id:"t", tool_input:(if $t=="Bash" then {command:$c} else {file_path:$c} end)}' \
    | GOVERN_RULES_STATE_DIR="$st" GOVERN_RULES_ON_TOUCH_PACKS=<pack> \
      bash scripts/lib/hub-resolve.sh --hook hooks/rules-on-touch.sh 2>&1)"
  rm -rf "$st"
  if grep -q 'RULES/<pack>' <<< "$out"; then got=FIRE; else got=silent; fi
  [ "$got" = "$want" ] || echo "FAIL want=$want got=$got: $target"
done <<'CASES'
FIRE|Bash|<a real invocation>
silent|Bash|grep -n <the command> CLAUDE.md
silent|Bash|echo <the command>
CASES
```

The same test also checks that the workspace `CLAUDE.md` pack index (Step 6) names each local pack. An
over-broad suppression turns a false positive into a silently missing rule, which is worse than the
noise. A pack added to the hub's hook needs the same two directions in
`templates/hooks/test-rules-on-touch.sh`.

## Step 6 - Leave the one-line pack index in `CLAUDE.md`

Load-bearing. Without it, a session on a turn where no pack fires does not know the rules exist:

> **N rule packs are delivered JUST-IN-TIME by the rules-on-touch hook (PreToolUse), not resident
> here**: `shell` · `worklist` · ... They fire when you touch that surface, in workers too (a worker
> loads this file, but not the appendix or a sub-repo's CLAUDE.md, and a pack carries text this file
> does not). Assume they exist; read the script if you need one early.

The hub's pack test checks the line in the hub's own seed `CLAUDE.md`, not in a workspace's, and not
for workspace-local packs: the workspace-local test from Step 5 is what holds this workspace's index to
its packs.

"in workers too" is the part that matters: a non-fork worker loads the root CLAUDE.md, which no longer
holds a rule this command moved out, and not the appendix where its long form lives, so the pack is how
that rule reaches the worker, at the moment of the touch.

## Step 7 - Coverage audit, and do not commit without it

For each removed LIVE rule, pick a distinctive token and grep the hook, the appendix, and the remaining
core. Print `OK` or `LOST` per rule and require a final `ALL COVERED` line (a rule cut as dead is not
in this list: it has nothing to cover):

```bash
lost=0
while IFS= read -r tok; do
  if grep -qF "$tok" "$ROT" scripts/rules-on-touch.local.sh CLAUDE-APPENDIX.md CLAUDE.md 2>/dev/null; then
    printf 'OK   - %s\n' "$tok"
  else
    printf 'LOST - %s\n' "$tok"; lost=1
  fi
done < removed-tokens.txt
[ "$lost" -eq 0 ] && echo "ALL COVERED"
```

No `ALL COVERED` line means no commit.

## Step 8 - Run the hook against real recent traffic

Replay actual recent tool calls through `"$ROT"` before shipping. All three known
false-positive defenses were found this way and only this way:

- Five packs fired on one call and buried the one that mattered -> a per-call cap of 2, and a pack the
  cap skips is NOT stamped as delivered, so it still fires later.
- `grep -n P1001 notes.md` false-fired an action pack -> a leading search or read command (`grep`,
  `rg`, `cat`, `sed`, `awk`, `head`, `tail`, `ls`, `find`, `jq` and friends, after leading `VAR=x`
  assignments are stripped) never triggers an action pack. `grep -r` is exempt from that exemption,
  because a recursive sweep IS a governed action, but it feeds only packs keyed on searching: a sweep
  whose PATTERN is `gh pr` must not fire the pr pack.
- A heredoc body mentioning a command false-fired its pack -> truncate the command probe at the first
  `<<`, because a heredoc body is data, not command text.

Then run the pack test suites in the FOREGROUND and report real counts. The hook's suite ships inside
the installed plugin, so it runs from the plugin root as well as from a hub checkout; the workspace's
own local-pack test (Step 5) runs beside it:

```bash
PLUGIN="$(bash -c 'source scripts/lib/hub-resolve.sh && shiploop_plugin_root')"
bash "$PLUGIN/templates/hooks/test-rules-on-touch.sh" 2>&1 | tail -20
bash scripts/test-rules-on-touch.local.sh 2>&1 | tail -20
```

## Step 9 - Show the diff, get an explicit go/no-go

Print the diff and the before/after byte counts for every file touched (`--targets` again), and **wait
for the operator to say go.** State the counts in the commit message. A sub-repo file's edit goes through
that sub-repo's own worktree and PR, never the main checkout.

## Step 10 - State the floor honestly

Some mass is irreducible: commands, paths, routing facts, the sub-repo table. And judgment rules stay
resident **by design, not by omission**. Report the floor as a number **per target**, with the
`--sections` table behind it, and do not promise a second pass will find another 29% when the remaining
mass is the floor.
