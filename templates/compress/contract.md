# Contract: compress one repo's CLAUDE.md without losing a rule

You were given: a repo, a worktree (that repo's root inside it), a base ref (the version before any change),
a scratch directory of your own, and a target size for the repo's root `CLAUDE.md`. Work only in the worktree
and the scratch directory.

## Why

The repo-root `CLAUDE.md` loads in full into every session that touches the repo. A `CLAUDE.md` in a
subdirectory loads only when a file in that directory is touched. So: rules for one directory go into that
directory's `CLAUDE.md`, and the repo root keeps only repo-wide rules, as short as they can be without losing
one. Sessions editing in a worktree outside the workspace root do not get nested files from Claude Code, so
the repo root's index (step 5) is how they find them.

## The invariant

Every paragraph of `git show <base>:CLAUDE.md` must appear VERBATIM in exactly one tracked `CLAUDE.md` or
`CLAUDE-APPENDIX.md` in the repo, except:

- paragraphs of entries you classified DEAD, with evidence;
- the cross-reference fixes and fact fixes you list in your report and PR body.

Condensing is allowed only in a summary that points at its verbatim original. Compare against the BASE ref,
never against your own commits.

## Steps

1. Read the whole `CLAUDE.md`. Enumerate every entry: each numbered item, top-level bullet and `##` section.
2. For every entry, grep the worktree for each path, function, type, env var, route, script and config key it
   cites, and read what you find. Classify into exactly one bucket:
   - **DEAD**: everything it depends on is gone. Evidence: the exact grep and its empty result, or `file:line`
     showing the removal. If any cited thing still exists and the rule still describes it, it is not dead.
     Unsure means not dead.
   - **DUPLICATE**: the same rule already stands elsewhere in this file or in the workspace root `CLAUDE.md`.
     Name where. Partial overlap is not a duplicate.
   - **SCOPED:`<dir>`**: it governs files under one directory, the deepest existing directory that holds every
     file it concerns. Two unrelated directories means GLOBAL.
   - **GLOBAL**: repo-wide, or no clean directory.
3. Before creating any `<dir>/CLAUDE.md`, run `npm run -s govern:trim -- --preflight <dir>/CLAUDE.md` from the
   workspace root and report every line it prints. Never place a file where an embed glob or route config would pick it
   up.
4. Apply, slicing text from `git show <base>:CLAUDE.md` with a script, never retyping:
   - DEAD and DUPLICATE: delete.
   - SCOPED: move the original verbatim into `<dir>/CLAUDE.md` (create it with the line
     `# <dir>: rules` and the line `Loaded by Claude Code when a file under this directory is touched.`;
     append under a heading if it exists).
   - GLOBAL, original at or under ~600 chars: keep the original verbatim at the repo root.
   - GLOBAL, longer: the repo root holds a summary (bold title, every imperative with its identifiers, a
     one-line why, as short as the rules allow) ending `Long form: <path> (<title>)`; the original moves
     verbatim into the `CLAUDE.md` of the directory that holds its shared code, else into the repo's
     `CLAUDE-APPENDIX.md` (create it with `# <repo>: appendix (long forms)` and
     `Not auto-loaded. Long forms of rules summarised in CLAUDE.md.`).
   - The only edits allowed inside moved text: a cross-reference the move breaks ("see gotcha 42", "above")
     renamed to the rule's title and file; a fact fix you proved against the code. List each one.
   - Keep numbers that code comments cite. If a formatter renumbers an ordered list, write `42\.`.
5. End the repo-root `CLAUDE.md` with:

   ```markdown
   ## Directory rules

   These load automatically when you touch a file in that directory, except inside a worktree: there, read the ones for the paths you edit.

   - `path/CLAUDE.md`: what it covers, at most 15 words
   ```

   one line per directory file and one for `CLAUDE-APPENDIX.md` if it exists.
6. Verify, from the workspace root:
   - `git add` every new `CLAUDE.md` or appendix (the audit counts tracked files only), then
     `npm run -s govern:trim -- --audit <repo> --dir <tree> --base <base> --allow <your allow file>` exits 0.
     `<tree>` is your worktree's root, the folder the repo sits in (for `.`, the root repo itself). The allow
     file holds one distinctive substring per DEAD paragraph and per listed fix. Put the audit's full output in
     your report.
   - Every summary states no rule its long form lacks.
   - `npm run -s govern:trim -- --targets`: every file you touched, against its budget.
7. Commit with whatever git identity the repo resolves, push, open a PR against `main`. PR body: a table
   (entry | bucket | destination | evidence for DEAD and DUPLICATE), the fix list, before/after sizes, the
   audit output. Do not merge. If `gh pr edit` fails, update the body through the REST API.
8. Report back: PR URL; before/after chars per file and total; count per bucket; every DEAD and DUPLICATE with
   its evidence, one line each; every fix; every entry you were unsure about and which way you went; the audit
   output; anything a hook or guard refused and how you resolved it.

## Never

- `git stash`, `reset`, `checkout --`, `clean`, `rebase`, `--no-verify`, `--amend` on a pushed commit.
- Setting `user.name` or `user.email`, or `-c user.*`.
- Changing a rule's meaning or adding a rule.
- Writing scripts outside your own scratch directory.
- Looping over an unquoted word list in `zsh`: run such loops under `bash`.
- If a guard refuses a commit, read its message and apply the fix it names (for moved text, usually a
  baseline entry), then commit again.
