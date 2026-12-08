#!/usr/bin/env bash
# dispatch-packet.sh <N>[,<N>...]: everything a worker needs to start, written to disk instead of
# re-typed into a prompt or re-derived by the worker itself.
#
# Run by the advisor AFTER `pre-dispatch-check.sh` has already verdicted "proceed" for every named
# ticket. It creates the worktree through the SAME code path as `worktree:new` (passing --adopt, so
# a re-run of this same dispatch reuses the worktree instead of erroring on "path already exists"),
# then writes <worktree>/.dispatch-packet.md: every named ticket's block verbatim (Proposed solution
# and Precision included -- it IS the ticket, read straight out of queue/tickets.md, so an
# investigator's findings folded into the proposal ride along automatically), the recorded-gotchas
# block for every path the tickets name, each member's advisor-consult budget, the worktree path,
# every touched sub-repo's own CLAUDE.md path, and each member's test command when its proposal
# names one (a **Test:** field), and the `Wall-clock cap:` the worker's watchdog enforces. More than one member also gets the GOVERN_BATCH_MEMBER_TURNS value.
#
# Prints two lines on stdout (three when a family model was named, see below): the packet path, then
# the one-line dispatch prompt in the contract form router-posture-guard.sh also parses:
#   Resolve #12, #14. Read your packet at <worktree path>/.dispatch-packet.md first and follow it.
#   Resolve #12. Read your packet at <worktree path>/.dispatch-packet.md first and follow it.
# The `#N` stays in the prompt because the PROPOSAL GATE reads the ticket number out of it
# (resolve_tnum) -- that gate is unchanged by this script.
#
# The packet records what the worker is dispatched on, so the choice is made once, here, and
# router-posture-guard.sh holds the spawn to it. Which line that is depends on the model profile:
#
#   no profile (SHIPLOOP_MODEL_PROFILE unset)  `Model: <alias>` (default sonnet; --model
#                                              haiku|sonnet|opus), the Claude slot the Agent call
#                                              carries. Unchanged from before profiles existed.
#   a profile active                            `Role: <role>` (default worker, or GOVERN_WORKER_ROLE,
#                                              or --role worker|worker-retry). The type is the
#                                              role and the model-router mod picks the family's
#                                              model for it at spawn. --model takes one of the
#                                              family's PICKER models, never an alias, and adds a
#                                              `Model: <id>` line beside Role; the printed prompt
#                                              then starts with that same line, which is how the
#                                              router learns the advisor's choice.
#
# With a profile and --model the prompt takes a third output line: the packet path, then
# `Model: <id>`, then the `Resolve ...` line, so the prompt is the last two lines.
#
# Usage: dispatch-packet.sh <N>[,<N>...] [--model <haiku|sonnet|opus> | --role <worker|worker-retry>]
#        (under a profile: [--model <a PICKER model>] [--role <worker|worker-retry>])
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"
govern::require git

TICKETS_ARG=""
MODEL_ALIAS="sonnet"
ROLE_ARG=""
MODEL_ID=""
# The profile that decides the worker's model, or "" when none is active. A name that is not a
# plain name is no profile (the same reading govern::model_profile_name and the router make).
MODEL_PROFILE="${SHIPLOOP_MODEL_PROFILE:-}"
[[ "$MODEL_PROFILE" =~ ^[A-Za-z0-9_.-]+$ ]] || MODEL_PROFILE=""
USAGE="usage: dispatch-packet.sh <N>[,<N>...] [--model <haiku|sonnet|opus> | --role <worker|worker-retry>]"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      [[ $# -ge 2 ]] || govern::die "--model needs a value (haiku|sonnet|opus)"
      if [[ -n "$MODEL_PROFILE" ]]; then MODEL_ID="$2"; else MODEL_ALIAS="$2"; fi
      shift 2 ;;
    --model=*)
      if [[ -n "$MODEL_PROFILE" ]]; then MODEL_ID="${1#--model=}"; else MODEL_ALIAS="${1#--model=}"; fi
      shift ;;
    --role) [[ $# -ge 2 ]] || govern::die "--role needs a value (worker|worker-retry)"; ROLE_ARG="$2"; shift 2 ;;
    --role=*) ROLE_ARG="${1#--role=}"; shift ;;
    *) [[ -z "$TICKETS_ARG" ]] || govern::die "$USAGE"
       TICKETS_ARG="$1"; shift ;;
  esac
done
[[ -n "$TICKETS_ARG" ]] || govern::die "$USAGE"
case "$MODEL_ALIAS" in
  haiku|sonnet|opus) ;;
  *) govern::die "not a model alias: '$MODEL_ALIAS' (use haiku, sonnet or opus)" ;;
esac
WORKER_ROLE="worker"
if [[ -n "$MODEL_PROFILE" ]]; then
  # The advisor's own choice, when it names one: a model of the family, as the family spells it.
  if [[ -n "$MODEL_ID" ]]; then
    _entry="$(govern::model_profile_picker_entry "$MODEL_ID")"
    [[ -n "$_entry" ]] || govern::die "not a model of the SHIPLOOP_MODEL_PROFILE=$MODEL_PROFILE family: '$MODEL_ID'. Name one of: $(govern::model_profile_picker | tr '\n' ' ')"
    MODEL_ID="$_entry"
  fi
  WORKER_ROLE="${ROLE_ARG:-${GOVERN_WORKER_ROLE:-worker}}"
  case "$WORKER_ROLE" in
    worker|worker-retry) ;;
    *) govern::die "not a worker role: '$WORKER_ROLE' (use worker or worker-retry)" ;;
  esac
else
  [[ -z "$ROLE_ARG" ]] || govern::die "--role names a role in a model profile, and no profile is active (SHIPLOOP_MODEL_PROFILE is unset): without one the worker's model is a Claude slot alias, pass --model <haiku|sonnet|opus>"
fi
IFS=',' read -r -a TICKET_NUMS <<< "$TICKETS_ARG"
for _t in "${TICKET_NUMS[@]}"; do
  [[ "$_t" =~ ^[0-9]+$ ]] || govern::die "not a ticket number: '$_t'"
done
PRIMARY="${TICKET_NUMS[0]}"
NAME="t$PRIMARY"

# ── 1. the worktree, via the SAME code path worktree:new uses ────────────────────────────────────
WT_NEW="$WS_ROOT/scripts/worktree/new.sh"
[[ -f "$WT_NEW" ]] || govern::die "scripts/worktree/new.sh not found -- is this a scaffolded workspace?"
govern::log "creating worktree '$NAME' (or adopting it if a prior dispatch already made one) ..."
bash "$WT_NEW" "$NAME" --adopt 1>&2 || govern::die "worktree:new failed for '$NAME'"
WORKTREE_PATH="$WORKTREE_BASE/$NAME"
[[ -d "$WORKTREE_PATH" ]] || govern::die "expected worktree at $WORKTREE_PATH after worktree:new, found nothing"
# Stamp the slug under the governor state so resolve-ticket.sh tears this worktree down by the name
# dispatch actually used, instead of guessing among naming conventions when the report omits
# rootScope.worktree. Best-effort: a failed write degrades resolve to its registry probes.
mkdir -p "$GOVERNOR_DIR/dispatch-worktrees" 2>/dev/null || true
printf '%s\n' "$NAME" > "$GOVERNOR_DIR/dispatch-worktrees/$PRIMARY" 2>/dev/null || true

# ── 2. gather every member's advisor budget, test command, and measured paths ────────────────────
budget_for_grade() { # stated|scoped|open|"" -> advisor-consult budget for that grade
  case "$1" in
    open) printf '%s' "${GOVERN_ADVISOR_PER_WORKER_OPEN:-3}" ;;
    stated) printf '%s' "${GOVERN_ADVISOR_PER_WORKER_STATED:-1}" ;;
    *) printf '%s' "${GOVERN_ADVISOR_PER_WORKER:-2}" ;;
  esac
}
ticket_test_cmd() { # N -> the **Test:** field's value, "" if absent
  local n="$1" block
  block="$(govern::ticket_block "$n" "$TICKETS_FILE")"
  [[ -n "$block" ]] || return 0
  printf '%s\n' "$block" | sed -n -E 's/^\*\*Test:?\*\*[[:space:]]*//p' | sed -n '1p'
  return 0
}
# Backticked tokens in the ticket's own **Where:** paragraph -- the same "narrow, trust the
# author's own backticks" rule govern::overlap_nudge applies to a NAMED ticket's own paths, so a
# vague prose mention elsewhere in the ticket never drags an unrelated hazard lookup along.
ticket_where_paths() { # N -> one path-like token per line
  local n="$1"
  govern::ticket_block "$n" "$TICKETS_FILE" \
    | awk '/^\*\*Where:\*\*/{grab=1} grab{print} grab && /^[[:space:]]*$/{exit}' \
    | grep -oE '`[^`]+`' | tr -d '`' || true
  return 0
}

ALL_PATHS=""
TOUCHED_REPOS=""
# Bash 3.2 (macOS's own /bin/bash, this codebase's floor) has no
# associative arrays, so "seen" is a plain substring check on TOUCHED_REPOS itself.
for _n in "${TICKET_NUMS[@]}"; do
  while IFS= read -r _p; do
    [[ -n "$_p" ]] || continue
    ALL_PATHS="$ALL_PATHS
$_p"
    for _r in "${REPOS[@]}"; do
      case "$_p" in
        "$_r"/*)
          case " $TOUCHED_REPOS " in
            *" $_r "*) : ;;
            *) TOUCHED_REPOS="$TOUCHED_REPOS $_r" ;;
          esac
          ;;
      esac
    done
  done < <(govern::ticket_paths "$_n" "$TICKETS_FILE"; ticket_where_paths "$_n")
done
ALL_PATHS="$(printf '%s\n' "$ALL_PATHS" | awk 'NF && !seen[$0]++')"

GOTCHAS=""
if [[ -n "$ALL_PATHS" ]]; then
  GOTCHAS="$(govern::gotcha_block $ALL_PATHS 2>/dev/null || true)"
fi

# ── 3. assemble the packet ─────────────────────────────────────────────────────────────────────
PACKET="$WORKTREE_PATH/.dispatch-packet.md"
{
  printf '<!-- GOVERN:PACKET-CREATED %s -->\n' "$(date -u +%s)"
  printf '# Dispatch packet for %s\n\n' "$(printf '#%s, ' "${TICKET_NUMS[@]}" | sed 's/, $//')"
  printf 'Created: %s\n' "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  printf 'Worktree: %s\n' "$WORKTREE_PATH"
  if [[ -z "$MODEL_PROFILE" ]]; then
    printf 'Model: %s\n' "$MODEL_ALIAS"
  else
    printf 'Role: %s\n' "$WORKER_ROLE"
    [[ -z "$MODEL_ID" ]] || printf 'Model: %s\n' "$MODEL_ID"
  fi
  # The wall-clock cap the worker's watchdog enforces, read from THIS process's env at cut time
  # (the guard runs in the parent session, whose env a dispatch command never reaches). Unset or
  # non-digits is 3600, like the guard; 0 is unbounded.
  _wc_cap="${GOVERN_AGENT_WALLCLOCK:-3600}"
  case "$_wc_cap" in (*[!0-9]*) _wc_cap=3600 ;; esac
  printf 'Wall-clock cap: %s\n' "$_wc_cap"
  if [[ -n "$TOUCHED_REPOS" ]]; then
    for _r in $TOUCHED_REPOS; do
      if [[ -f "$WORKTREE_PATH/$_r/CLAUDE.md" ]]; then
        printf 'Sub-repo CLAUDE.md: %s/%s/CLAUDE.md\n' "$WORKTREE_PATH" "$_r"
      fi
    done
  fi
  if [[ "${#TICKET_NUMS[@]}" -gt 1 ]]; then
    printf 'GOVERN_BATCH_MEMBER_TURNS: %s\n' "${GOVERN_BATCH_MEMBER_TURNS:-60}"
  fi
  printf '\n'

  for _n in "${TICKET_NUMS[@]}"; do
    printf '## Ticket #%s\n\n' "$_n"
    _block="$(govern::ticket_block "$_n" "$TICKETS_FILE")"
    if [[ -n "$_block" ]]; then
      printf '%s\n\n' "$_block"
    else
      printf '(ticket #%s not found in %s)\n\n' "$_n" "$TICKETS_FILE"
    fi
    _prec="$(govern::ticket_precision "$_n" "$TICKETS_FILE" || true)" # rc 3 stale / rc 2 ambiguous degrade to the scoped default
    printf 'Advisor-consult budget for #%s: %s (grade: %s)\n\n' "$_n" "$(budget_for_grade "$_prec")" "${_prec:-scoped (default)}"
    _tc="$(ticket_test_cmd "$_n")"
    if [[ -n "$_tc" ]]; then
      printf '### Test command for #%s\n\n`%s`\n\n' "$_n" "$_tc"
    fi
  done

  if [[ -n "$GOTCHAS" ]]; then
    printf '## Recorded gotchas\n\n%s\n' "$GOTCHAS"
  fi
} > "$PACKET"

govern::log "wrote packet: $PACKET"

# ── 4. the one-line dispatch prompt (the form router-posture-guard.sh parses) ──────────────────────────
_refs="#${TICKET_NUMS[0]}"
for ((_ti = 1; _ti < ${#TICKET_NUMS[@]}; _ti++)); do _refs+=", #${TICKET_NUMS[_ti]}"; done

printf '%s\n' "$PACKET"
[[ -z "$MODEL_ID" ]] || printf 'Model: %s\n' "$MODEL_ID"
printf 'Resolve %s. Read your packet at %s first and follow it.\n' "$_refs" "$PACKET"
