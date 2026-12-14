#!/usr/bin/env bash
# PreToolUse(*) hook, subagent-scoped: caps a worker subagent's wall-clock runtime. This is one of
# three watchdog signals a worker subagent gets; agent-progress-guard.sh covers the other two (the
# early-abort signature and idle supervision). This hook covers the remaining one:
#   - wall-clock       (GOVERN_AGENT_WALLCLOCK, see below)
# A retired headless dispatch launcher used a wrapping process with EXIT/INT/TERM cleanup traps for
# its own process reaping; a hook has no equivalent for that, and none is invented here. See the
# comment at the bottom of this file for what does and does not cover the case those traps existed for.
#
# DO NOT RE-ADD A PER-AGENT TOKEN-VOLUME CAP HERE. A cumulative token total sums cache reads, which
# are re-paid every turn for the same prefix, so the number tracks turn count rather than spend.
# And killing a warm child throws away its prompt cache: the cold replacement pays cache creation
# (priced above input) plus full-price re-reads, so firing costs more than not firing except
# against a child that would never have finished. That case belongs to the wall-clock cap below and
# to the stall, identical-command-loop and tool-error-rate detection agent-progress-guard.sh
# carries, both of which measure whether the child is getting anywhere rather than how much it read.
#
# WHY PreToolUse, not SubagentStop/TeammateIdle. Those two only fire when a child STOPS or
# goes QUIET. A child that is busily doing the wrong thing for an hour does neither — it never
# stops and never idles. The event a working child emits CONTINUOUSLY is a tool call, so that is
# the one place a wall-clock ceiling can actually catch it in progress.
#
# DETECTION: "this is a child", not the driver/advisor. Verified live 2026-09-11 against the
# installed claude 2.1.246 by spawning a real subagent and diffing its own PreToolUse payload
# against the dispatching session's: `agent_id` and `agent_type` are present on every tool call a
# subagent makes and ABSENT on the driver's own (docs: https://code.claude.com/docs/en/hooks,
# "Common input fields" — "Present only when the hook fires inside a subagent call"). This is a
# straight port of the SAME signal `router-posture-guard.sh` already keys its own sub-agent skip
# on (there it reads the call's OWN transcript_path for a `.../subagents/` path segment; here it
# reads `agent_id` directly, which is the field the platform adds for exactly this purpose and
# works at any nesting depth). `[ -n "$agent_id" ] || exit 0` is both the detection AND the
# guarantee the constraint below asks for: an advisor/driver session's own tool calls never reach
# past this line, so this hook can never deny the operator's own work.
#
# HARD CONSTRAINT, same as every other watchdog here: every signal is DETERMINISTIC, read straight
# off a per-agent timestamp state file. No model call anywhere in this path.
#
# Response shape: a DENY, never a kill. A worker mid-task that is denied its next tool call can
# still emit a final text response — its structured report, with an honest status and a filled
# escalation — so the work already done and the reason it stopped both survive. A kill would lose
# both. This also means the response is a `permissionDecision` in the hook's stdout JSON,
# never a nonzero exit: hooks in this repo NEVER hard-fail a session (root CLAUDE.md rule, restated
# here because a `set -e` slip in a PreToolUse hook denies every later tool call in the SESSION
# that installed it, not just the one call under test).
#
# THE CAP SHIPS ON, with its own kill switch (0 disables it): an inert-by-default watchdog is the
# defect this whole design exists to close. The default is not a derived constant, it is a starting
# point, tunable per dispatch:
#   GOVERN_AGENT_WALLCLOCK (seconds, default 3600): read by dispatch-packet.sh at cut time and
#     recorded in the packet header as `Wall-clock cap: <seconds>`. This hook runs in the PARENT
#     session, so its own env is the session's startup env and a value set on a dispatch command
#     never reaches it; the packet is the channel that does. A child's cap is resolved from its own
#     packet (see the wall-clock section below), and the session's GOVERN_AGENT_WALLCLOCK is the
#     fallback for any child that has none.
# Deliberately its OWN switch, NOT GOVERN_AGENT_SUPERVISION (the idle-supervision knob).
# Conflating them would mean one kill switch silently disables unrelated mechanisms.
set -uo pipefail

# --- read the PreToolUse hook stdin payload ---
payload="$(cat 2>/dev/null || true)"
get() { printf '%s' "$payload" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'; }

agent_id="$(get agent_id)"
[ -n "$agent_id" ] || exit 0   # no agent_id → this is the driver/advisor itself, never touch it

agent_type="$(get agent_type)"

# A workspace-defined agent type (its own .claude/agents/<type>.md, not one shiploop ships) is the
# workspace's own agent, not a ticket worker, so the worker wall-clock cap does not apply to it.
# This hook sits one level below the workspace root; the shipped names are listed here.
if [[ "$agent_type" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
  case "$agent_type" in
    worker|worker-retry|lookup|investigator|investigator-retry) ;;
    *)
      ws_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." 2>/dev/null && pwd)" || ws_root=""
      [ -n "$ws_root" ] && [ -f "$ws_root/.claude/agents/$agent_type.md" ] && exit 0 ;;
  esac
fi

# Sanitize for filename/path use — an agent_id is a platform-issued token in practice, but never
# trust it into a path unescaped (same discipline router-posture-guard.sh applies to session_id).
safe_id="$(printf '%s' "$agent_id" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$safe_id" ] || safe_id="unknown"

deny() { # <reason text> -> emits the PreToolUse deny JSON and exits 0
  local esc; esc="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$esc"
  exit 0
}

# 0 when this call lands finished work: Bash running govern:ship, Write/Edit under governor/reports/,
# or Write/Edit of a .governor-notes.md (the handoff a capped worker must still be able to leave).
landing_call() {
  local tool cmd path
  tool="$(get tool_name)"
  case "$tool" in
    Bash)
      if command -v jq >/dev/null 2>&1; then
        cmd="$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null || true)"
      else
        cmd="$(get command)"
      fi
      case "$cmd" in *govern:ship*|*govern/ship.sh*) return 0 ;; esac ;;
    Write|Edit)
      if command -v jq >/dev/null 2>&1; then
        path="$(printf '%s' "$payload" | jq -r '.tool_input.file_path // empty' 2>/dev/null || true)"
      else
        path="$(get file_path)"
      fi
      case "$path" in *..*) return 1 ;; esac
      case "$path" in governor/reports/*|*/governor/reports/*) return 0 ;; esac
      case "$path" in .governor-notes.md|*/.governor-notes.md) return 0 ;; esac ;;
  esac
  return 1
}

# ── wall-clock ───────────────────────────────────────────────────────────────────────────────
# Keyed on agent_id, state recorded in a file holding "<first> <last>": the first-seen epoch and
# the epoch of this agent's most recent PreToolUse call. Same ${TMPDIR:-/tmp} per-key state-file
# idiom router-posture-guard.sh already uses for its per-session warn/fanout counters. Like those,
# these files are never swept: a few bytes per child the OS's own tmp cleanup eventually reclaims.
# The cap is measured from FIRST, never from a gap: one long foreground call (a 27-minute suite)
# is itself a long gap between PreToolUse events, so a clock reset on gaps would let a busy child
# escape the cap this hook exists to enforce. The ONLY thing that moves `first` is an EXPLICIT
# resume: agent-resume-credit.sh, a PostToolUse(SendMessage) hook in the parent session, credits
# back (now - last) when the SendMessage result names `resumedAgentId`, a field present only on a
# resume of a stopped agent. `last` is what makes that credit exact: it is the moment the child was
# last ALIVE. `last` is stamped on denied calls too, so a child already past the cap that is resumed
# is still past it: a capped child is re-dispatched, never resumed.
#
# THE CAP is resolved per child from its own dispatch packet. The child's transcript line 1 is its
# spawn prompt, which names `<worktree>/.dispatch-packet.md`; the packet HEADER (everything before
# its first `## ` line, so a ticket block quoting the line cannot set it) carries `Wall-clock cap:
# <seconds>`. Only line 1 is read: a child that merely READ a packet later in its run (an
# investigator) must never inherit that packet's cap. The answer is cached in a sidecar
# `<state>.cap` holding "<seconds> <source>" and never re-read, so re-cutting a packet does not move
# a running child's cap. A child whose transcript exists but whose line 1 names no packet gets the
# session's GOVERN_AGENT_WALLCLOCK (default 3600) cached; a child whose transcript does not exist yet
# gets that value for this call only, cached nowhere.
packet_cap_for() { # -> "<seconds> <source>" on stdout, "" when the transcript cannot be found yet
  local tp atp tr line1 ppath hdr cap
  tp="$(get transcript_path)"
  atp="$(get agent_transcript_path)"
  tr=""
  if [ -n "$atp" ] && [ -f "$atp" ]; then
    tr="$atp"
  elif [ -n "$tp" ] && [ "${tp##*/}" = "agent-${safe_id}.jsonl" ] && [ -f "$tp" ]; then
    tr="$tp"
  elif [ -n "$tp" ] && [ -f "${tp%.jsonl}/subagents/agent-${safe_id}.jsonl" ]; then
    tr="${tp%.jsonl}/subagents/agent-${safe_id}.jsonl"
  fi
  [ -n "$tr" ] || return 0
  line1="$(head -n 1 "$tr" 2>/dev/null || true)"
  ppath="$(printf '%s' "$line1" | grep -oE '/[^" \\]*/\.dispatch-packet\.md' 2>/dev/null | sed -n '1p')"
  cap=""
  if [ -n "$ppath" ] && [ -f "$ppath" ]; then
    hdr="$(awk '/^## /{exit} /^Wall-clock cap: [0-9]+[[:space:]]*$/{print $3; exit}' "$ppath" 2>/dev/null || true)"
    [ -n "$hdr" ] && cap="$hdr"
  fi
  if [ -n "$cap" ]; then printf '%s packet' "$cap"; else printf 'env env'; fi
  return 0
}

env_cap="${GOVERN_AGENT_WALLCLOCK:-3600}"
case "$env_cap" in (*[!0-9]*) env_cap=3600 ;; esac
wc_state="${TMPDIR:-/tmp}/metarepo-agent-watchdog-wallclock-${safe_id}"
cap_src="env"
wallclock_cap="$env_cap"
cached_cap="$(cat "${wc_state}.cap" 2>/dev/null || true)"
case "$cached_cap" in
  [0-9]*" "packet|[0-9]*" "env)
    wallclock_cap="${cached_cap%% *}"; cap_src="${cached_cap#* }" ;;
  *)
    resolved="$(packet_cap_for)"
    if [ -n "$resolved" ]; then
      case "$resolved" in
        "env env") wallclock_cap="$env_cap"; cap_src="env" ;;
        *) wallclock_cap="${resolved%% *}"; cap_src="packet" ;;
      esac
      printf '%s %s' "$wallclock_cap" "$cap_src" > "${wc_state}.cap" 2>/dev/null || true
    fi ;;
esac
case "$wallclock_cap" in (*[!0-9]*|"") wallclock_cap=3600 ;; esac
if [ "$wallclock_cap" != "0" ]; then
  now="$(date +%s)"
  if [ -f "$wc_state" ]; then
    state="$(cat "$wc_state" 2>/dev/null || true)"
    first="${state%%[!0-9]*}"          # leading digits = first-seen epoch
    rest="${state#"$first"}"           # what follows = " <last>" (or empty in a single-number file)
    last="${rest# }"                   # a single-number file: last falls back to first, so an
    [ -n "$last" ] || last="$first"    # un-credited resume credits nothing (safe default)
    case "$first" in (*[!0-9]*|"") first="$now" ;; esac
    case "$last" in (*[!0-9]*|"") last="$first" ;; esac
  else
    first="$now"; last="$now"
  fi
  # last=now on EVERY call, so a later resume credits exactly now-minus-last-alive
  printf '%s %s\n' "$first" "$now" > "$wc_state" 2>/dev/null || true
  elapsed=$(( now - first ))
  if [ "$elapsed" -ge "$wallclock_cap" ] 2>/dev/null; then
    # Past the cap, LANDING still passes: a `govern:ship` call (npm run govern:ship, or
    # scripts/govern/ship.sh directly), a Write/Edit of a file under governor/reports/, and a
    # Write/Edit of .governor-notes.md. A worker that finished its work just before the cap would
    # otherwise be unable to open its PR or leave its report, and a capped worker would be unable to
    # leave the handoff the next attempt starts from. This is an allowance for finishing, not a
    # security boundary: everything else is denied exactly as before.
    if landing_call; then
      exit 0
    fi
    if [ "$cap_src" = "packet" ]; then
      cap_from="the Wall-clock cap in its dispatch packet"
    else
      cap_from="GOVERN_AGENT_WALLCLOCK, the session default, because no dispatch packet named a cap"
    fi
    deny "[AGENT WATCHDOG] wall-clock: this child (agent_id=${agent_id}, agent_type=${agent_type:-unknown}) has been running ~${elapsed}s, past the ${wallclock_cap}s cap (${cap_from}). Do not start another tool call, except to land work you already finished: a govern:ship call, a Write or Edit under governor/reports/, and a Write or Edit of .governor-notes.md still pass. Append your handoff block to .governor-notes.md, then stop and return your final response as your structured report: an honest status, and if you cannot finish, a filled escalation naming what is left and why. This agent cannot be resumed: a resume gives back only time the child spent stopped below the cap, and this child is past it, so every call after a resume is denied too. Name in the escalation that the advisor re-dispatches the ticket with GOVERN_AGENT_WALLCLOCK=<seconds> npm run govern:dispatch -- <N>: that adopts this worktree with its uncommitted work, and the new packet records the raised cap."
  fi
fi

exit 0

# ── traps: what does NOT port, and what already covers the case they existed for ───────────────
# The retired launcher's own wrapping process used an EXIT/INT/TERM trap to do three things on
# every exit path: (1) reap its own wall-clock/token/early-abort watchdog subshells so a killed governor
# never leaks a `sleep`-holding process, (2) kill_tree a forked `claude -p` OS process plus every
# grandchild it spawned, so a stopped/killed governor never leaves an orphaned process reparented
# to init and billing a box, (3) record the attempt outcome so a SIGKILLed attempt is never
# miscounted as a completed one for sizing history.
#
# None of that has a hook equivalent, and this file does not invent one. Whether SessionEnd's own
# worktree/session-end-cleanup.sh covers the case those traps existed for, checked directly rather
# than assumed:
#   - (1) and (3) do not apply here at all: an in-session Agent child is NOT a separate OS process
#     the way a forked `claude -p` is, it is a sidechain inside the SAME running `claude` process
#     (verified live: its transcript is a `subagents/` file under the parent's OWN session
#     directory, not a second top-level session), so there is no second process to leak, and no
#     per-attempt sizing ledger to protect.
#   - (2)'s actual analogue, SOMETHING left running after a session ends
#     uncleanly — is PARTIALLY covered. session-end-cleanup.sh kills every process still bound to
#     this worktree's own dev-server ports (kill_port, scoped to processes whose cwd is under the
#     worktree), which is the concrete instance of "a dead run leaving something behind" this
#     workspace actually has (it ships no cloud/deploy infra, so a deploy sweep would have nothing
#     to sweep here either way). It does NOT reap an arbitrary background process a child started
#     outside the known REPO_PORTS list: there is no in-session equivalent of govern::kill_tree's
#     generic PID-tree walk.
#   - Neither this hook nor SessionEnd survives a hard SIGKILL/OOM/host-restart of the whole
#     session, but that is not a NEW gap opened by retiring the launcher: its own EXIT trap
#     carried the identical caveat, a hard SIGKILL leaves a worktree with zero cleanup either
#     way. SessionEnd's own documented matcher values
#     (`clear`, `resume`, `logout`, `prompt_input_exit`, `other`) list graceful termination only;
#     the platform's docs do not claim it fires on an unclean kill either.
# Net: parity on the graceful-exit path for the one resource class this workspace has (worktree
# dev-server ports); no parity for a hard kill; no equivalent of a generic arbitrary-process reap.
# Recorded here rather than claimed as full parity.
