#!/usr/bin/env bash
# pre-dispatch-check.sh — ONE entry point for the pre-spawn gates a session should run BEFORE
# dispatching a worker on ticket N.
#
# This script is the ONE place these gates run: a plain interactive session dispatching a worker
# directly, or via `Agent(subagent_type: "worker")`, calls it first, so no dispatch path can skip
# a gate another path enforces. Every gate below reuses the existing implementation verbatim,
# never reimplemented.
#
# Usage:  pre-dispatch-check.sh [--again] <N>
#         pre-dispatch-check.sh [--again] <N>[,<N>...] [<N>[,<N>...] ...]     (a PLAN: comma = one worker,
#                                                                     space = parallel workers)
# --again (anywhere on the line) dispatches a ticket whose worker is still active, see gate 5.
# A single bare `<N>` keeps the single-ticket output: one verdict line, nothing
# else. Two or more arguments, OR a single argument containing a comma, is a PLAN: every gate below
# still runs once per named ticket exactly as it always has (a `skip`/`refuse`'d member just drops
# out of its batch), then each batch is checked mechanically for composition: no dependency inside a batch (either
# direction), every member resolves to the same sub-repo (a ticket with no determinable sub-repo
# never blocks this, fail-open), and batch size at most GOVERN_GROUP_MAX (default 6).
# Plan-mode output: one line per named ticket
# (`#N: <verdict>`), one line per member a composition check drops (`#N: dropped from batch <i>:
# <reason>`), then a final `plan: <batch1>|<batch2>|...` line naming exactly what still proceeds,
# comma-joined per batch, omitting a batch left empty.
#
# Verdict on stdout, exactly one line, one of:
#   proceed                — every gate passed (or was inconclusive); dispatch a worker.
#   skip: <reason>         — this ticket needs no worker right now (NA-marked, already a public
#                            issue, merged PR, an unmet dependency, a failure streak, or the
#                            workspace gate's own reason). Not an error.
#   refuse: <reason>       — the ticket carries no proposal, is folded, its local copy is stale, or
#                            the workspace gate refuses it.
# A block missing from origin/main and a hub-ahead file are `warning:` lines on stderr and never
# change the verdict.
# Exit code is always 0 unless the invocation itself is malformed or a required tool is missing —
# the verdict text on stdout is what a caller branches on, not the exit code. The checks on
# external state (disk, git, gh, the hub diff) are fail-open: an inconclusive one resolves to
# "proceed", because a false "skip"/"refuse" silently drops real work, so only POSITIVE evidence
# short-circuits dispatch. Two gates are deliberately not fail-open: the proposed-solution gate
# (gate 6) refuses a ticket with no proposal, and the plan checks (dependency, sub-repo, size)
# drop a member that fails one from its batch, named with its reason.
#
# Gates, in order:
#   0. disk pre-flight           (GOVERN_MIN_FREE_GB, default 5GB), a full disk must not
#                                 masquerade as a worker failure
#   1. NA-marker auto-skip       (govern::not_automatable_tickets), plus the chronic-skip streak
#                                 bump and its one-time permanent-park escalation
#   2. already-a-public-issue    (govern::tickets_already_issues,
#                                 GOVERN_SKIP_ISSUE_TICKETS, default on)
#   3. cross-driver re-verify    (govern::ticket_present_on_origin) still on origin/main? A block
#                                 gone from origin/main prints a stderr warning and dispatch
#                                 proceeds: an unpushed or failed-push filing reads the same.
#   3b. merged-PR mirror probe   (govern::ticket_merged_pr; GOVERN_MERGED_PR_PROBE=0 off) an open
#                                 block whose PR is already MERGED on origin skips as
#                                 bookkeeping-only instead of re-implementing merged work.
#   4. depends-on gate           (govern::ticket_deps) every **Depends on:** #K landed?
#   5. live worker              (govern::ticket_worker_live) a worker on this ticket wrote its
#                                 transcript in the last 45 minutes and has not reported: skip,
#                                 unless --again. Unreadable transcripts proceed; a dispatch under
#                                 10 minutes old with no transcript yet is a stderr note
#   5b. failure-streak breaker    (GOVERN_MAX_TICKET_FAILS default 2) an item that failed /
#                                 timed out / blew its budget on the last N attempts is escalated
#                                 as a systemic blocker instead of burning another worker. A saved
#                                 report that is not "resolved" is put on the ledger first, by
#                                 resolve-ticket.sh, so an attempt nobody resolved still counts
#   6. proposed-solution gate    (govern::ticket_proposal) refuses a ticket with no **Proposed
#                                 solution:**; the advisor must decide what the change is before
#                                 dispatching a worker on it. A number with no block in the queue
#                                 is refused before gate 3, by that name. Ships ON, GOVERN_PROPOSAL_GATE=0 is
#                                 the kill switch. THIS GATE APPLIES ONLY TO A NUMBERED-TICKET
#                                 WORKER DISPATCH (this script's input is a ticket number or a plan
#                                 of them): it is never in the path of an advisor's own read-only
#                                 data-collection child: that child is spawned directly, is not
#                                 "dispatching a worker on ticket N", and so never calls this
#                                 script at all. Nothing here needs to distinguish the two; the
#                                 non-overlap is structural, not a runtime check.
#   7. overlap nudge             (govern::overlap_nudge) advisory only, stderr, never a verdict
#   8. preserved-worktree note   a registered worktree named t<N> or t<N>-<slug> still on disk,
#                                 stderr only, never a verdict; worktree/new.sh --adopt is what
#                                 acts on it
#   8b. no-remote note          a sub-repo the ticket touches has no git remote, so a worker cannot
#                                 open a PR there: stderr only, never a verdict
#   9. workspace gate            wsp_pre_dispatch_gate <N>, when workspace.sh defines it: exit 0
#                                 proceed, 1 skip and 2 refuse with the reason on stdout, anything
#                                 else proceeds with its stderr printed as information
#
# NOT ported here (deliberately out of scope): the per-ticket CLAIM lock and the "resume an existing
# open PR" adoption. A concurrent-dispatch race is now
# the same shape as any other concurrent-session race the BK_LOCK/CAS protocol already serializes at
# LAND time.
#
# Kill switch: GOVERN_PRE_DISPATCH_CHECK=0 prints "proceed" unconditionally, in either mode.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"

if [[ "${GOVERN_PRE_DISPATCH_CHECK:-1}" == "0" ]]; then
  echo "proceed"
  exit 0
fi

PDC_AGAIN=0
PDC_ARGS=()
for _a in "$@"; do
  if [[ "$_a" == "--again" ]]; then PDC_AGAIN=1; else PDC_ARGS+=("$_a"); fi
done
[[ "${#PDC_ARGS[@]}" -ge 1 ]] || govern::die "usage: pre-dispatch-check.sh [--again] <N>[,<N>...] [<N>[,<N>...] ...]"
set -- "${PDC_ARGS[@]}"

# A run that only REPORTS (GOVERN_PDC_NO_RECORD=1, which the spawn hook sets) never bumps the
# NA-skip counter or files an escalation: the verdict was already recorded by the run that cut the
# packet, and a hook recomputing it on every spawn would count one verdict many times.
pdc_records_state() {
  [[ "${GOVERN_MODE:-live}" == "live" && "${GOVERN_PDC_NO_RECORD:-0}" != "1" ]]
}

# The sub-repos a ticket touches that are git checkouts with no remote. A ticket that names no path
# in a known sub-repo is judged by the only sub-repo there is, else by none.
pdc_repos_without_remote() { # <N> -> "name<TAB>dir" lines
  local p r d named=" "
  while IFS= read -r p; do
    for r in ${REPOS[@]+"${REPOS[@]}"}; do
      if [[ "$p" == "$r"/* && "$named" != *" $r "* ]]; then named="$named$r "; fi
    done
  done < <(govern::ticket_paths "$1" "$TICKETS_FILE" 2>/dev/null || true)
  if [[ "$named" == " " && "${#REPOS[@]}" -eq 1 ]]; then named=" ${REPOS[0]} "; fi
  for r in $named; do
    d="$(govern::repo_localdir "$r" 2>/dev/null || true)"
    [[ -n "$d" && -e "$d/.git" ]] || continue
    if [[ -z "$(git -C "$d" remote 2>/dev/null || echo unknown)" ]]; then printf '%s\t%s\n' "$r" "$d"; fi
  done
  return 0
}

# ── every existing gate, for exactly ONE ticket. Prints the verdict; RETURNS (never exits) so a
# plan can call this once per named ticket in the same process. Byte-identical gate logic and
# order to the pre-batching script -- see the header table above. ──────────────────────────────
pdc_gate_one() {
  local N="$1"
  [[ "$N" =~ ^[0-9]+$ ]] || govern::die "not a ticket number: '$N'"

  # ── 0. disk pre-flight ────────────────────────────────────────────────────────────────────
  local _free_gb
  if [[ "${GOVERN_MODE:-live}" == "live" && -z "${GOVERN_WORKTREE_CMD:-}" ]]; then
    _free_gb="$(df -k "$HOME" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}')"
    if [[ "${_free_gb:-99}" -lt "${GOVERN_MIN_FREE_GB:-5}" ]]; then
      echo "skip: disk low (${_free_gb}GB < ${GOVERN_MIN_FREE_GB:-5}GB). Free space or resolve escalations to reclaim parked worktrees, then dispatch again"
      return 0
    fi
  fi

  # ── 1. NA-marker auto-skip, plus the chronic-skip streak ───────────────────────────────────
  # The streak counter is file-backed (governor/na-skip-counts.json via govern::na_skip_bump), so it
  # persists across dispatches: a ticket auto-skipped as NOT-automatable for
  # GOVERN_NA_NUDGE_AFTER (default 3) consecutive dispatches gets ONE escalation recommending the
  # operator defer it permanently, guarded by has_open_escalation so it is never re-filed while the
  # prior recommendation is still open. Pruning the counter for tickets that are no longer NA happens
  # on every invocation, so a re-marked or resolved ticket can never fire a stale nudge.
  local _na_set="," _na_hit="" _na_hit_reason="" _na_n _na_reason _na_count
  while IFS=$'\t' read -r _na_n _na_reason; do
    [[ -n "$_na_n" ]] || continue
    _na_set+="$_na_n,"
    if [[ "$_na_n" == "$N" ]]; then _na_hit="$_na_n"; _na_hit_reason="$_na_reason"; fi
  done < <(govern::not_automatable_tickets "$TICKETS_FILE" 2>/dev/null || true)
  if pdc_records_state; then
    govern::na_skip_prune "$_na_set" 2>/dev/null || true
  fi
  if [[ -n "$_na_hit" ]]; then
    if pdc_records_state; then
      _na_count="$(govern::na_skip_bump "$N" 2>/dev/null || echo 0)"
      if [[ "${_na_count:-0}" -ge "${GOVERN_NA_NUDGE_AFTER:-3}" ]] && ! govern::has_open_escalation "$N"; then
        govern::log "#$N auto-skipped ${_na_count} consecutive dispatches ('$_na_hit_reason'), filing a one-time escalation to PERMANENTLY remove it from the live queue"
        govern::file_open_escalation "$N" \
          "permanently park chronically-skipped '$_na_hit_reason' ticket" \
          "auto-skipped as '$_na_hit_reason' for ${_na_count} consecutive govern dispatches, it can't be resolved headlessly and is churning a skip note every time instead of leaving the live queue" \
          "remove it from the live queue: answer Disposition 'defer' to migrate it to tickets-parked.md (or 'do-the-work' to keep retrying it, 'keep-open' to leave it in the live queue)" \
          "defer (recommended) / do-the-work / keep-open"
      fi
    fi
    echo "skip: body marked '$_na_hit_reason' (not govern-automatable; handle interactively): no worker burned"
    return 0
  fi

  # ── 2. already-a-public-issue dedup ────────────────────────────────────────────────────────
  local _iss_n _iss_url
  if [[ "${GOVERN_SKIP_ISSUE_TICKETS:-1}" == "1" ]]; then
    while IFS=$'\t' read -r _iss_n _iss_url; do
      [[ "$_iss_n" == "$N" ]] || continue
      echo "skip: already a public issue $_iss_url — reserved for external contributors, not the internal dispatch path (GOVERN_SKIP_ISSUE_TICKETS)"
      return 0
    done < <(govern::tickets_already_issues "$TICKETS_FILE" 2>/dev/null || true)
  fi

  # A number the queue does not hold is named as such, before the gates that would explain it as a
  # merged PR, a failure streak or a missing proposal. A copy of the queue that is behind the main
  # checkout's is not "missing": gate 6 says stale.
  if [[ "${GOVERN_PROPOSAL_GATE:-1}" != "0" ]] && ! govern::ticket_exists "$N" "$TICKETS_FILE"; then
    local _main_tf; _main_tf="$(govern::_main_checkout_tickets_file "$TICKETS_FILE")"
    if [[ -z "$_main_tf" ]] || ! govern::ticket_exists "$N" "$_main_tf"; then
      echo "refuse: no ticket #$N in queue/tickets.md"
      return 0
    fi
  fi

  # ── 3. cross-driver re-verify: still on origin/main? ───────────────────────────────────────
  # The ONLY hard skip signal is the block's ABSENCE from origin/main by exact heading anchor
  # (govern::ticket_present_on_origin). Absence alone used to bare-skip as "resolved+pushed by a
  # concurrent session", which burned real work twice (hunt #125: unimplemented tickets skipped
  # while their blocks were PRESENT on origin; this workspace 2026-11-24: fresh tickets skipped
  # because the queue existed only locally). So absence prints one explicit resolved-UNVERIFIED
  # verdict — still a skip, but never a bare silent drop; a dispatching session confirms before
  # trusting it. The verdict stays a warning on stderr: dispatch proceeds and the advisor decides.
  local META_DIR; META_DIR="$(govern::meta_root)"
  if ! govern::ticket_present_on_origin "$META_DIR" "$N"; then
    echo "warning: #$N's block is not on origin/main (resolved elsewhere, or filed but never pushed); dispatching anyway, confirm it is still open" >&2
  fi

  # ── 3b. merged-PR mirror probe (the opposite bookkeeping gap, same origin-state root) ──────
  # A PR merged on origin from OUTSIDE govern:resolve leaves the queue block open forever, and
  # nothing used to flag it: an operator later asks to implement the already-merged ticket and
  # burns a rediscovery session. One cheap probe (head-branch PR list + one `gh pr view --json
  # state` per discovered ref, fail-open on any inconclusive miss) reports it at check time so
  # the next resolve is bookkeeping-only. GOVERN_MERGED_PR_PROBE=0 is the kill switch. The probe
  # discovers by head-branch name, which a queue renumbering can reuse, so a MERGED ref is only
  # trusted when its merge postdates the block's first commit in the queue history, or the block
  # names the ref explicitly.
  local _merged_out=""
  if [[ "${GOVERN_MERGED_PR_PROBE:-1}" == "1" ]]; then
    _merged_out="$(govern::ticket_merged_pr "$N" "$TICKETS_FILE" 2>/dev/null || true)"
    if [[ -n "$_merged_out" ]]; then
      echo "skip: #$N's PR is already MERGED on origin (${_merged_out%%$'\n'*}) but its queue block is still open: bookkeeping-only — re-run resolve-ticket.sh $N instead of re-implementing"
      return 0
    fi
  fi

  # ── 4. depends-on gate ──────────────────────────────────────────────────────────────────────
  local _unmet="" _k
  while IFS= read -r _k; do
    [[ "$_k" =~ ^[0-9]+$ ]] || continue
    govern::ticket_exists "$_k" "$TICKETS_FILE" && _unmet="${_unmet:+$_unmet, }#$_k"
  done < <(govern::ticket_deps "$N" "$TICKETS_FILE")
  if [[ -n "$_unmet" ]]; then
    echo "skip: depends on unresolved $_unmet (still in tickets.md): no worker burned"
    return 0
  fi

  # ── 5. one live worker per ticket ─────────────────────────────────────────────────────────
  # The same reading govern::ticket_worker_live gives, plus its "starting" case.
  local _wk _wk_state _wk_min _wk_tree
  _wk="$(govern::_ticket_worker_state "$N" 2>/dev/null || true)"
  read -r _wk_state _wk_min _wk_tree <<<"$_wk"
  if [[ "$_wk_state" == "live" && "$PDC_AGAIN" != "1" ]]; then
    echo "skip: a worker on #$N was active $_wk_min min ago in $_wk_tree; pass --again to dispatch anyway"
    return 0
  elif [[ "$_wk_state" == "live" ]]; then
    echo "note: a worker on #$N was active $_wk_min min ago in $_wk_tree; dispatching anyway (--again)" >&2
  elif [[ "$_wk_state" == "starting" ]]; then
    echo "note: #$N was dispatched $_wk_min min ago in $_wk_tree and no worker transcript exists yet; check that nobody is about to start one" >&2
  fi

  # A failed attempt nobody resolved is still only a saved report: put it on the ledger, which the
  # streak below reads.
  if pdc_records_state; then govern::book_unresolved_report "$N" "$DIR"; fi

  # ── 5b. failure-streak breaker ─────────────────────────────────────────────────────────────
  # Trailing CONSECUTIVE failed / timeout / budget-exceeded / early-abort outcomes for THIS ticket
  # across the cross-run history (a resolved or parked outcome resets the streak). Its data source,
  # governor/ticket-history.jsonl, is written by resolve-ticket.sh for every report, landed or not
  # (rt_record_history), so this is a MOVE of default-ON behaviour, not a new mechanism: an item that
  # fails cleanly every attempt (worker converges, opens a PR, CI never passes, or the item is
  # mis-scoped) trips no live in-run doom signal but does trip this one. Without it such an item burns a fresh worker on
  # every future dispatch, forever, with no operator-facing signal.
  local _cf=0
  if command -v jq >/dev/null 2>&1; then
    _cf="$(
      [[ -f "$TICKET_HISTORY_FILE" ]] || { echo 0; exit 0; }
      jq -s --argjson t "$N" '
        [ .[] | select(.ticket == $t) ] | reverse
        | (reduce .[] as $e ({n:0,stop:false};
            if .stop then .
            elif ($e.status=="failed" or $e.status=="timeout" or $e.status=="budget-exceeded" or $e.status=="early-abort") then {n:(.n+1),stop:false}
            else {n:.n,stop:true} end)).n' "$TICKET_HISTORY_FILE" 2>/dev/null || echo 0
    )"
  fi
  if [[ "${_cf:-0}" -ge "${GOVERN_MAX_TICKET_FAILS:-2}" ]]; then
    # Auto-escalate as a systemic blocker (filed under "## Open", so the next dispatch skips it too)
    # rather than re-attempting: the operator / root-cause path takes over instead of an infinite
    # retry. One escalation only, guarded the same way the chronic-skip nudge is.
    if pdc_records_state && ! govern::has_open_escalation "$N"; then
      govern::file_open_escalation "$N" \
        "systemic blocker: ${_cf} consecutive failed dispatches" \
        "systemic blocker: failed ${_cf} consecutive dispatches. Needs operator / root-cause, not another auto-retry" \
        "read the saved reports (governor/reports/$N.<epoch>.json) and the preserved worktree, fix the underlying blocker (or re-scope / close the ticket). To dispatch it once more anyway: GOVERN_MAX_TICKET_FAILS=$((_cf + 1)) npm run govern:dispatch -- $N" \
        ""
    fi
    echo "skip: #$N failed ${_cf} consecutive dispatches (GOVERN_MAX_TICKET_FAILS=${GOVERN_MAX_TICKET_FAILS:-2}): auto-escalated as a systemic blocker, not re-spawning. GOVERN_MAX_TICKET_FAILS=$((_cf + 1)) on the dispatch overrides it"
    return 0
  fi

  # ── 6. proposed-solution gate ──────────────────────────────────────────────────────────────────
  # An inert-by-default gate risks shipping silently off, exactly the failure to avoid, so this
  # ships ON: the kill switch must be set explicitly, not assumed. Reads the ticket exactly once,
  # through the one shared implementation (govern::ticket_proposal). Nothing else on this path
  # re-parses the ticket file.
  if [[ "${GOVERN_PROPOSAL_GATE:-1}" != "0" ]]; then
    local _prop _prc=0
    _prop="$(govern::ticket_proposal "$N" "$TICKETS_FILE")" || _prc=$?
    if [[ "$_prc" -eq 2 ]]; then
      echo "refuse: #$N is folded into parts (or carries several proposals) - dispatch one part with GOVERN_TICKET_PART=<letter>"
      return 0
    fi
    if [[ "$_prc" -eq 3 ]]; then
      echo "refuse: #$N's proposal is missing from THIS copy of queue/tickets.md but exists on the main checkout - the copy is STALE, re-sync it instead of rewriting the proposal"
      return 0
    fi
    if [[ -z "$_prop" ]]; then
      echo "refuse: no proposed solution - the driver must specify before dispatch"
      return 0
    fi
  fi

  # ── 7. dispatch-time overlap nudge (zero model calls, stderr only) ─────────────────────────
  # A non-blocking hint that some OTHER queued-but-unnamed ticket touches the files this one does, so
  # the operator can expect overlapping exploration if both get worked. It never changes the verdict
  # and never touches the queue. GOVERN_OVERLAP_NUDGE=0 silences it.
  # >&2 is load-bearing: govern::overlap_nudge echoes to STDOUT, and this function's stdout is
  # captured as the verdict (`verdict="$(pdc_gate_one ...)"`) -- an unredirected nudge glues its text
  # onto the verdict string, the `== "proceed"` comparison fails, and a proceeding member silently
  # drops out of its plan batch.
  govern::overlap_nudge "$N" "$TICKETS_FILE" >&2 || true

  # ── 8. preserved-worktree note (informational only, stderr; never a verdict) ──────────────
  # A prior attempt's worktree survives on disk when that attempt failed or timed out
  # (worker.md has a worker preserve it, and keep appending findings to .governor-notes.md
  # there as it works). Surface one for THIS ticket so the caller can hand it to
  # `worktree/new.sh --adopt` instead of a cold retry, advisory only, exactly like the overlap
  # nudge above: it never changes proceed/skip/refuse, and a lookup failure here is silent.
  local _pwt_reg="$WS_ROOT/.worktrees/registry.json" _pwt_name _pwt_path
  if [[ -f "$_pwt_reg" ]] && command -v jq >/dev/null 2>&1; then
    while IFS=$'\t' read -r _pwt_name _pwt_path; do
      [[ -n "$_pwt_name" && -e "$_pwt_path" ]] || continue
      echo "note: a preserved worktree for #$N exists at $_pwt_path ('$_pwt_name'), adopt it with: worktree:new -- $_pwt_name --adopt" >&2
    done < <(jq -r --arg n "$N" '.slots[] | select(.name | test("^t" + $n + "(-.*)?$")) | "\(.name)\t\(.path)"' "$_pwt_reg" 2>/dev/null || true)
  fi

  local _nr_name _nr_dir
  while IFS=$'\t' read -r _nr_name _nr_dir; do
    [[ -n "$_nr_name" ]] || continue
    echo "note: $_nr_name has no git remote, so a worker cannot open a PR for #$N until it has one (git -C $_nr_dir remote add origin <url>)" >&2
  done < <(pdc_repos_without_remote "$N")

  # ── 9. the workspace's own gate ───────────────────────────────────────────────────────────────
  # The one slot a workspace has for a dispatch condition of its own: wsp_pre_dispatch_gate in
  # workspace.sh, called with the ticket number once every hub gate above has passed. It reads the
  # ticket through lib/tickets.sh (govern::ticket_block and friends), never a parser of its own.
  # Exit 0 proceeds; 1 skips and 2 refuses, each with its reason on stdout. Anything else, including
  # a 1 or 2 with no reason, proceeds and prints the function's stderr as information: a gate that
  # breaks must never silently drop real work.
  if declare -F wsp_pre_dispatch_gate >/dev/null 2>&1; then
    local _wg_out="" _wg_err="" _wg_rc=0 _wg_errf
    _wg_errf="$(mktemp)"
    _wg_out="$(wsp_pre_dispatch_gate "$N" 2>"$_wg_errf")" || _wg_rc=$?
    _wg_err="$(tr '\n' ' ' < "$_wg_errf" | sed -E 's/[[:space:]]+$//')"
    rm -f "$_wg_errf"
    _wg_out="$(printf '%s' "$_wg_out" | tr '\n' ' ' | sed -E 's/[[:space:]]+$//')"
    case "$_wg_rc:${_wg_out:+reason}" in
      1:reason) echo "skip: $_wg_out"; return 0 ;;
      2:reason) echo "refuse: $_wg_out"; return 0 ;;
      0:*) [[ -z "$_wg_err" ]] || echo "note: wsp_pre_dispatch_gate: $_wg_err" >&2 ;;
      *) echo "note: wsp_pre_dispatch_gate exited $_wg_rc for #$N with no usable verdict; proceeding${_wg_err:+ ($_wg_err)}" >&2 ;;
    esac
  fi

  echo "proceed"
  return 0
}

# ── legacy path: a single bare <N>, no comma. Output is byte-identical to before batching. ──────
if [[ "$#" -eq 1 && "$1" != *,* ]]; then
  pdc_gate_one "$1"
  exit 0
fi

# ── plan mode ────────────────────────────────────────────────────────────────────────────────────
source "$DIR/lib/plan.sh"
pdc_plan "$@"
exit 0
