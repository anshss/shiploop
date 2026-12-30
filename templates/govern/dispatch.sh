#!/usr/bin/env bash
# dispatch.sh <N>[,<N>...] [<N>[,<N>...] ...] [--model <haiku|sonnet|opus|family model>]: the one command that
# turns "I want a worker on ticket N" into a gated, ready-to-paste spawn.
#
# What it does, in order, so none of it depends on the advisor remembering a step:
#   1. runs pre-dispatch-check.sh on every named batch (comma = one worker, space = parallel
#      workers) and stops on a `skip:` / `refuse:` verdict, printing that line;
#   2. for every batch that proceeds, runs dispatch-packet.sh (worktree, packet, and the line
#      that says what the worker runs on: `Model: <alias>`, default sonnet, with no profile; a
#      `Role:` line under one);
#   3. prints, per batch, the ticket's own `**Proposed solution:**` and `**Done when:**` blocks
#      verbatim (the advisor re-reads what it is about to hand over), then ONE ready Agent call:
#      subagent_type "shiploop:worker" (the plugin serves the worker agent), name worker-<first N>,
#      `model` only when it is not sonnet (the Agent call's own model param wins over the worker
#      frontmatter), and the packet's one-line prompt.
#
# Under the verdict it prints the recorded focus Area and Leanings (queue/focus.md). They inform the
# next choice; nothing here blocks, reorders or picks work.
#
# Every batch it prints a call for is also recorded as one row in governor/picks.jsonl, whether or
# not anyone noticed a choice being made:
#   {ts, tickets: [{n, title, severity}], left: [open numbers not named], basis, over: [numbers], why}
# What the pick means comes only from the flags:
#   --over <N>[,<N>...]  the operator chose this over tickets the advisor had put first: basis
#                        "override", the only rows that support a lean. --why "<their words>" goes
#                        with it when they gave a reason.
#   --suggested          they accepted the advisor's list: basis "suggested".
#   neither              basis null: a chained follow-up, a retry or a forgotten flag lands here, so
#                        it never reads as a preference.
# The same batch again within an hour adds no row; when the earlier row has no basis and this run
# names one, that row takes it, which is how a forgotten flag is supplied. That works until the
# worker starts: from then on the gate skips the ticket.
#
# --again is passed to pre-dispatch-check.sh: it lets a ticket that already has a live worker through.
#
# Under an active model profile (SHIPLOOP_MODEL_PROFILE) the worker's model is the profile's model
# for its role, chosen at spawn by the model-router mod: the packet gets a `Role:` line and the
# printed call names the role's agent type (--role <worker|worker-retry>, as shiploop:<role>) and carries no `model`
# param at all. --model takes one of the family's PICKER models, never an alias: the packet then
# also records `Model: <id>` and the printed prompt starts with that line, which is how the router
# learns the advisor's choice.
#
# Usage: dispatch.sh 12 | 12,14 | 12 15 | 12,14 15 [--model opus | --role worker-retry]
#        under a profile: [--model <family model>] [--role worker-retry]
#        any of them: [--again] [--over 13,16 [--why "<their words>"] | --suggested]
# Exit code: 0 whenever a verdict was produced (a skip or refuse is information, not an error),
# non-zero only for a malformed invocation or a packet that could not be written.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"

print_blocks() { # <N>... -> each ticket's Proposed solution and Done when blocks, verbatim
  local n ps dw rc pa
  for n in "$@"; do
    printf '\n#%s Proposed solution:\n' "$n"
    # The proposal is read through the same extractor the pre-dispatch gate uses
    # (govern::ticket_proposal), so the summary can never show one proposal while the gate judges
    # another: its looser header match takes a labelled real proposal over the filing-time
    # placeholder beside it, and its rc distinguishes "none" from "ambiguous" and "stale" instead
    # of silently printing the first match. Done-when and Pre-approvals are plain field reads.
    rc=0
    ps="$(govern::ticket_proposal "$n" "$TICKETS_FILE")" || rc=$?
    case "$rc" in
      2) printf '%s\n' "(ambiguous: more than one real Proposed solution; the gate refuses this ticket)" ;;
      3) printf '%s\n' "(stale: this copy of queue/tickets.md lacks the proposal but the main checkout copy holds it - re-sync the copy instead of rewriting it)" ;;
      *) printf '%s\n' "${ps:-(none found)}" ;;
    esac
    printf '\n#%s Done when:\n' "$n"
    dw="$(govern::ticket_field "$n" "Done when" "$TICKETS_FILE")"
    printf '%s\n' "${dw:-(none found)}"
    pa="$(govern::ticket_field "$n" "Pre-approvals" "$TICKETS_FILE")"
    if [[ -n "$pa" ]]; then
      printf '\n#%s Pre-approvals:\n' "$n"
      printf '%s\n' "$pa"
    fi
  done
  return 0
}

# --print-blocks <N>[,<N>...]: only the blocks, no gates and no packet.
if [[ "${1:-}" == "--print-blocks" ]]; then
  IFS=',' read -r -a _pb <<< "${2:-}"
  print_blocks "${_pb[@]}"
  exit 0
fi

MODEL_ALIAS="sonnet"
BATCH_ARGS=()
AGAIN_ARGS=()
OVER=""
WHY=""
WHY_SET=0
SUGGESTED=0
# The profile that decides the worker's model, or "" when none is active (a name that is not a
# plain name is no profile, the same reading dispatch-packet.sh and the router make).
MODEL_PROFILE="${SHIPLOOP_MODEL_PROFILE:-}"
[[ "$MODEL_PROFILE" =~ ^[A-Za-z0-9_.-]+$ ]] || MODEL_PROFILE=""
ROLE_ARGS=()
MODEL_ID=""
USAGE="usage: dispatch.sh <N>[,<N>...] [<N>[,<N>...] ...] [--model <haiku|sonnet|opus> | --role <worker|worker-retry>] [--again] [--over <N>[,<N>...] [--why \"<their words>\"] | --suggested] (under a profile --model takes a family model)"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      [[ $# -ge 2 ]] || govern::die "--model needs a value (haiku|sonnet|opus, or a family model under a profile)"
      if [[ -n "$MODEL_PROFILE" ]]; then MODEL_ID="$2"; else MODEL_ALIAS="$2"; fi
      shift 2 ;;
    --model=*)
      if [[ -n "$MODEL_PROFILE" ]]; then MODEL_ID="${1#--model=}"; else MODEL_ALIAS="${1#--model=}"; fi
      shift ;;
    --role) [[ $# -ge 2 ]] || govern::die "$USAGE"; ROLE_ARGS=(--role "$2"); shift 2 ;;
    --role=*) ROLE_ARGS=(--role "${1#--role=}"); shift ;;
    --again) AGAIN_ARGS=(--again); shift ;;
    --suggested) SUGGESTED=1; shift ;;
    --over) [[ $# -ge 2 ]] || govern::die "--over needs the ticket numbers this batch was chosen over"; OVER="${OVER:+$OVER,}$2"; shift 2 ;;
    --over=*) OVER="${OVER:+$OVER,}${1#--over=}"; [[ -n "${1#--over=}" ]] || govern::die "--over needs the ticket numbers this batch was chosen over"; shift ;;
    --why) [[ $# -ge 2 ]] || govern::die "--why needs the operator's words"; WHY="$2"; WHY_SET=1; shift 2 ;;
    --why=*) WHY="${1#--why=}"; WHY_SET=1; shift ;;
    -*) govern::die "unknown flag: '$1'. $USAGE" ;;
    *) BATCH_ARGS+=("$1"); shift ;;
  esac
done
[[ "${#BATCH_ARGS[@]}" -ge 1 ]] || govern::die "$USAGE"
case "$MODEL_ALIAS" in
  haiku|sonnet|opus) ;;
  *) govern::die "not a model alias: '$MODEL_ALIAS' (use haiku, sonnet or opus)" ;;
esac
# Under a profile --model names a model of the family, as the family spells it; an alias would name
# a model of another family.
if [[ -n "$MODEL_PROFILE" && -n "$MODEL_ID" ]]; then
  _entry="$(govern::model_profile_picker_entry "$MODEL_ID")"
  [[ -n "$_entry" ]] || govern::die "not a model of the SHIPLOOP_MODEL_PROFILE=$MODEL_PROFILE family: '$MODEL_ID'. Name one of: $(govern::model_profile_picker | tr '\n' ' ')"
  MODEL_ID="$_entry"
fi
# --role means nothing without a profile: the type's own definition decides the model then.
if [[ -z "$MODEL_PROFILE" && "${#ROLE_ARGS[@]}" -gt 0 ]]; then
  govern::die "--role names a role in a model profile, and no profile is active (SHIPLOOP_MODEL_PROFILE is unset): without one pass --model <haiku|sonnet|opus>"
fi
# The agent type the printed call names: the plugin-served agent for the role under a profile,
# shiploop:worker otherwise. A plugin agent runs in the permission mode of the session that spawns
# it (Claude Code ignores permissionMode in a plugin agent's frontmatter).
SPAWN_TYPE="shiploop:worker"
if [[ -n "$MODEL_PROFILE" && "${#ROLE_ARGS[@]}" -eq 2 ]]; then SPAWN_TYPE="shiploop:${ROLE_ARGS[1]#shiploop:}"; fi
for _a in "${BATCH_ARGS[@]}"; do
  [[ "$_a" =~ ^[0-9]+(,[0-9]+)*$ ]] || govern::die "not a ticket number or comma group: '$_a'"
done
# The pick flags are evidence about what the operator prefers, so a wrong one is refused here, before
# any gate runs, rather than recorded.
NAMED=",$(IFS=','; printf '%s' "${BATCH_ARGS[*]}"),"
BASIS=""
if [[ -n "$OVER" ]]; then
  [[ "$SUGGESTED" -eq 0 ]] || govern::die "--over and --suggested exclude each other: the operator either chose over your list or took it"
  [[ "$OVER" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || govern::die "--over takes ticket numbers separated by commas, not '$OVER'"
  IFS=',' read -r -a _over <<< "$OVER"
  for _o in "${_over[@]}"; do
    [[ "$NAMED" != *",$_o,"* ]] || govern::die "--over #$_o: that ticket is in this dispatch, so it was not passed over"
    govern::ticket_exists "$_o" "$TICKETS_FILE" || govern::die "--over #$_o: no open ticket has that number"
  done
  BASIS="override"
elif [[ "$SUGGESTED" -eq 1 ]]; then
  BASIS="suggested"
fi
[[ "$WHY_SET" -eq 0 || "$BASIS" == "override" ]] || govern::die "--why carries the reason for an --over; pass both"

# Which row of the picks file is this batch, written within the last hour. jq, over raw lines, so a
# damaged line is skipped and kept.
PICKS_FILE="$GOVERNOR_DIR/picks.jsonl"
PICK_ROW_JQ='
  def same: (try fromjson catch null) as $r
    | ($r | type) == "object"
      and (($r.tickets // []) | map(.n) | sort) == ($row.tickets | map(.n) | sort)
      and (($row.ts | fromdateiso8601) - (try ($r.ts | fromdateiso8601) catch 0)) < 3600;
  [inputs] as $lines | ([$lines | to_entries[] | select(.value | same) | .key] | last) as $at |'

# Record one batch. Called behind `||`, so a failure at any step is reported and never stops the
# dispatch; that also switches `set -e` off in here, hence the explicit returns.
record_pick() { # <N>[,<N>...]
  local batch="$1" n tickets="" left row lock state tmp rc=0
  [[ "${GOVERN_MODE:-live}" == "live" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 1
  local -a nums
  IFS=',' read -r -a nums <<< "$batch"
  for n in "${nums[@]}"; do
    tickets="$tickets$(jq -cn --arg n "$n" --arg t "$(govern::ticket_title "$n" "$TICKETS_FILE")" \
      --arg s "$(govern::ticket_field "$n" Severity "$TICKETS_FILE" first)" \
      '{n: ($n | tonumber), title: $t, severity: $s}')"$'\n' || return 1
  done
  left="$(govern::ticket_numbers "$TICKETS_FILE" | awk -v named="$NAMED" '!seen[$0]++ && !index(named, "," $0 ",")')"
  row="$(jq -cn --arg tickets "$tickets" --arg left "$left" --arg basis "$BASIS" --arg over "$OVER" --arg why "$WHY" '
    {ts: (now | floor | todateiso8601),
     tickets: [$tickets | split("\n")[] | select(. != "") | fromjson],
     left: [$left | split("\n")[] | select(. != "") | tonumber],
     basis: (if $basis == "" then null else $basis end),
     over: [$over | split(",")[] | select(. != "") | tonumber],
     why: (if $why == "" then null else $why end)}')" || return 1
  [[ -n "$row" ]] || return 1
  lock="$GOVERNOR_DIR/.locks/picks"
  mkdir -p "$GOVERNOR_DIR/.locks" 2>/dev/null || return 1
  govern::lock_acquire "$lock" 5 || return 1
  state="new"
  if [[ -s "$PICKS_FILE" ]]; then
    state="$(jq -Rrn --argjson row "$row" "$PICK_ROW_JQ"'
      if $at == null then "new" elif ($lines[$at] | fromjson | .basis) == null and $row.basis != null then "fill" else "keep" end' \
      "$PICKS_FILE" 2>/dev/null)" || state="new"
  fi
  case "$state" in
    keep) ;;
    fill)
      tmp="$PICKS_FILE.$$"
      { jq -Rrn --argjson row "$row" "$PICK_ROW_JQ"'
          $lines | to_entries[]
          | if .key == $at then (.value | fromjson | .basis = $row.basis | .over = $row.over | .why = $row.why | tojson) else .value end' \
          "$PICKS_FILE" > "$tmp" && mv "$tmp" "$PICKS_FILE"; } 2>/dev/null || { rm -f "$tmp"; rc=1; }
      ;;
    *) { printf '%s\n' "$row" >> "$PICKS_FILE"; } 2>/dev/null || rc=1 ;;
  esac
  govern::lock_release "$lock"
  return "$rc"
}

# ── 1. the gates ─────────────────────────────────────────────────────────────────────────────────
verdict="$(bash "$DIR/pre-dispatch-check.sh" ${AGAIN_ARGS[@]+"${AGAIN_ARGS[@]}"} "${BATCH_ARGS[@]}")"
printf '%s\n' "$verdict"
FOCUS_FILE="$QUEUE_DIR/focus.md"
_area="$(govern::focus_section Area "$FOCUS_FILE")"
[[ -z "$_area" ]] || printf 'Focus area: %s\n' "$_area"
_leanings="$(govern::focus_section Leanings "$FOCUS_FILE")"
[[ -z "$_leanings" ]] || printf 'Leanings:\n%s\n' "$_leanings"

PROCEED=()
plan_line="$(printf '%s\n' "$verdict" | grep -E '^plan: ' | tail -n 1 || true)"
if [[ -n "$plan_line" ]]; then
  _plan="${plan_line#plan: }"
  [[ "$_plan" == "(nothing to dispatch)" ]] && exit 0
  IFS='|' read -r -a PROCEED <<< "$_plan"
else
  [[ "$verdict" == "proceed" ]] || exit 0
  PROCEED=("${BATCH_ARGS[0]}")
fi

# ── 2 + 3. packet and the ready call, per batch ──────────────────────────────────────────────────
for batch in "${PROCEED[@]}"; do
  [[ -n "$batch" ]] || continue
  if [[ -n "$MODEL_PROFILE" ]]; then
    MODEL_FLAG=()
    [[ -z "$MODEL_ID" ]] || MODEL_FLAG=(--model "$MODEL_ID")
    out="$(bash "$DIR/dispatch-packet.sh" "$batch" ${ROLE_ARGS[@]+"${ROLE_ARGS[@]}"} ${MODEL_FLAG[@]+"${MODEL_FLAG[@]}"})" || govern::die "dispatch-packet failed for $batch"
  else
    out="$(bash "$DIR/dispatch-packet.sh" "$batch" --model "$MODEL_ALIAS")" || govern::die "dispatch-packet failed for $batch"
  fi
  packet="$(printf '%s\n' "$out" | sed -n '1p')"
  # The prompt is every line after the packet path: one line, or two when it starts `Model: <id>`.
  prompt="$(printf '%s\n' "$out" | sed -n '2,$p')"
  primary="${batch%%,*}"

  printf '\n== batch %s ==\n' "$batch"
  IFS=',' read -r -a members <<< "$batch"
  print_blocks "${members[@]}"
  printf '\nPacket: %s\nSpawn it with exactly this call:\n\nAgent(\n  subagent_type: "%s",\n  name: "worker-%s",\n' "$packet" "$SPAWN_TYPE" "$primary"
  # Under a profile the call carries no model: the model-router mod sets it from the role at spawn.
  if [[ -z "$MODEL_PROFILE" && "$MODEL_ALIAS" != "sonnet" ]]; then printf '  model: "%s",\n' "$MODEL_ALIAS"; fi
  printf '  description: "Resolve ticket %s",\n  prompt: "%s"\n)\n' "$primary" "$prompt"
  record_pick "$batch" || govern::log "this pick was not recorded in $PICKS_FILE; the dispatch is unaffected"
done

if [[ "$BASIS" == "override" ]]; then
  # What other sessions recorded before today: a lean shows up as the same choice on separate days.
  _earlier="$(bash "$DIR/focus.sh" --earlier-overrides 2>/dev/null || true)"
  if [[ -n "$_earlier" ]]; then
    printf '\nOverrides from earlier days:\n%s\nIf one points the same way as this pick, run `npm run govern:focus` and propose the lean unless a leaning or declined lean covers it.\n' "$_earlier"
  fi
elif [[ -z "$BASIS" ]]; then
  printf '\nIf the operator chose this over tickets you had put first, run this again before you spawn it, with --over <N>[,<N>...] (and --why "<their words>" if they gave a reason); if they took your list, with --suggested.\n'
fi
exit 0
