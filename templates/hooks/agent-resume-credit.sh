#!/usr/bin/env bash
# PostToolUse(SendMessage) hook, parent-session-scoped: gives a stopped worker subagent back the
# time its stop took, exactly, at an EXPLICIT resume. Companion to agent-watchdog-guard.sh, whose
# state file this script rewrites: see its wall-clock section for why the credit is keyed on an
# explicit resume and never on a gap (one long foreground call is itself a long gap between
# PreToolUse events, so a gap-based reset would let a busy child escape the cap).
#
# WIRE: the SendMessage tool RESULT of resuming a stopped agent is a JSON object carrying
# `"resumedAgentId"` top-level ({"success":true,"message":"Resuming agent a11138d",
# "resumedAgentId":"a11138d...",...}); a message queued to a RUNNING agent carries no such key.
# PostToolUse delivers that result as `tool_response`, so `resumedAgentId` present is the resume
# signal and its absence is a steer that must change nothing.
#
# THE CREDIT: state holds "<first> <last>" (first-seen, last-alive: every PreToolUse writes
# last=now). On resume, first += now - last, then last = now. The child's elapsed clock then reads
# what it had consumed at the stop. It gives back only time spent stopped: `last` is stamped on
# denied calls too, so a child already past the cap when it was resumed is still past it.
# Order-safe against the race with the resumed child's own first PreToolUse: whichever side runs
# first, `last` is at worst the moment the child came back alive, so the worst-case error is the
# in-flight window of a few seconds, never the length of the stop.
#
# HARD CONSTRAINT, same as every other watchdog here: deterministic, no model call. A hook never
# hard-fails a session (exit 0 on every path; stderr silenced at the registration site).
#
# Kill switch, its OWN switch like the cap's GOVERN_AGENT_WALLCLOCK (conflating switches silently
# disables unrelated mechanisms): GOVERN_AGENT_RESUME_CREDIT=0 disables crediting.
set -uo pipefail

[ "${GOVERN_AGENT_RESUME_CREDIT:-1}" != "0" ] || exit 0

# --- read the PostToolUse hook stdin payload ---
payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0

# resumedAgentId, read from tool_response where the wire carries it. jq first (path-scoped, so a
# message body in tool_input that merely QUOTES the key cannot decoy the read); the sed fallback
# for a jq-less box takes the first occurrence anywhere, accepting that known limitation.
resumed_id=""
if command -v jq >/dev/null 2>&1; then
  resumed_id="$(printf '%s' "$payload" | jq -r '.tool_response.resumedAgentId // empty' 2>/dev/null || true)"
else
  resumed_id="$(printf '%s' "$payload" | sed -n 's/.*"resumedAgentId"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p')"
fi
[ -n "$resumed_id" ] || exit 0   # a steer of a running child: no key, nothing to credit

# Same sanitize-for-path discipline as agent-watchdog-guard.sh line for line: the two scripts
# must derive the IDENTICAL state-file name or the credit lands on a file no guard reads.
safe_id="$(printf '%s' "$resumed_id" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$safe_id" ] || exit 0

wc_state="${TMPDIR:-/tmp}/metarepo-agent-watchdog-wallclock-${safe_id}"
[ -f "$wc_state" ] || exit 0     # the guard never saw this agent: no clock to credit

now="$(date +%s)"
state="$(cat "$wc_state" 2>/dev/null || true)"
first="${state%%[!0-9]*}"
rest="${state#"$first"}"
last="${rest# }"
[ -n "$last" ] || last="$first"   # single-number format: last falls back to first
case "$first" in (*[!0-9]*|"") exit 0 ;; esac
case "$last" in (*[!0-9]*|"") last="$first" ;; esac

# Clock skew / garbage guard: a negative gap credits nothing rather than moving first backwards.
if [ "$now" -lt "$last" ]; then
  printf '%s %s\n' "$first" "$now" > "$wc_state" 2>/dev/null || true
  exit 0
fi

first=$(( first + now - last ))
printf '%s %s\n' "$first" "$now" > "$wc_state" 2>/dev/null || true
exit 0
