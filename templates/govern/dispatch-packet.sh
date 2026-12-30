#!/usr/bin/env bash
# dispatch-packet.sh <N>[,<N>...]: everything a worker needs to start, written to disk instead of
# re-typed into a prompt or re-derived by the worker itself.
#
# Run by the advisor AFTER `pre-dispatch-check.sh` has already verdicted "proceed" for every named
# ticket. It creates the worktree through the SAME code path as `worktree:new` (passing --adopt, so
# a re-run of this same dispatch reuses the worktree instead of erroring on "path already exists"),
# then writes <worktree>/.dispatch-packet.md: every named ticket's block verbatim (Proposed solution
# included -- it IS the ticket, read straight out of queue/tickets.md, so an
# investigator's findings folded into the proposal ride along automatically), the recorded-gotchas
# block for every path the tickets name, the worktree path, every touched sub-repo's own CLAUDE.md
# path, and governor/preferences.md in full (an "## Operator rules" section) once an answered
# escalation has added a rule line to it. More than one member also gets the GOVERN_BATCH_MEMBER_TURNS value. The packet carries
# per-ticket data and operator rules only; the doctrine lives in .claude/agents/worker.md.
#
# Prints two lines on stdout (three when a family model was named, see below): the packet path, then
# the one-line dispatch prompt (govern::dispatch_prompt, lib/tickets.sh, which owns its wording):
#   Resolve #12, #14. Read your packet at <worktree path>/.dispatch-packet.md first and follow it.
#   Resolve #12. Read your packet at <worktree path>/.dispatch-packet.md first and follow it.
# The spawn hook (router-posture-guard.sh) reads the ticket numbers back out of that line through
# govern::prompt_tickets; every other hook reads them from this packet's `## Ticket #N` headings.
#
# The model is chosen once, here, and carried by the printed prompt, not by the packet. Which
# prompt line that is depends on the model profile:
#
#   no profile (SHIPLOOP_MODEL_PROFILE unset)  --model haiku|sonnet|opus (default sonnet), the
#                                              Claude slot the Agent call carries.
#   a profile active                            the agent type is the role (worker, or --role
#                                              worker-retry) and the model-router mod picks the
#                                              family's model for it at spawn. --model takes one of
#                                              the family's PICKER models, never an alias; the
#                                              printed prompt then starts with `Model: <id>`, which
#                                              is how the router learns the advisor's choice.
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
USAGE="usage: dispatch-packet.sh <N>[,<N>...] [--model <haiku|sonnet|opus> | --role <worker|worker-retry>] (under a profile --model takes a family model)"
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

# A failed attempt nobody resolved goes on the ledger before the new dispatch record replaces the one
# it belongs to.
for _t in "${TICKET_NUMS[@]}"; do govern::book_unresolved_report "$_t" "$DIR"; done

# ── 1. the worktree, via the SAME code path worktree:new uses ────────────────────────────────────
WT_NEW="$GOVERN_MECH_DIR/worktree/new.sh"
[[ -f "$WT_NEW" ]] || govern::die "worktree/new.sh not found beside the govern scripts ($GOVERN_MECH_DIR) -- is the shiploop plugin installed?"
govern::log "creating worktree '$NAME' (or adopting it if a prior dispatch already made one) ..."
bash "$WT_NEW" "$NAME" --adopt 1>&2 || govern::die "worktree:new failed for '$NAME'"
WORKTREE_PATH="$WORKTREE_BASE/$NAME"
[[ -d "$WORKTREE_PATH" ]] || govern::die "expected worktree at $WORKTREE_PATH after worktree:new, found nothing"
# One dispatch record per named ticket in the worktree registry: the worktree, the branch every
# sub-repo checkout carries, and the base it was cut from (empty: each sub-repo's default branch).
# resolve, merge-pr, worktree:rm, worktree:reap and status read the ticket's worktree from here, so
# a record that cannot be written stops the dispatch instead of leaving a worktree nothing can find.
# shellcheck source=../worktree/lib/registry.sh
source "$GOVERN_MECH_DIR/worktree/lib/registry.sh" || govern::die "worktree registry library failed to load; no dispatch record written"
_rec_now="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
for _t in "${TICKET_NUMS[@]}"; do
  _rec="$(jq -cn --argjson t "$_t" --argjson p "$PRIMARY" --arg w "$NAME" --arg path "$WORKTREE_PATH" --arg now "$_rec_now" \
    '{ticket: $t, primary: $p, worktree: $w, path: $path, branch: $w, base: "", prs: [], createdAt: $now}')"
  wt_registry_with_lock wt_registry_ticket_put "$_rec" || govern::die "could not write the dispatch record for #$_t"
done

# ── 2. gather every member's paths ───────────────────────────────────────────────────────────────
# govern::ticket_paths: the ticket's **Files:**, then its **Where:**, so a vague prose mention
# elsewhere in the ticket never drags an unrelated hazard lookup along.

ALL_PATHS=""
TOUCHED_REPOS=""
# Bash 3.2 (macOS's own /bin/bash, this codebase's floor) has no
# associative arrays, so "seen" is a plain substring check on TOUCHED_REPOS itself.
for _n in "${TICKET_NUMS[@]}"; do
  while IFS= read -r _p; do
    [[ -n "$_p" ]] || continue
    ALL_PATHS="$ALL_PATHS
$_p"
    # A path starting with a repo name touches that repo; a bare repo-relative path (tickets often
    # drop the prefix) touches every repo whose worktree checkout holds it.
    for _r in "${REPOS[@]}"; do
      _hit=0
      case "$_p" in
        "$_r"/*) _hit=1 ;;
        /*|../*|*/../*) : ;;
        *) [[ -e "$WORKTREE_PATH/$_r/$_p" ]] && _hit=1 ;;
      esac
      [[ "$_hit" == 1 ]] || continue
      case " $TOUCHED_REPOS " in
        *" $_r "*) : ;;
        *) TOUCHED_REPOS="$TOUCHED_REPOS $_r" ;;
      esac
    done
  done < <(govern::ticket_paths "$_n" "$TICKETS_FILE")
done
ALL_PATHS="$(printf '%s\n' "$ALL_PATHS" | awk 'NF && !seen[$0]++')"

GOTCHAS=""
if [[ -n "$ALL_PATHS" ]]; then
  GOTCHAS="$(govern::gotcha_block $ALL_PATHS 2>/dev/null || true)"
fi

# Validation records (validation-find.sh, tier 1: the path matches) whose covered paths overlap the
# tickets' paths, each marked current or stale against HEAD. One line, omitted when none match;
# the finder's own tier 2 (word matches) never enters the packet, since a word match says where to
# look, not that anything was verified over these paths. Capped: a workspace with many records on
# one directory gets the rest by running the finder itself. Any failure of the finder drops the
# line: the packet must still be written.
VRECS="" VRECS_MORE=0
if [[ -n "$ALL_PATHS" ]]; then
  _vlines="$(bash "$DIR/validation-find.sh" --brief -- $ALL_PATHS 2>/dev/null || true)"
  if [[ -n "$_vlines" ]]; then
    _shown="$(printf '%s\n' "$_vlines" | sed -n '1,8p' | paste -sd ';' - | sed 's/;/; /g')"
    _total="$(printf '%s\n' "$_vlines" | wc -l | tr -d ' ')"
    VRECS="$_shown"
    if [[ "$_total" -gt 8 ]]; then VRECS_MORE=$(( _total - 8 )); fi
  fi
fi

# ── 3. assemble the packet ─────────────────────────────────────────────────────────────────────
PACKET="$WORKTREE_PATH/.dispatch-packet.md"
{
  printf '<!-- GOVERN:PACKET-CREATED %s -->\n' "$(date -u +%s)"
  printf '# Dispatch packet for %s\n\n' "$(printf '#%s, ' "${TICKET_NUMS[@]}" | sed 's/, $//')"
  printf 'Worktree: %s\n' "$WORKTREE_PATH"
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
  done

  if [[ -n "$VRECS" ]]; then
    if [[ "$VRECS_MORE" -gt 0 ]]; then
      printf 'Validation records for this Where: %s; and %s more (`npm run validation:find -- <paths>` lists them all)\n\n' "$VRECS" "$VRECS_MORE"
    else
      printf 'Validation records for this Where: %s\n\n' "$VRECS"
    fi
  fi

  if [[ -n "$GOTCHAS" ]]; then
    printf '## Recorded gotchas\n\n%s\n\n' "$GOTCHAS"
  fi

  # The operator's standing rules: governor/preferences.md in full, but only once an answered
  # escalation has appended a rule line (`- (#N, DATE) ...`, see escalations-apply-answers.sh). The
  # seed text alone is the default policy a fresh workspace ships, and adds nothing.
  if [[ -f "$PREFERENCES_FILE" ]] && grep -qE '^- \(#[0-9]+, ' "$PREFERENCES_FILE"; then
    printf '## Operator rules\n\n%s\n' "$(cat "$PREFERENCES_FILE")"
  fi
} > "$PACKET"

govern::log "wrote packet: $PACKET"

# ── 4. the one-line dispatch prompt ──────────────────────────────────────────────────────────────
printf '%s\n' "$PACKET"
[[ -z "$MODEL_ID" ]] || printf 'Model: %s\n' "$MODEL_ID"
govern::dispatch_prompt "$PACKET" "${TICKET_NUMS[@]}"
