#!/usr/bin/env bash
# pre-dispatch-check.sh — the pre-spawn gates, as one entry point (shiploop 1.19.2, the loop purge).
#
# The gates are FAIL-OPEN by construction: a false "skip"/"refuse" silently drops real work, so only
# positive evidence may withhold a dispatch. These assertions pin that posture, not the individual
# gate logic (each gate keeps its own dedicated test).
#
#   1. an ordinary open ticket verdicts "proceed".
#   2. an NA-marked ticket verdicts "skip: ..." (positive evidence, so withholding is allowed).
#   3. exactly ONE line of verdict on stdout, always (the caller parses it).
#   4. GOVERN_PRE_DISPATCH_CHECK=0 forces "proceed".
#   5. an unknown ticket number does not refuse work: fail-open to "proceed".
#   6. the depends-on gate: an item whose **Depends on:** blocker is still in the queue skips, and
#      the blocker itself still proceeds.
#   7. the failure-streak breaker: GOVERN_MAX_TICKET_FAILS
#      consecutive failed/timeout/budget-exceeded/early-abort outcomes in ticket-history.jsonl skip
#      the dispatch and file ONE systemic-blocker escalation. A history whose trailing outcome is
#      resolved (or that has no history at all) never trips it, and a resolved outcome RESETS the
#      streak. This is the gate with no successor anywhere else: an item that fails CLEANLY every
#      attempt (worker converges, opens a PR, CI never passes) trips none of spawn-worker's live
#      early-abort signals, so without this it burns a fresh worker forever with no operator signal.
#   8. cross-driver re-verify: an item another session already resolved and PUSHED is gone from
#      origin/main, so this session skips it instead of burning a second worker on answered work.
#   9. the workspace gate: wsp_pre_dispatch_gate in workspace.sh, called after every hub gate. Exit
#      0 proceeds, 1 skips and 2 refuses with its stdout as the reason; any other exit (a command
#      that does not exist included), or a 1 with no reason, proceeds and prints the function's
#      stderr as information; in a plan, a refused member drops out and the rest still proceed.
#  10. saved reports nobody resolved count: two failed ones trip the breaker, a reporting-only run
#      books nothing, and the escalation names the override.
#  11. one live worker: a transcript that names the ticket's packet, written since the dispatch and in
#      the last 45 minutes, skips; --again, a finished worker, an old transcript or one about another
#      packet proceed; a dispatch with no transcript yet is a note.
#  12. a number the queue does not hold is refused by that name; a block whose **Landed:** line names
#      the merged PR dispatches; a sub-repo with no remote is a note.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

PDC="$DIR/../pre-dispatch-check.sh"
[[ -f "$PDC" ]] || { echo "SKIP: pre-dispatch-check.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"

mk_ws_stub "$T"
mkdir -p "$T/queue"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #50 — backend: tighten the retry ladder

**Severity:** Low

Done when: the ladder stops at three.

---

## #51 — ops: rotate the provider credential by hand in the console

**Severity:** Low

**NOT govern-automatable:** requires a human in a third-party console; no API exists.

Done when: rotated.

---

## #52, frontend: use the new retry ladder

**Severity:** Low

**Depends on:** #50

Done when: the frontend stops at three too.
TIX
( cd "$T" && git add -A && git commit -qm init )

run_pdc() { ( cd "$T" && bash "$PDC" "$1" 2>/dev/null ); }

out50="$(run_pdc 50)"
assert_contains "$out50" "proceed" "1. an ordinary open ticket verdicts proceed"
assert_eq "$(printf '%s\n' "$out50" | grep -c .)" "1" "3. the verdict is exactly one line"

out51="$(run_pdc 51)"
assert_contains "$out51" "skip" "2. an NA-marked ticket verdicts skip"

outk="$( cd "$T" && GOVERN_PRE_DISPATCH_CHECK=0 bash "$PDC" 51 2>/dev/null )"
assert_eq "$outk" "proceed" "4. GOVERN_PRE_DISPATCH_CHECK=0 forces proceed"

out99="$(run_pdc 99)"
assert_contains "$out99" "proceed" "5. an unknown ticket fails OPEN (never silently drops work)"

# ── 6. the depends-on gate ───────────────────────────────────────────────────────────────────────
out52="$(run_pdc 52)"
assert_contains "$out52" "skip" "6. an item whose Depends on: blocker is still queued skips"
assert_contains "$out52" "#50"  "6. ...and the skip names the unmet blocker"
assert_contains "$out50" "proceed" "6. ...while the blocker itself still dispatches"

# ── 7. the failure-streak breaker ──────────────────────────────────────────────────────────
# The counter's only input is governor/ticket-history.jsonl, written by resolve-ticket.sh and by
# spawn-worker's own ledger. Drive it to threshold with real rows and assert the gate fires; then
# prove a clean history (and a streak a `resolved` outcome broke) does NOT withhold a dispatch.
HIST="$T/governor/ticket-history.jsonl"
mkdir -p "$T/governor"
esc_count() { grep -c '^### #50 ' "$T/governor/escalations.md" 2>/dev/null | tr -d ' '; }
run_streak() { ( cd "$T" && bash "$PDC" 50 2>/dev/null ); }

printf '## Open

## Resolved
' > "$T/governor/escalations.md"
: > "$HIST"
assert_contains "$(run_streak)" "proceed" "7. an EMPTY history never withholds a dispatch (fail-open)"

printf '{"ticket":50,"run":"r1","status":"failed","ts":1}
' > "$HIST"
assert_contains "$(run_streak)" "proceed" "7. ONE failure is below GOVERN_MAX_TICKET_FAILS=2, so it still dispatches"

# Two consecutive failures = the default threshold.
printf '{"ticket":50,"run":"r1","status":"failed","ts":1}
{"ticket":50,"run":"r2","status":"timeout","ts":2}
' > "$HIST"
out_streak="$(run_streak)"
assert_contains "$out_streak" "skip" "7. two consecutive failed/timeout outcomes skip the dispatch"
assert_contains "$out_streak" "systemic blocker" "7. ...and the verdict says WHY (systemic blocker, not another retry)"
assert_eq "$(printf '%s
' "$out_streak" | grep -c .)" "1" "7. the streak verdict is still exactly one line"
assert_eq "$(esc_count)" "1" "7. exactly ONE systemic-blocker escalation is filed for the streak"
# Re-running must not file a SECOND escalation while the first is still open.
run_streak >/dev/null
assert_eq "$(esc_count)" "1" "7. a second dispatch attempt does not re-file the escalation"

# A `resolved` outcome AFTER the failures breaks the streak: the item is workable again.
printf '## Open

## Resolved
' > "$T/governor/escalations.md"
printf '{"ticket":50,"run":"r1","status":"failed","ts":1}
{"ticket":50,"run":"r2","status":"timeout","ts":2}
{"ticket":50,"run":"r3","status":"resolved","ts":3}
' > "$HIST"
assert_contains "$(run_streak)" "proceed" "7. a resolved outcome RESETS the streak (trailing-only, never a lifetime tally)"

# Another ticket's failures never count against this one.
printf '{"ticket":7,"run":"r1","status":"failed","ts":1}
{"ticket":7,"run":"r2","status":"failed","ts":2}
' > "$HIST"
assert_contains "$(run_streak)" "proceed" "7. the streak is keyed PER ITEM (another item's failures do not block this one)"

# ── 8. cross-driver re-verify against origin/main ────────────────────────────────────────────────
# A concurrent session (or a different machine) may have resolved and pushed the item between the
# moment it was picked and the moment a worker would be spawned. Positive evidence that it is GONE
# from origin/main withholds the dispatch; anything inconclusive (no remote, fetch fails, file
# missing) fails OPEN, which is what every other case in this file already exercises.
X="$(mktemp -d)"; trap 'rm -rf "$T" "$X"' EXIT
git init -q --bare "$X/origin.git"
mk_ws_stub "$X/ws"
mkdir -p "$X/ws/queue"
( cd "$X/ws" && git init -q && git config user.email t@t && git config user.name t
  printf '# Tickets

## #60, only on this checkout

**Severity:** Low

Done when: done.
' > queue/tickets.md
  git add -A && git commit -qm "local only" >/dev/null
  git remote add origin "$X/origin.git"
  # origin/main deliberately does NOT carry #60: publish an EMPTY queue file as main.
  printf '# Tickets
' > queue/tickets.md
  git add -A && git commit -qm "published without it" >/dev/null
  git branch -M main >/dev/null 2>&1 || true
  git push -q origin main
  # Put the item BACK in the working checkout only, so local says "open" and origin says "gone".
  printf '# Tickets

## #60, only on this checkout

**Severity:** Low

Done when: done.
' > queue/tickets.md
  git add -A && git commit -qm "restore locally" >/dev/null ) >/dev/null 2>&1

out60="$( cd "$X/ws" && GOVERN_WS_ROOT="$X/ws" GOVERN_NO_PUSH=0 bash "$PDC" 60 2>/dev/null )"
err60="$( cd "$X/ws" && GOVERN_WS_ROOT="$X/ws" GOVERN_NO_PUSH=0 bash "$PDC" 60 2>&1 >/dev/null )"
assert_contains "$out60" "proceed" "8. an item no longer on origin/main still proceeds (the advisor decides)"
assert_contains "$err60" "origin/main" "8. ...with a warning that names origin/main"

# ── 9. the workspace gate ────────────────────────────────────────────────────────────────────────
: > "$HIST"
cat >> "$T/scripts/lib/workspace.sh" <<'WSG'
wsp_pre_dispatch_gate() {
  case "${WSG_MODE:-}:$1" in
    proceed:*) echo "looked at #$1" >&2; return 0 ;;
    skip:*) echo "#$1 needs a diagnosis first"; return 1 ;;
    refuse:*) printf 'refused by\nthe workspace\n'; return 2 ;;
    bare:*) return 1 ;;
    odd:*) echo "gate broke" >&2; return 5 ;;
    missing:*) wsg_no_such_command_xyz "$1"; return ;;
    plan:99) echo "#99 is not ready"; return 2 ;;
  esac
  return 0
}
WSG
wsg() { ( cd "$T" && GOVERN_WS_ROOT="$T" WSG_MODE="$1" bash "$PDC" "${@:2}" 2>"$T/wsg.err" ); }
assert_eq "$(wsg proceed 50)" "proceed" "9. exit 0 proceeds"
assert_contains "$(cat "$T/wsg.err")" "looked at #50" "9. ...and its stderr is shown as information"
assert_eq "$(wsg skip 50)" "skip: #50 needs a diagnosis first" "9. exit 1 skips with the function's reason"
assert_eq "$(wsg refuse 50)" "refuse: refused by the workspace" "9. exit 2 refuses, a multi-line reason on one line"
assert_eq "$(wsg bare 50)" "proceed" "9. a skip with no reason proceeds"
assert_contains "$(cat "$T/wsg.err")" "no usable verdict" "9. ...and says so"
assert_eq "$(wsg odd 50)" "proceed" "9. any other exit proceeds"
assert_contains "$(cat "$T/wsg.err")" "exited 5" "9. ...naming the exit"
assert_contains "$(cat "$T/wsg.err")" "gate broke" "9. ...and the function's stderr"
assert_eq "$(wsg missing 50)" "proceed" "9. a gate calling a command that does not exist proceeds"
assert_contains "$(cat "$T/wsg.err")" "exited 127" "9. ...and prints the failure as information"
assert_eq "$(wsg skip 51)" "skip: body marked 'NOT govern-automatable' (not govern-automatable; handle interactively): no worker burned" \
  "9. a hub gate that already decided wins: the workspace gate runs last"
plan_out="$(wsg plan 50 99)"
assert_contains "$plan_out" "#99: refuse: #99 is not ready" "9. in a plan, the refused member is named with its reason"
assert_contains "$plan_out" "plan: 50" "9. ...and the rest still proceed"


# ── 10. saved reports nobody resolved ────────────────────────────────────────────────────────────
Y="$(mktemp -d)"; S="$(mktemp -d)"; trap 'rm -rf "$T" "$X" "$Y" "$S"' EXIT
mk_ws_stub "$Y"
export CLAUDE_CONFIG_DIR="$Y/claude"
mkdir -p "$Y/queue" "$Y/governor/reports" "$Y/scripts/worktree/lib" "$Y/scripts/govern/lib" "$Y/.worktrees"
cp "$DIR/../../worktree/lib/registry.sh" "$Y/scripts/worktree/lib/"; cp "$DIR/../lib/lock.sh" "$Y/scripts/govern/lib/"
printf '## Open\n\n## Resolved\n' > "$Y/governor/escalations.md"
printf '# Tickets\n\n## #50, a ticket\n\n**Files:** alpha/a.sh\n\n**Proposed solution:** do it.\n\nDone when: done.\n\n---\n\n## #51 — kept open\n\n**Proposed solution:** do it.\n\nDone when: the rest.\n**Landed:** https://github.com/acme/alpha/pull/77, 2026-12-30; the clauses above remain\n' > "$Y/queue/tickets.md"
( cd "$Y" && git init -q && git config user.email t@t && git config user.name t && git add -A && git commit -qm init )
y() { ( cd "$Y" && bash "$PDC" "$@" 2>"$Y/err" ); }
yrows() { jq -r .status "$Y/governor/ticket-history.jsonl" 2>/dev/null | tr '\n' ' '; }
fail_once() { printf '{"status":"failed","n":%s}' "$1" > "$Y/governor/reports/50.json"; }
fail_once 1
( cd "$Y" && GOVERN_PDC_NO_RECORD=1 bash "$PDC" 50 >/dev/null 2>&1 )
assert_eq "$(yrows)$([[ -e "$Y/governor/reports/50.json" ]] && echo saved)" "saved" "10. a run that only reports books nothing"
assert_eq "$(y 50)" "proceed" "10. one failed report dispatches again"
assert_eq "$(yrows)" "failed " "10. ...and is on the ledger"
y 50 >/dev/null; assert_eq "$(yrows)" "failed " "10. asking again counts nothing twice"
fail_once 2; out="$(y 50)"
assert_contains "$out" "failed 2 consecutive dispatches" "10. the second failed report trips the breaker"
assert_contains "$out" "GOVERN_MAX_TICKET_FAILS=3" "10. ...and the verdict says how to override it"
assert_contains "$(cat "$Y/governor/escalations.md")" "GOVERN_MAX_TICKET_FAILS=3" "10. ...as does the escalation"
assert_not_contains "$(cat "$Y/governor/escalations.md")" "worker.jsonl" "10. ...which names no file that nothing writes"
printf '{"ticket":50,"status":"resolved","ts":3}\n' >> "$Y/governor/ticket-history.jsonl"
assert_eq "$(y 50)" "proceed" "10. a resolved row resets the streak"
rm -f "$Y"/governor/reports/* "$Y/governor/ticket-history.jsonl"

# ── 11. one live worker ──────────────────────────────────────────────────────────────────────────
ago() { # <file> <minutes>: set its mtime
  local at=$(( $(date +%s) - $2 * 60 ))
  touch -d "@$at" "$1" 2>/dev/null || touch -t "$(date -r "$at" +%Y%m%d%H%M.%S)" "$1"
}
record() { # <minutes ago>
  jq -nc --arg at "$(jq -nr --argjson m "$1" 'now - $m * 60 | floor | todate')" --arg p "$Y/wt/t50" \
    '{slots: [], tickets: {"50": {ticket: 50, primary: 50, worktree: "t50", path: $p, createdAt: $at}}}' > "$Y/.worktrees/registry.json"
}
SUB="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$Y" | sed 's/[^A-Za-z0-9]/-/g')/sess-1/subagents"; mkdir -p "$SUB"
TR="$SUB/agent-w1.jsonl"
transcript() { # <packet path>
  jq -nc --arg p "$1" '{type: "user", message: {role: "user", content: "Resolve #50. Read your packet at \($p) first and follow it."}}' > "$TR"
  printf '{"type":"assistant","message":{"content":[{"type":"text","text":"working"}]}}\n' >> "$TR"
}
live() { ( source "$DIR/../lib/common.sh"; govern::ticket_worker_live "$1" ); }
record 60; transcript "$Y/wt/t50/.dispatch-packet.md"; ago "$TR" 12
assert_eq "$(live 50)" "12 t50" "11. ticket_worker_live prints the minutes and the worktree"
SKIP="skip: a worker on #50 was active 12 min ago in t50; pass --again to dispatch anyway"
assert_eq "$(y 50)" "$SKIP" "11. a fresh transcript skips the ticket"
assert_eq "$(y --again 50)" "proceed" "11. --again proceeds"
assert_contains "$(cat "$Y/err")" "active 12 min ago" "11. ...and still says a worker is active"
assert_contains "$(y 50,51)" "#50: $SKIP" "11. a plan skips the live member"
assert_contains "$(y 50,51)" "plan: 51" "11. ...and dispatches the other"
assert_contains "$(y 50,51 --again)" "plan: 50,51" "11. --again reaches a plan's members"
printf '{"status":"failed"}' > "$Y/governor/reports/50.json"; ago "$Y/governor/reports/50.json" 5
assert_eq "$(y 50)" "proceed" "11. a worker that reported does not hold the ticket"
assert_eq "$(ls "$Y/governor/reports" | grep -c '^50\.[0-9]*\.json$') $(live 50)" "1 " "11. ...nor once its report has moved aside"
rm -f "$Y"/governor/reports/* "$Y/governor/ticket-history.jsonl"
printf '{"status":"failed"}' > "$Y/governor/reports/50.1.json"; ago "$Y/governor/reports/50.1.json" 90
assert_eq "$(live 50)" "12 t50" "11. a report older than the dispatch says nothing about this worker"
rm -f "$Y"/governor/reports/*
ago "$TR" 50; assert_eq "$(y 50)" "proceed" "11. a transcript quiet for 50 minutes proceeds"
record 5; ago "$TR" 12
assert_eq "$(y 50)" "proceed" "11. a transcript older than the dispatch proceeds"
assert_contains "$(cat "$Y/err")" "#50 was dispatched 5 min ago in t50 and no worker transcript exists yet" "11. ...with a note while the dispatch is fresh"
record 60; transcript "$Y/wt/t5/.dispatch-packet.md"
assert_eq "$(y 50)" "proceed" "11. a transcript about another packet proceeds"
rm -f "$Y/.worktrees/registry.json"; transcript "$Y/wt/t50/.dispatch-packet.md"
assert_eq "$(y 50)" "proceed" "11. no dispatch record proceeds"
record 60; rm -rf "$CLAUDE_CONFIG_DIR"
assert_eq "$(y 50)" "proceed" "11. no transcripts to read proceeds"

# ── 12. missing, kept open, no remote ────────────────────────────────────────────────────────────
assert_eq "$(GOVERN_PROPOSAL_GATE=1 y 999)" "refuse: no ticket #999 in queue/tickets.md" "12. a number the queue does not hold is named as missing"
assert_eq "$(GOVERN_PROPOSAL_GATE=1 y 50)" "proceed" "12. ...and one it does hold still dispatches"
printf '#!/usr/bin/env bash\n[[ "$2 $*" == "list "*acme/alpha* ]] && echo "[{\\"number\\":${PRN:-77},\\"state\\":\\"MERGED\\",\\"url\\":\\"https://github.com/acme/alpha/pull/${PRN:-77}\\",\\"mergedAt\\":\\"2999-01-01T00:00:00Z\\"}]"\nexit 0\n' > "$S/gh"; chmod +x "$S/gh"
kept() { PATH="$S:$PATH" GOVERN_MERGED_PR_PROBE=1 PRN="$1" y 51; }
assert_eq "$(kept 77)" "proceed" "12. a kept ticket dispatches: its Landed line names the merged PR"
assert_contains "$(kept 78)" "alpha#78" "12. ...a later merged PR it does not name still skips"
assert_contains "$(kept 7)" "alpha#7 " "12. ...and #7 is not read out of #77"
sed 's|https://github.com/acme/alpha/pull/77|alpha#77|' "$Y/queue/tickets.md" > "$Y/q" && mv "$Y/q" "$Y/queue/tickets.md"
assert_eq "$(kept 77)" "proceed" "12. the Landed line may name the PR as repo#num"
git init -q "$Y/alpha"
assert_eq "$(y 50)" "proceed" "12. a sub-repo with no remote still proceeds"
assert_contains "$(cat "$Y/err")" "alpha has no git remote" "12. ...with a note"
git -C "$Y/alpha" remote add origin https://example.invalid/x.git; y 50 >/dev/null
assert_not_contains "$(cat "$Y/err")" "no git remote" "12. ...which goes away with a remote"

assert_done
