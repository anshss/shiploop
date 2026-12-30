# Governor escalations

Parked decisions awaiting the operator. An entry is added under "## Open" by a dispatch gate (repeated
failures of one ticket, or one skipped as not automatable time after time) when escalations are on
(`GOVERN_SESSION_RECONCILE`: on in the full profile, off in thin), or by hand. A worker never writes
this file: a parked worker says why in its report, and resolving it prints that. Format of an open entry
(the heading needs the long dash after the number, or the entry is not read):

```
### #N — <short title>           (under "## Open")
- **Reason:** why it's blocked
- **Question:** the specific decision needed
- **Options:** A / B / C (if known)
- **Answer:** _(operator fills this in)_
- **Disposition:** _(operator: do-the-work | defer | mitigated | keep-open)_
- **Make this a rule?:** _(yes + the rule text → appended to preferences.md)_
```

Answer by replacing the whole placeholder on the Answer and Disposition lines, there is no separate
script for this. A field still reading `(operator` counts as unanswered. The first word of Disposition
decides what happens; only a blank Disposition falls back to a token in Answer.

## Lifecycle

An entry does not by itself stop a dispatch: it sits under `## Open` until answered and applied.

With escalations on, every session start applies answered entries and writes the unanswered ones to
`governor/pending-escalations.json`, and the session asks you about them in one batch. With them off
(the thin profile) nothing runs at session start. Either way, both steps run by hand:

```
bash scripts/lib/hub-resolve.sh --run govern/escalations-emit-pending.sh
bash scripts/lib/hub-resolve.sh --run govern/escalations-apply-answers.sh
```

What applying does with each Disposition:

- **`do-the-work`**: the entry moves to `## Resolved` and the ticket stays in `queue/tickets.md`, to
  dispatch again.
- **`defer`** (won't do, keep manual): the ticket block moves to `queue/tickets-parked.md`, renumbered
  to that queue's max+1, and the entry moves to `## Resolved`. Use it when the work is still TODO but
  off the live queue.
- **`mitigated`** (harm already zero, accept the current state): the ticket block is removed from
  `queue/tickets.md` and the entry moves to `## Resolved` with a "resolved, mitigated" note. The ticket
  is closed, not parked.
- **`keep-open`** or unanswered: left exactly as is.
- **Make this a rule?** answered with rule text: appended to `governor/preferences.md`, which from then
  on goes to every worker in its dispatch packet.

A resolved entry moves to `## Resolved` with the answer and a dated resolution note.

## Open

_(none yet)_

## Resolved

_(none yet)_
