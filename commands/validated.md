---
description: Record durable, git-tracked evidence that a ticket was actually validated (interactive-session twin of the governor's auto-promotion).
allowed-tools: Bash, Read
---
# /shiploop:validated

Record a ticket as validated: write the durable, git-tracked evidence summary at
`.claude/shiploop/validation/ticket-<N>-<slug>.md` so this session's proof survives after the ticket
block is gone. `$ARGUMENTS` is the ticket number `<N>` (optionally followed by free-text context,
e.g. `/shiploop:validated 94 the restore round-tripped clean`).

**Load-bearing division of labor:** you gather and state the evidence; the write itself goes through
`govern/validation-record.sh` (the workspace's `validation:record` npm script runs it through the
resolver), the SAME script the governor's resolve path calls on a
passing autonomous validation. This command is the interactive twin: before it existed, a
ticket you validated BY HAND in a live session recorded nothing durable, since only a
governor-dispatched resolve ever populated the committed sink founder-os context cites as proof.

## Before calling the script: is what you have actually evidence?

**Reading the source and concluding it looks correct is NOT evidence.** Evidence is empirical: a
real id (deployment id, PR number, request id), real command output, a screenshot, a PASS/FAIL
verdict from something you actually ran or observed this session (a live deploy, a `gstack browse`
walkthrough, a test suite's real output, a database query's actual rows). If all you have is "I read
the code and the logic is right," stop: that is not validation, and recording it as such would
misrepresent what happened. Go run the thing first, or leave the ticket unvalidated.

## What to do

1. **Parse `<N>`** from `$ARGUMENTS` (leading integer). Refuse if it isn't a number.
2. **Find the ticket's title.** If the ticket's `## #N` heading still exists in `queue/tickets.md`
   (or `tickets.md` at the workspace root, check both), read the title from that heading. If the
   block is already gone (you resolved and deleted it earlier this session), use the title you
   already know from that work, never invent one.
3. **Collect the PR(s)**, if any, that this validation rode in on, as `<repo>#<number>` (e.g.
   `alpha#142`). Zero or more.
4. **State the evidence** in your own words: the empirical thing from the section above. Keep it
   to what you actually observed: ids, output, verdict. Multi-line evidence is fine; write it to a
   scratch file and pass `--evidence-file` instead of trying to cram it into one shell argument.
5. **Gather the structured fields** so the record can be found and weighed later. Ask when one is
   not obvious from the session; never invent a value.
   - `--sha <repo>=<sha>` for each sub-repo the test exercised: its `git rev-parse HEAD` at the
     moment the test passed (repeat the flag per repo).
   - `--env <name>`: where it ran (`prod`, `staging`, `local`).
   - `--paths "<path> ..."`: the paths the test covered, as `<repo>/<path>` from the workspace
     root. The ticket's `**Where:**` paths are the usual answer.
   - `--proved "<one line>"`: the one thing the run established, e.g. `restore round-trips
     byte-identical on prod`.
6. **Call the script**:
   ```bash
   bash scripts/lib/hub-resolve.sh --run govern/validation-record.sh \
     --ticket <N> --title "<title>" \
     --evidence "<what you actually observed, PASS/FAIL and all>" \
     --pr <repo>#<number> \
     --sha <repo>=<sha> --env <name> --paths "<repo>/<path> ..." --proved "<one line>" \
     --source "interactive session" --gating self
   ```
   Repeat `--pr` and `--sha` for each one. Omit a structured flag you have no value for; the
   record then simply carries no line for it. Cite any screenshot or log file by path in the
   evidence: untracked files it names are copied into the tracked sink beside the record (relative
   paths resolve against the current directory, or `--evidence-root <dir>`).

`--gating self` is not optional and not a formality: it stamps the record as **self-attested**, meaning
you asserted this evidence and nothing mechanical checked it. The resolve path passes `--gating machine`
instead, because a structured report had to claim a real live test before the writer could be reached.
A later reader weighs the two differently, which only works if you never claim the stronger one.

7. **Report the printed path** to the operator (the script prints ONLY the repo-relative path on
   stdout). If it says the file already existed, that means someone already recorded this ticket:
   say so rather than treating it as a failure.

Never clobbers a pre-existing (possibly hand-richer) summary: a second call for the same ticket is
always safe, and simply confirms the existing record. Nothing here writes to `tickets.md`; ticket
bookkeeping (deleting a resolved ticket's block, filing a new one) is the ticket-sweep Stop hook's
job, not this command's.

## Finding a record later

`npm run validation:find -- <path|word>...` lists records by covered path, each marked `current`
(no commit since its verified sha touches those paths), `stale` (with the commits since) or
`unstructured` (written before the fields existed: read it to judge), and records related by word.
A `current` record proves what its `proved:` line says, in its `env:`; whether that is the claim
you need is your call, so read it before standing in for a new run.
