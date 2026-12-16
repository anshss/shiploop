#!/usr/bin/env bash
# SubagentStop + TeammateIdle hook: holds a child's stop while a background task it started is
# still pending, and hands it the result of one that finished. This is the only thing it does; it
# never judges whether a child is making progress (worker-alerts reports a silent or repeating
# worker to the advisor).
#
# WHY. A child that ends its turn "waiting for the background task's completion notification" never
# gets it: nothing re-invokes a stopped subagent or an idle teammate when its own task finishes, so
# the result, and the rest of its task, is lost.
#
# HOW. Pending tasks come from the ledger bg-task-ledger.sh writes at launch
# (govern::pending_bg_tasks_for), so a task started in the same turn as the stop is seen. With
# GOVERN_BG_WAIT_HOLD=1 (default) the hook holds the stop until each task's output file shows Claude
# Code's exit line, up to GOVERN_BG_WAIT_MAX_S, and blocks with each finished task's id, status and
# last output lines so the child carries on with the result (govern::bg_wait_reason). A task still
# running at the deadline, or whose output file is unknown, gets the wait-inside-your-turn remedy.
# GOVERN_BG_WAIT_HOLD=0 keeps the block and drops the hold. GOVERN_BG_WAIT_GUARD=0 turns the hook off.
#
# TWO EVENTS:
#   * SubagentStop reads `agent_transcript_path`, the CHILD's own transcript. On that event
#     `transcript_path` is the PARENT session's, so reading it would measure the driver.
#   * TeammateIdle names only the session transcript (`transcript_path`); the teammate's own
#     transcript sits beside it under subagents/. The reason goes to stderr with exit 2, which
#     keeps the teammate working.
#
# The block honors no stop_hook_active on purpose: a child that starts a new background task after a
# first block must still be caught, and Claude Code ends a run of 8 consecutive Stop/SubagentStop
# blocks on its own (the count resets on every tool call). Read-only against the transcript; absence
# of data (no transcript, no common.sh, no jq) degrades to a silent exit 0.
set -uo pipefail

# --- read the SubagentStop/TeammateIdle hook stdin payload ---
payload="$(cat 2>/dev/null || true)"
get() { printf '%s' "$payload" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'; }

event_name="$(get hook_event_name)"
transcript_path="$(get agent_transcript_path)"
agent_id="$(get agent_id)"

idle=0
if [ "$event_name" = "TeammateIdle" ]; then
  idle=1
  [ -n "$transcript_path" ] || transcript_path="$(get transcript_path)"
fi
[ -n "$transcript_path" ] || exit 0
# A payload without agent_id still names the child through its transcript, agent-<id>.jsonl.
if [ -z "$agent_id" ]; then
  case "$(basename "$transcript_path")" in
    agent-*.jsonl) agent_id="$(basename "$transcript_path" .jsonl)"; agent_id="${agent_id#agent-}" ;;
  esac
fi
safe_id="$(printf '%s' "${agent_id:-unknown}" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$safe_id" ] || safe_id="unknown"

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ "${GOVERN_BG_WAIT_GUARD:-1}" = "1" ] && [ -n "$agent_id" ]; then
  bg_reason="$(
    source "$SELF_ROOT/scripts/govern/lib/common.sh" 2>/dev/null \
      || source "$SELF_ROOT/govern/lib/common.sh" 2>/dev/null || exit 0
    set +e
    command -v govern::pending_bg_tasks_for >/dev/null 2>&1 || exit 0
    # On TeammateIdle the payload names only the SESSION transcript, whose lines are the driver's;
    # the teammate's own TaskStop tool_uses and its tasks' terminal notifications (a Monitor's
    # expiry notice included) are written to its OWN subagent transcript beside that session, the
    # same file the SubagentStop path receives as agent_transcript_path. Pass it alongside when it
    # exists, so a task the teammate stopped or that already expired closes the pin instead of
    # pinning the idle-block forever; absent it, degrade to the session transcript as before.
    own=""
    if [ "$idle" = "1" ]; then
      own="$(dirname "$transcript_path")/subagents/agent-${safe_id}.jsonl"
      if [ ! -f "$own" ] || [ "$own" = "$transcript_path" ]; then own=""; fi
    fi
    if [ -n "$own" ]; then
      pending="$(govern::pending_bg_tasks_for "$agent_id" "$transcript_path" "$own")"
    else
      pending="$(govern::pending_bg_tasks_for "$agent_id" "$transcript_path")"
    fi
    [ -n "$pending" ] || exit 0
    govern::bg_wait_reason "$agent_id" "$pending"
  )" || true
  if [ -n "$bg_reason" ]; then
    if [ "$idle" = "1" ]; then
      printf '%s\n' "$bg_reason" >&2
      exit 2
    fi
    if command -v jq >/dev/null 2>&1; then
      jq -cn --arg r "$bg_reason" '{decision: "block", reason: $r}'
    else
      esc="$(printf '%s' "$bg_reason" | tr '\t' ' ' | tr -d '\000-\010\013-\037' \
        | sed 's/\\/\\\\/g; s/"/\\"/g' | awk '{ printf "%s%s", sep, $0; sep = "\\n" }')"
      printf '{"decision":"block","reason":"%s"}\n' "$esc"
    fi
    exit 0
  fi
fi
exit 0
