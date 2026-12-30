#!/usr/bin/env bash
# shiploop fleet monitor — the in-session channel for stuck-worker alerts.
#
# Registered as a plugin Monitor (monitors/monitors.json). Claude Code runs it as a persistent
# background process for the session's lifetime and turns EVERY LINE IT PRINTS ON STDOUT into a
# notification in the driver's context.
#
# That last sentence is the entire design constraint. shiploop's whole thesis is that the driver's
# context is the scarce resource; a monitor that reported everything would spend it faster than the
# work it reports saves. So:
#
#   • DEDUPED. An identical message inside GOVERN_MONITOR_DEDUPE_S is dropped.
#   • RATE LIMITED. At most GOVERN_MONITOR_MAX_PER_MIN lines per 60s window. Everything over the
#     limit in one poll is joined into ONE line naming each subagent, printed at the end of that
#     poll, so a 12-way fan-out cannot flood and no alert is lost.
#   • SILENT WITH NO FLEET. A session with no shiploop workspace prints absolutely nothing and
#     costs one poll every GOVERN_MONITOR_POLL_S seconds. It does not exit, so a fleet started
#     later in the same session is still picked up.
#
# STUCK-WORKER ALERTS. On every poll it runs tools/worker-alerts.sh, which reads the session's own
# subagent transcripts and prints a line for a subagent that has gone silent or keeps repeating a
# failing command. That check owns the rationale (an alert to the advisor, never a cap on the
# worker), the signals and the gate: it prints nothing outside a shiploop workspace, so a session
# with no fleet stays silent. GOVERN_WORKER_ALERTS=0 turns off only these alerts.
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
# any child: the trap kills every live child of this shell and removes the scratch
# directory.
govern_monitor_cleanup() {
  trap - TERM INT EXIT
  local c
  [[ -n "${MON_TMP:-}" ]] && rm -rf "$MON_TMP" 2>/dev/null
  for c in $(pgrep -P "$$" 2>/dev/null); do kill "$c" 2>/dev/null || true; done
  exit 0
}
trap govern_monitor_cleanup TERM INT EXIT

ALERTS_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/worker-alerts.sh"
# Scratch space for the alert state; a monitor that cannot get any has nothing
# to do and idles out quietly.
MON_TMP="$(mktemp -d 2>/dev/null)" || exit 0
ALERTS_STATE=""
if [[ "${GOVERN_WORKER_ALERTS:-1}" != "0" && -f "$ALERTS_SCRIPT" ]]; then
  ALERTS_STATE="$MON_TMP/alerts"; mkdir -p "$ALERTS_STATE" 2>/dev/null || ALERTS_STATE=""
fi

# ── rate limit + dedupe state ───────────────────────────────────────────────────────────────────
WINDOW_START=0; WINDOW_N=0
OVER_N=0; OVER_NAMES=""   # this poll's alerts past the limit
LAST_KEYS=""   # newline-separated "<epoch> <key>" entries, pruned by age

emit() { # <dedupe-key> <message> <short name>
  local key="$1" msg="$2" who="${3:-$1}" now line ts k kept=""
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
    WINDOW_START="$now"; WINDOW_N=0
  fi
  if [[ "$WINDOW_N" -ge "$MAX_PER_MIN" ]]; then
    OVER_N=$((OVER_N+1))
    OVER_NAMES="${OVER_NAMES:+$OVER_NAMES; }$who"
    return 0
  fi
  WINDOW_N=$((WINDOW_N+1))
  printf '%s\n' "$msg"
  return 0
}

# One alert pass: each line the check prints is "<dedupe-key><TAB><message><TAB><short name>".
poll_alerts() {
  local akey amsg awho
  [[ -n "$ALERTS_STATE" ]] || return 0
  OVER_N=0; OVER_NAMES=""
  while IFS=$'\t' read -r akey amsg awho; do
    [[ -n "$akey" && -n "$amsg" ]] || continue
    emit "$akey" "$amsg" "$awho"
  done < <(GOVERN_WORKER_ALERTS_STATE="$ALERTS_STATE" bash "$ALERTS_SCRIPT" 2>/dev/null)
  if [[ "$OVER_N" -gt 0 ]]; then
    printf 'shiploop fleet: %s more stuck-subagent alert(s) past the monitor rate limit (%s/min): %s. You can SendMessage each, TaskStop it, or leave it.\n' \
      "$OVER_N" "$MAX_PER_MIN" "$OVER_NAMES"
  fi
  return 0
}

# ── main loop ───────────────────────────────────────────────────────────────────────────────────
while :; do
  poll_alerts
  sleep "$POLL_S"
done
