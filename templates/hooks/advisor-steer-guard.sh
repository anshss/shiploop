#!/usr/bin/env bash
# PreToolUse(*) hook, DRIVER-scoped: reports how many steers the advisor has sent to the worker it
# is addressing. It never blocks anything; each steer gets one fact line as
# additionalContext ("steer N to <worker> this session", N that worker's own count), and the script
# always exits 0.
#
# WHAT A STEER IS. The advisor session sends a message to a worker subagent it dispatched: a
# correction, or the answer to the worker's own question. Steering is wanted, which is why a worker
# is a subagent at all. The count is there so a long run of corrections is visible to the advisor
# that is sending them.
#
# DETECTION:
#   * "is this the driver" -- GOVERN_RUN set (a headless session), a transcript under
#     `.../subagents/`, or an `agent_id` in the payload (present on every tool call a subagent
#     makes, absent on the driver's own). A worker messaging UP to its advisor is never counted.
#   * "is the target a worker" -- the hook sees the dispatching Agent call too (PreToolUse `*`), so
#     it records each dispatched worker's ADDRESS as the session goes, and a later SendMessage is a
#     steer only if it is addressed to one of those recorded names. Messages to an
#     `investigator`/`lookup` child, or to `main`, are not steers.
#
# An agent dispatched with no `name` is addressable by its type ("worker") or by a raw agentId the
# dispatch call cannot know in advance. "worker" is recorded as an address for an unnamed dispatch,
# and an agentId-shaped target counts only when this session dispatched an unnamed worker. That
# last one is a heuristic: it can over-count a message addressed by raw id to some other unnamed
# child.
#
# Fail-open: no python3, no parseable payload, no session id, an unwritable counter -- every one of
# them degrades to silence.
set -uo pipefail

payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0

# --- never count a CHILD's own messages (a worker consulting UP is not a steer) ---------------
[ -n "${GOVERN_RUN:-}" ] && exit 0

command -v python3 >/dev/null 2>&1 || exit 0   # parser needed; degrade silently

# ONE python3 pass, one field per line (newlines flattened
# so empty fields survive and macOS bash 3.2 can read them back without `mapfile`).
{
  IFS= read -r tool_name
  IFS= read -r transcript_path
  IFS= read -r session_id
  IFS= read -r agent_id
  IFS= read -r subagent_type
  IFS= read -r agent_name
  IFS= read -r msg_to
} < <(printf '%s' "$payload" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = d.get("tool_input") or {}
def g(k):
    v = ti.get(k)
    return "" if v is None else str(v)
fields = [
    d.get("tool_name") or "",
    d.get("transcript_path") or "",
    d.get("session_id") or "",
    d.get("agent_id") or "",
    g("subagent_type"),
    g("name"),
    g("to"),
]
for f in fields:
    print(f.replace("\t", " ").replace("\n", " "))
' 2>/dev/null)
tool_name="${tool_name:-}"; transcript_path="${transcript_path:-}"; session_id="${session_id:-}"
agent_id="${agent_id:-}"; subagent_type="${subagent_type:-}"; agent_name="${agent_name:-}"
msg_to="${msg_to:-}"
[ -n "$tool_name" ] || exit 0
[ -n "$agent_id" ] && exit 0                   # a subagent's own call: never a steer
case "$transcript_path" in */subagents/*) exit 0 ;; esac

# Per-session state, keyed by the sanitised session id (never trust one into a path unescaped). Two
# kinds of file: the addresses of the workers this session dispatched, and one running steer count
# per recorded worker name. Both live inside this session's own state dir
# ("$TMPDIR/shiploop-<safe_sid>/"), which the SessionEnd hook removes whole, so the registry no
# longer outlives its session.
safe_sid="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$safe_sid" ] || safe_sid="nosession"
# shellcheck source=../lib/session-state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib/session-state.sh" 2>/dev/null \
  || source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/session-state.sh" 2>/dev/null \
  || true
declare -f session_state_dir >/dev/null 2>&1 \
  || session_state_dir() { printf '%s' "${TMPDIR:-/tmp}/shiploop-$1"; }
_sstate="$(session_state_dir "$safe_sid")"
mkdir -p "$_sstate" 2>/dev/null || true
registry="$_sstate/advisor-steer-workers"

# --- record a worker dispatch's address ---------------------------------------------------------
if [ "$tool_name" = "Agent" ]; then
  # worker-retry is the same worker dispatched again for its one retry; the count covers both. The
  # plugin serves both as shiploop:<name>; a workspace's own copies keep the bare name.
  case "$subagent_type" in worker|worker-retry|shiploop:worker|shiploop:worker-retry)
    if [ -n "$agent_name" ]; then
      printf '%s\n' "$(printf '%s' "$agent_name" | tr '[:upper:]' '[:lower:]')" >> "$registry" 2>/dev/null || true
    else
      # No name: addressable by its type, or by a raw agentId this call cannot know yet.
      printf '%s\n@unnamed\n' "$subagent_type" >> "$registry" 2>/dev/null || true
    fi
  esac
  exit 0
fi

[ "$tool_name" = "SendMessage" ] || exit 0
[ -n "$msg_to" ] || exit 0
[ -f "$registry" ] || exit 0                   # this session never dispatched a worker

# `to` may carry a disambiguating " [ref]" suffix (SendMessage's own documented form).
target="$(printf '%s' "$msg_to" | sed -E 's/[[:space:]]*\[[^]]*\][[:space:]]*$//' \
            | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' | tr '[:upper:]' '[:lower:]')"
[ -n "$target" ] || exit 0
[ "$target" = "main" ] && exit 0                # upward, by definition not a steer

is_steer=0
if grep -qxF "$target" "$registry" 2>/dev/null; then
  is_steer=1
elif grep -qxF '@unnamed' "$registry" 2>/dev/null; then
  # Raw agentId form (`a...-...`), only meaningful when an unnamed worker is in flight.
  case "$target" in a*-*) is_steer=1 ;; esac
fi
[ "$is_steer" = 1 ] || exit 0

# One count per worker: the file is named for the sanitised target, so a session steering two
# workers interleaved reports each one its own number. A worker-retry dispatched under its base
# worker's name shares that worker's file, and so its count.
safe_target="$(printf '%s' "$target" | tr -c 'A-Za-z0-9._-' '_')"
counter="$_sstate/advisor-steer-count-$safe_target"

count=0
[ -f "$counter" ] && count="$(cat "$counter" 2>/dev/null || echo 0)"
case "$count" in (*[!0-9]*) count=0 ;; esac
count=$((count + 1))
printf '%s' "$count" > "$counter" 2>/dev/null || true

python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": "Steer %s to %s this session." % (sys.argv[1], sys.argv[2]),
  }
}))
' "$count" "$target" 2>/dev/null || true
exit 0
