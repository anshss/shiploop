---
description: Find why a CI run failed, the cause and not just the state, and decide what it needs.
argument-hint: "[repo] [--run <id> | --pr <N> | --branch <name>]"
allowed-tools: Bash, Read
---

Diagnose a failed CI run from its cause.

1. Run `npm run why-failed -- $ARGUMENTS` (no arguments: the newest failed run on the current
   branch of the only repo). It prints the failed jobs and steps, the FIRST error in their log with
   the lines before it, and what the commit changed.
2. Read the first error, not the last lines: the tail of a CI log is usually the runner giving up.
   If the excerpt is cut short, rerun with `--lines 200`.
3. Say what kind of failure it is, with the line that shows it: the code (the change broke
   something), the test (it asserts something no longer true), the environment (a runner or OS
   difference, a missing secret, a version), an outside service, or flaky (passes on rerun with no
   change; say how you checked).
4. Tie it to the change: which file in "changed in that commit" explains the error. If none does,
   say so; the cause may be older than this commit (check the last green run's commit).
5. Propose the fix and how you will verify it. Do not rerun CI hoping it passes unless step 3
   found flaky with evidence.
6. If this cause has shown up before, offer to make it shorter next time: a rule for the area, a
   local check that catches it before push, or a line in `learnings.md` (the ability habit).
