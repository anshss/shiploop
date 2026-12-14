#!/usr/bin/env bash
# shiploop fleet monitor — the in-session channel for the fleet: governor-spawned workers AND
# in-session `Agent` children carrying the agent-progress-guard.sh SubagentStop hook
# (governor/events.jsonl's `agent_progress_alarm` type — see that hook + govern::early_abort_reason
# in scripts/govern/lib/common.sh for what fires it).
#
# Registered as a plugin Monitor (monitors/monitors.json). Claude Code runs it as a persistent
# background process for the session's lifetime and turns EVERY LINE IT PRINTS ON STDOUT into a
# notification in the driver's context.
#
# That last sentence is the entire design constraint. shiploop's whole thesis is that the driver's
# context is the scarce resource; a monitor that tailed the event log would spend it faster than the
# work it reports saves. So:
#
#   • TRANSITIONS ONLY. A worker starting, finishing, escalating, parking; a run starting/finishing.
#     Never a raw tail, never a periodic "still running" heartbeat.
#   • DEDUPED. An identical message inside GOVERN_MONITOR_DEDUPE_S is dropped.
#   • RATE LIMITED. At most GOVERN_MONITOR_MAX_PER_MIN lines per 60s window; the overflow is
#     collapsed into ONE "N more suppressed" line per window, so a 12-way fan-out cannot flood.
#   • SILENT WITH NO FLEET. No event log (i.e. almost every session ever) prints absolutely nothing
#     and costs one stat() every GOVERN_MONITOR_POLL_S seconds. It does not exit, so a fleet started
#     later in the same session is still picked up.
#   • NEVER REPLAYS HISTORY. It attaches at the END of the log; events from before the session
#     started are not the driver's business.
#
# STUCK-WORKER ALERTS. On every poll it also runs tools/worker-alerts.sh, which reads the session's
# own subagent transcripts and prints a line for a subagent that has gone silent or keeps repeating
# a failing command. That check owns the rationale (an alert to the advisor, never a cap on the
# worker), the signals and the gate: it prints nothing outside a shiploop workspace, so a session
# with no fleet stays silent. Its lines pass through the SAME dedupe and rate limit as the event
# relay, and they do not depend on the event log existing or on GOVERN_EVENTS. GOVERN_WORKER_ALERTS=0
# turns off only these alerts.
#
# Self-contained on purpose: it must run in ANY session, including one with no shiploop workspace,
# so it never sources scripts/govern/lib/common.sh (which requires a workspace config file).
set -uo pipefail

POLL_S="${GOVERN_MONITOR_POLL_S:-15}"
DEDUPE_S="${GOVERN_MONITOR_DEDUPE_S:-120}"
MAX_PER_MIN="${GOVERN_MONITOR_MAX_PER_MIN:-6}"
# Kill switch: a session that wants nothing from this sets GOVERN_MONITOR=0 and the process idles
# out immediately rather than being half-alive.
[[ "${GOVERN_MONITOR:-1}" == "0" ]] && exit 0

# A monitor that gets killed (a test's cleanup, a session teardown) must not strand
# its tail child: the trap kills every live child of this shell and removes the scratch
# directory. A stranded tail would re-parent and follow a deleted log forever.
govern_monitor_cleanup() {
  trap - TERM INT EXIT
  local c
  [[ -n "${MON_TMP:-}" ]] && rm -rf "$MON_TMP" 2>/dev/null
  for c in $(pgrep -P "$$" 2>/dev/null); do kill "$c" 2>/dev/null || true; done
  exit 0
}
trap govern_monitor_cleanup TERM INT EXIT

ALERTS_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/worker-alerts.sh"
# Scratch space for the event buffer and the alert state; a monitor that cannot get any has nothing
# to do and idles out quietly.
MON_TMP="$(mktemp -d 2>/dev/null)" || exit 0
ALERTS_STATE=""
if [[ "${GOVERN_WORKER_ALERTS:-1}" != "0" && -f "$ALERTS_SCRIPT" ]]; then
  ALERTS_STATE="$MON_TMP/alerts"; mkdir -p "$ALERTS_STATE" 2>/dev/null || ALERTS_STATE=""
fi

find_log() { # walk up from the session cwd (and CLAUDE_PROJECT_DIR) for governor/events.jsonl
  local d i
  if [[ -n "${GOVERN_EVENTS_FILE:-}" && -f "${GOVERN_EVENTS_FILE:-}" ]]; then
    printf '%s' "$GOVERN_EVENTS_FILE"; return 0
  fi
  for d in "${CLAUDE_PROJECT_DIR:-}" "$PWD"; do
    [[ -n "$d" && -d "$d" ]] || continue
    d="$(cd "$d" 2>/dev/null && pwd)" || continue
    i=0
    while [[ -n "$d" && "$d" != "/" && "$i" -lt 12 ]]; do
      if [[ -f "$d/governor/events.jsonl" ]]; then printf '%s' "$d/governor/events.jsonl"; return 0; fi
      d="$(dirname "$d")"; i=$((i+1))
    done
  done
  return 1
}

# Field extractor for ONE of our own event lines. sed, not jq: the monitor must not require jq, and
# the lines are flat one-level JSON this repo emits itself. Anchored on `,"key":` / `{"key":` so a
# key name inside a (backslash-escaped) string value cannot false-match.
jget() { # <line> <key>
  local line="$1" key="$2" v
  v="$(printf '%s' "$line" | sed -n "s/.*[{,]\"$key\":\"\\([^\"]*\\)\".*/\\1/p" | head -1)"
  if [[ -z "$v" ]]; then
    v="$(printf '%s' "$line" | sed -n "s/.*[{,]\"$key\":\\([^,}\"]*\\).*/\\1/p" | head -1)"
  fi
  printf '%s' "$v"
  return 0
}

# ── rate limit + dedupe state ───────────────────────────────────────────────────────────────────
WINDOW_START=0; WINDOW_N=0; WINDOW_SUPPRESSED=0
LAST_KEYS=""   # newline-separated "<epoch> <key>" entries, pruned by age

emit() { # <dedupe-key> <message>
  local key="$1" msg="$2" now line ts k kept=""
  now="$(date +%s)"

  # Dedupe: identical key seen inside DEDUPE_S → drop. Prune while scanning so the list stays small.
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    ts="${line%% *}"; k="${line#* }"
    [[ $(( now - ts )) -lt "$DEDUPE_S" ]] || continue
    [[ "$k" == "$key" ]] && return 0
    kept+="$line"$'\n'
  done <<<"$LAST_KEYS"
  LAST_KEYS="$kept$now $key"$'\n'

  # Rate limit, per 60s window.
  if [[ $(( now - WINDOW_START )) -ge 60 ]]; then
    if [[ "$WINDOW_SUPPRESSED" -gt 0 ]]; then
      printf 'shiploop fleet: %s more event(s) suppressed by the monitor rate limit (%s/min)\n' \
        "$WINDOW_SUPPRESSED" "$MAX_PER_MIN"
    fi
    WINDOW_START="$now"; WINDOW_N=0; WINDOW_SUPPRESSED=0
  fi
  if [[ "$WINDOW_N" -ge "$MAX_PER_MIN" ]]; then
    WINDOW_SUPPRESSED=$((WINDOW_SUPPRESSED+1))
    return 0
  fi
  WINDOW_N=$((WINDOW_N+1))
  printf '%s\n' "$msg"
  return 0
}

handle() { # <event line>
  local line="$1" typ aid atype st model to frm lbl
  typ="$(jget "$line" type)"
  case "$typ" in
    run_started)
      emit "run-start" "shiploop fleet: governor run started (mode=$(jget "$line" mode), target=$(jget "$line" target), up to $(jget "$line" parallel) driver(s))" ;;
    worker_spawned)
      # Keyed on the worker's own agent_id, not a ticket: a worker is an in-session subagent, and
      # templates/hooks/worker-event-emit.sh (the only writer of this event) sees an agent_id, never
      # a ticket number.
      aid="$(jget "$line" agent_id)"; [[ -n "$aid" ]] || return 0
      atype="$(jget "$line" agent_type)"
      emit "spawn-$aid" "shiploop fleet: worker started ($aid, ${atype:-worker})" ;;
    worker_escalated)
      aid="$(jget "$line" agent_id)"; [[ -n "$aid" ]] || return 0
      frm="$(jget "$line" from)"; to="$(jget "$line" to)"
      emit "esc-$aid-$to" "shiploop fleet: $aid escalated ${frm:-?} -> ${to:-?} ($(jget "$line" reason))" ;;
    worker_done)
      aid="$(jget "$line" agent_id)"; [[ -n "$aid" ]] || return 0
      st="$(jget "$line" status)"
      # `stale` is a bookkeeping reap written by status.sh, not something that happened to a worker.
      [[ "$st" == "stale" ]] && return 0
      emit "done-$aid-$st" "shiploop fleet: worker $st ($aid, $(jget "$line" model))" ;;
    ticket_parked)
      t="$(jget "$line" ticket)"
      emit "park-$t" "shiploop fleet: #$t PARKED — needs a human decision" ;;
    agent_progress_alarm)
      # agent-progress-guard.sh (SubagentStop) caught an in-session `Agent` child
      # about to stop on a doom signature (stall/loop/rising errors) — its own completion claim,
      # whatever it turns out to be, is not evidence on its own. One line per (agent, reason) pair
      # inside the dedupe window, not per re-fire, so a child forced through several blocked stops
      # by the same signature does not flood.
      lbl="$(jget "$line" agent_type)"; frm="$(jget "$line" agent_id)"
      emit "agent-alarm-$frm" "shiploop fleet: in-session agent ($lbl, $frm) stop blocked — $(jget "$line" reason)" ;;
    run_done)
      emit "run-done" "shiploop fleet: run finished — resolved=$(jget "$line" resolved) parked=$(jget "$line" parked) failed=$(jget "$line" failed)" ;;
    # driver_spawned / driver_reaped are deliberately NOT surfaced: they are fan-out plumbing, one
    # per driver on top of the per-ticket events that already say what is happening.
    *) return 0 ;;
  esac
  return 0
}

# One alert pass: each line the check prints is "<dedupe-key><TAB><message>".
LAST_ALERT_POLL=0
poll_alerts() {
  local now akey amsg
  [[ -n "$ALERTS_STATE" ]] || return 0
  now="$(date +%s)"
  [[ $(( now - LAST_ALERT_POLL )) -ge "$POLL_S" ]] || return 0
  LAST_ALERT_POLL="$now"
  while IFS=$'\t' read -r akey amsg; do
    [[ -n "$akey" && -n "$amsg" ]] || continue
    emit "$akey" "$amsg"
  done < <(GOVERN_WORKER_ALERTS_STATE="$ALERTS_STATE" bash "$ALERTS_SCRIPT" 2>/dev/null)
  return 0
}

# ── main loop ───────────────────────────────────────────────────────────────────────────────────
# Outer loop re-resolves the log, so a fleet that starts (or a workspace that is created) mid-session
# is picked up without the monitor ever having printed anything in the meantime.
#
# The tail runs as a background job writing to a scratch file, and this loop reads that file from a
# kept descriptor once a second. A blocking read on the tail's pipe could not wake up for the alert
# pass on a quiet log, and a read with a timeout is reported differently by the bash 3.2 that macOS
# ships. `carry` holds a line the tail has only half written.
while :; do
  LOG="$(find_log || true)"
  if [[ -z "$LOG" ]]; then poll_alerts; sleep "$POLL_S"; continue; fi

  # Attach at the END. `tail -n0 -F` also survives the log being rotated or recreated, which is what
  # happens when a workspace is re-scaffolded mid-session.
  EVBUF="$MON_TMP/events.$$.$RANDOM"
  : > "$EVBUF"
  tail -n 0 -F "$LOG" >"$EVBUF" 2>/dev/null &
  TAILPID=$!
  exec 3< "$EVBUF"
  carry=""
  while :; do
    while IFS= read -r line <&3; do
      line="$carry$line"; carry=""
      [[ -n "$line" ]] && handle "$line"
    done
    [[ -n "$line" ]] && carry="$carry$line"
    poll_alerts
    kill -0 "$TAILPID" 2>/dev/null || break
    sleep 1
  done
  exec 3<&-
  rm -f "$EVBUF"

  # tail exited (log vanished, or the process was signalled) — fall back to polling for it.
  sleep "$POLL_S"
done
