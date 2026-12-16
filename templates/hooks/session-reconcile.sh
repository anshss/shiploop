#!/usr/bin/env bash
# SessionStart hook — close the escalation lifecycle for a plain interactive session.
#
# escalations-apply-answers.sh (un-park / migrate-to-parked / mitigated / kill / rules an answered
# escalation, commits + pushes) and escalations-emit-pending.sh (regenerate
# governor/pending-escalations.json against the current escalations.md ## Open) are durable-file
# operations: running them here, at SessionStart, makes an operator's recorded answer take effect
# and refreshes pending-escalations.json at the moment a session exists to read the result.
#
# Fail-open + quiet on the common case: prints nothing when there is nothing to apply and no
# escalation is awaiting an answer. Both scripts are also runnable by hand:
#   npm run govern:escalations-apply
#   npm run govern:escalations-emit
#
# It also warns, with the diff, when queue/tickets.md in the working tree looks like an older copy
# saved over newer work (govern::queue_stale_copy; GOVERN_QUEUE_STALE_GUARD=0 turns that check off).
#
# Kill switch: GOVERN_SESSION_RECONCILE=0.
set -uo pipefail

# Never fire inside a governor worker (its own prompt forbids touching escalations.md) or a
# sub-agent (its transcript is throwaway; a SessionStart hook only fires for the top-level
# session anyway, but the same GOVERN_RUN exemption every other hook here uses costs nothing).
[ -n "${GOVERN_RUN:-}" ] && exit 0
[ "${GOVERN_SESSION_RECONCILE:-1}" != "0" ] || exit 0

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
if [ "${GOVERN_QUEUE_STALE_GUARD:-1}" != "0" ] && [ -f "$HOOK_WS/queue/tickets.md" ]; then
  stale_out="$(
    GOVERN_WS_ROOT="$HOOK_WS" GOVERN_TICKETS_FILE="$HOOK_WS/queue/tickets.md"
    export GOVERN_WS_ROOT GOVERN_TICKETS_FILE
    source "$SELF_ROOT/scripts/govern/lib/common.sh" 2>/dev/null \
      || source "$SELF_ROOT/govern/lib/common.sh" 2>/dev/null || exit 0
    command -v govern::queue_stale_copy >/dev/null 2>&1 || exit 0
    govern::queue_stale_copy "$HOOK_WS/queue/tickets.md" 2>/dev/null || true
  )"
  if [ -n "$stale_out" ]; then
    printf -- '── queue integrity ──\nqueue/tickets.md looks like a stale copy written over newer work. Restore it from git before anything writes the queue (every queue writer refuses until then):\n%s\n' "$stale_out"
  fi
fi

GDIR="$SELF_ROOT/scripts/govern"
[ -d "$GDIR" ] || GDIR="$SELF_ROOT/govern"
APPLY="$GDIR/escalations-apply-answers.sh"
EMIT="$GDIR/escalations-emit-pending.sh"
[ -f "$APPLY" ] && [ -f "$EMIT" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

apply_out="$(bash "$APPLY" 2>/dev/null || true)"
emit_out="$(bash "$EMIT" 2>/dev/null || true)"

note=""
case "$apply_out" in
  ""|"no escalations file"*|"no open escalations"*) : ;;
  *)
    # Any nonzero count in the summary line ("un-parked N, deferred N, ...") means something
    # actually happened — a plain "un-parked 0, deferred 0, ..." line is the no-op shape and
    # stays silent. Checking for ANY digit 1-9 (rather than matching the exact wording) survives
    # a future rewording of that summary line.
    if grep -qE '[1-9]' <<< "$apply_out"; then
      note="$apply_out"
    fi
    ;;
esac

case "$emit_out" in
  ""|0) : ;;
  *[!0-9]*) : ;;   # not a bare count (unexpected shape) — say nothing rather than guess
  *) note="${note:+$note }$emit_out escalation(s) awaiting an operator answer — see governor/pending-escalations.json" ;;
esac

[ -n "$note" ] || exit 0
printf -- '── escalation reconcile ──\n%s\n' "$note"
exit 0
