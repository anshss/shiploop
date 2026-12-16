#!/usr/bin/env bash
# PostToolUse (matcher Agent) + UserPromptSubmit hook: tell the advisor what a child it spawned
# actually ran on, in one line of numbers: agent type, model, turn count, and the whole run's
# input / cache-read / cache-write / output tokens. The Agent result itself carries only the final
# request's tokens, so without this the advisor spawns the next child blind to what the last one
# cost it in turns and context re-reads.
#
# Three inputs, one line each:
#   - PostToolUse, tool_response.status "completed" (a foreground child returned): the child's
#     transcript is read and summed. The transcript lives beside the parent's, at
#     <transcript_path minus .jsonl>/subagents/agent-<agentId>.jsonl, and is written
#     asynchronously, so a last turn still missing from it is tolerated (the figures simply stop
#     one turn short).
#   - PostToolUse, status "async_launched" (a background child started): its finish fires no hook,
#     so this line names the model it launched on (resolvedModel).
#   - UserPromptSubmit whose prompt carries a <task-notification> (a background child reporting
#     back): each notification's <task-id> is that child's agent id, and the same completion line
#     is emitted for it. A task id with no child transcript (a background shell task) is skipped,
#     and a prompt with no notification emits nothing.
#
# Numbers only: no threshold, no warning, no block. The usage is summed by govern::subagent_usage
# in lib/common.sh, the same reader the resolve step uses. GOVERN_CHILD_USAGE_LINE=0 silences every
# line. SubagentStop is not a channel for this: its additionalContext goes to the child.
#
# Output contract: {"hookSpecificOutput":{"hookEventName":<event>,"additionalContext":"..."}} on
# stdout, exit 0. Never blocks, never fails the call: every degenerate input exits 0 silently.
set -uo pipefail

[ "${GOVERN_CHILD_USAGE_LINE:-1}" = "1" ] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

payload="$(cat 2>/dev/null || true)"
case "$payload" in *'"hook_event_name"'*) ;; *) exit 0 ;; esac

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
common="$SELF_ROOT/scripts/govern/lib/common.sh"
[ -f "$common" ] || common="$SELF_ROOT/govern/lib/common.sh"

event="$(printf '%s' "$payload" | jq -r '.hook_event_name // ""' 2>/dev/null || true)"
transcript_path="$(printf '%s' "$payload" | jq -r '.transcript_path // ""' 2>/dev/null || true)"

# <agent-type> <model> -> a short note when the active model profile's role model for that type
# ranks above the model the child ran on: the router caps a role at the session's own model, and
# the note says so. Empty with no profile, a retry type, a non-role type or a matching model.
lowered_note() {
  local atype="$1" model="$2" prof conf want
  prof="${SHIPLOOP_MODEL_PROFILE:-}"
  [ -n "$prof" ] && [ -n "$model" ] || return 0
  atype="${atype#shiploop:}"
  case "$atype" in ''|*[!A-Za-z0-9_-]*|*-retry) return 0 ;; esac
  conf="$SELF_ROOT/scripts/lib/model-profiles/$prof.conf"
  [ -f "$conf" ] || conf="$SELF_ROOT/lib/model-profiles/$prof.conf"
  [ -f "$conf" ] || return 0
  want="$(sed -n -E "s/^[[:space:]]*ROLE_${atype//-/_}[[:space:]]*=[[:space:]]*\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$conf" | sed -n '1p')"
  want="${want%%\[*}"; model="${model%%\[*}"
  [ -n "$want" ] && [ "$want" != "$model" ] || return 0
  printf ' The profile gives %s %s; it ran on %s, the session model, which caps a role.' "$atype" "$want" "$model"
}

# <agent-id> <agent-type> <model> -> one line, or nothing when the child's transcript is unreadable.
usage_line() {
  local id="$1" atype="$2" model="$3" f meta usage turns note
  case "$id" in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
  [ -n "$transcript_path" ] || return 0
  f="${transcript_path%.jsonl}/subagents/agent-$id.jsonl"
  [ -s "$f" ] || return 0
  meta="${f%.jsonl}.meta.json"
  if [ -z "$atype" ] && [ -f "$meta" ]; then
    atype="$(jq -r '.agentType // ""' "$meta" 2>/dev/null || true)"
  fi
  [ -f "$common" ] || return 0
  usage="$(
    export GOVERN_WS_ROOT="$HOOK_WS"
    # shellcheck source=/dev/null
    source "$common" 2>/dev/null || exit 0
    set +e
    govern::subagent_usage "$f"
  )" || return 0
  turns="$(LC_ALL=C tr -d '\000' < "$f" 2>/dev/null | LC_ALL=C grep -a . \
    | jq -Rs '[ split("\n")[] | fromjson? | select(.type == "assistant") | select(.message.usage != null)
                | (.message.id // "") ] | map(select(. != "")) | unique | length' 2>/dev/null || true)"
  [ -n "$model" ] || model="$(printf '%s' "$usage" | jq -r '.model // ""' 2>/dev/null || true)"
  note="$(lowered_note "${atype:-agent}" "$model")"
  printf '%s' "$usage" | jq -r --arg note "$note" --arg t "${atype:-agent}" --arg m "$model" --arg turns "${turns:-0}" '
    select(.tokens != null)
    | def n: tostring | [scan("\\d")] | reverse | [ range(0; length; 3) as $i | (.[$i:$i+3] | reverse | join("")) ]
        | reverse | join(",");
      "Child usage: \($t) on \(if $m != "" then $m else (.model // "unknown") end), \($turns) turns, whole run tokens: input \(.tokens.input | n), cache read \(.tokens.cacheRead | n), cache write \(.tokens.cacheCreation | n), output \(.tokens.output | n).\($note)"' 2>/dev/null || true
}

lines=""
case "$event" in
  PostToolUse)
    fields="$(printf '%s' "$payload" | jq -r '
      select(.tool_name == "Agent") | (.tool_response | objects) as $r
      | [ ($r.status // ""), ($r.agentId // ""), ($r.resolvedModel // ""),
          (.tool_input.subagent_type // $r.agentType // "") ] | @tsv' 2>/dev/null || true)"
    [ -n "$fields" ] || exit 0
    IFS=$'\t' read -r status agent_id model atype <<< "$fields"
    case "$status" in
      completed) lines="$(usage_line "$agent_id" "$atype" "$model")" ;;
      async_launched)
        [ -n "$model" ] && lines="Child usage: ${atype:-agent} launched in the background on $model.$(lowered_note "${atype:-agent}" "$model")" ;;
    esac
    ;;
  UserPromptSubmit)
    prompt="$(printf '%s' "$payload" | jq -r '.prompt // ""' 2>/dev/null || true)"
    case "$prompt" in *'<task-notification>'*) ;; *) exit 0 ;; esac
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      l="$(usage_line "$id" "" "")"
      [ -n "$l" ] && lines="${lines:+$lines
}$l"
    done < <(printf '%s' "$prompt" | grep -o '<task-id>[A-Za-z0-9_-]*</task-id>' | sed 's/<task-id>\(.*\)<\/task-id>/\1/' | awk '!seen[$0]++')
    ;;
  *) exit 0 ;;
esac

[ -n "$lines" ] || exit 0
printf '%s' "$lines" | jq -Rs --arg ev "$event" '{hookSpecificOutput: {hookEventName: $ev, additionalContext: .}}' 2>/dev/null || true
exit 0
