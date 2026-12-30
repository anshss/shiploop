#!/usr/bin/env bash
# govern:status — what the fleet is doing RIGHT NOW.
#
# Prints the live-worker section: what each subagent of the newest session is doing now — when it
# was dispatched, when it last called a tool, how long it has been idle, which background tasks it
# started and never saw finish (a worker parked on one is never woken by it), what state its
# branch's PR is in, and the tail of the last gate log it mentioned. It reads the newest session's
# `subagents/` directory under the Claude project dir for this workspace
# (GOVERN_STATUS_SUBAGENTS_DIR overrides, which is also the test seam), so it works standalone.
# Text only. No model call, no network, no lock: safe to run from inside a Claude session, from CI,
# or over SSH while a run is mid-flight. The operator's recorded focus area (queue/focus.md) heads the
# output when there is one.
#
# Usage:
#   scripts/govern/status.sh              # text
#
# Exit codes: 0 always; an idle fleet is not an error.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)  sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'unknown argument: %s (try --help)\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

# ── live workers of this session, read from their own transcripts ───────────────────────────────
# This section says what each subagent is doing now: when it was dispatched, when it last called a
# tool, how long it has been idle, which
# background tasks it started and never saw finish (a worker parked on one is never woken by it),
# what state its branch's PR is in, and the tail of the last gate log it mentioned. It reads the
# newest session's `subagents/` directory under the Claude project dir for this workspace
# (GOVERN_STATUS_SUBAGENTS_DIR overrides, which is also the test seam), so it works with no event
# log at all. Kill switch: GOVERN_STATUS_WORKERS=0. Needs jq; silent without it.
status_subagents_dir() { # -> the subagents dir of the newest session, "" if none
  local d="${GOVERN_STATUS_SUBAGENTS_DIR:-}" proj enc newest
  if [[ -n "$d" ]]; then [[ -d "$d" ]] && printf '%s' "$d"; return 0; fi
  enc="$(printf '%s' "$WS_ROOT" | sed 's/[^A-Za-z0-9]/-/g')"
  proj="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$enc"
  [[ -d "$proj" ]] || return 0
  newest="$(ls -t "$proj"/*/subagents/agent-*.jsonl 2>/dev/null | sed -n '1p')"
  [[ -n "$newest" ]] && dirname "$newest"
  return 0
}

status_worker_facts() { # <transcript> -> "first_ts last_ts last_tool_ts last_is_tool" (epoch seconds, 0 = none)
  LC_ALL=C tr -d '\000' < "$1" 2>/dev/null | jq -R 'fromjson? // empty' 2>/dev/null | jq -rs '
    def ep: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
    def kinds: (.message.content | if type == "array" then map(.type) else [] end);
    ([ .[] | select(.timestamp != null) ]) as $t
    | ([ .[] | select(.type == "assistant") | select(kinds | any(. == "tool_use" or . == "text")) ]) as $a
    | [ (try ($t | first | .timestamp | ep) catch 0),
        (try ($t | last | .timestamp | ep) catch 0),
        (try ([ $a[] | select(kinds | any(. == "tool_use")) | select(.timestamp != null) ] | last | .timestamp | ep) catch 0),
        (if ($a | length) > 0 and ($a | last | kinds | any(. == "tool_use")) then 1 else 0 end) ]
    | @tsv' 2>/dev/null || true
  return 0
}

status_hms() { # <seconds> -> 45s, 12m, 3h05m
  local s="${1:-0}"
  [[ "$s" =~ ^[0-9]+$ ]] || s=0
  if [[ "$s" -lt 60 ]]; then printf '%ss' "$s"
  elif [[ "$s" -lt 3600 ]]; then printf '%sm' $(( s / 60 ))
  else printf '%dh%02dm' $(( s / 3600 )) $(( s % 3600 / 60 )); fi
  return 0
}

status_workers() { # prints the section; nothing when there is nothing to say
  [[ "${GOVERN_STATUS_WORKERS:-1}" != "0" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  local dir f aid meta wname wmodel first last ltool islast state pend idle stale_s now_s n=0
  dir="$(status_subagents_dir)"
  [[ -n "$dir" ]] || return 0
  stale_s="${GOVERN_WORKER_STALE_S:-7200}"
  now_s="$(date +%s)"
  for f in $(ls -t "$dir"/agent-*.jsonl 2>/dev/null); do
    aid="$(basename "$f" .jsonl)"; aid="${aid#agent-}"
    IFS=$'\t' read -r first last ltool islast <<<"$(status_worker_facts "$f")"
    [[ "${last:-0}" =~ ^[0-9]+$ && "${last:-0}" -gt 0 ]] || continue
    [[ $(( now_s - last )) -lt "$stale_s" ]] || continue
    meta="${f%.jsonl}.meta.json"
    wname="$aid"; wmodel=""
    if [[ -f "$meta" ]]; then
      wname="$(jq -r '.name // empty' "$meta" 2>/dev/null)"; wname="${wname:-$aid}"
      wmodel="$(jq -r '.model // empty' "$meta" 2>/dev/null)"
    fi
    pend=""
    if command -v govern::pending_bg_tasks_for >/dev/null 2>&1; then
      pend="$(govern::pending_bg_tasks_for "$aid" "$f" 2>/dev/null || true)"
    else
      pend="$(govern::pending_bg_tasks "$f" 2>/dev/null || true)"
    fi
    idle=$(( now_s - last ))
    if [[ -n "$pend" ]]; then state="PARKED"
    elif [[ "$islast" == "1" ]]; then state="running"
    else state="stopped"; fi
    n=$((n+1))
    [[ "$n" -eq 1 ]] && printf 'workers (this session):\n'
    printf '  %-22s %-7s %-8s dispatched %s ago · last tool %s · idle %s\n' "$wname" "${wmodel:-?}" "$state" \
      "$(status_hms "$(( now_s - first ))")" \
      "$([[ "${ltool:-0}" -gt 0 ]] && printf '%s ago' "$(status_hms "$(( now_s - ltool ))")" || printf 'none')" "$(status_hms "$idle")"
    [[ -n "$pend" ]] && printf '    waiting on background task(s): %s\n' "$pend"
    status_worker_pr "$wname"
    status_worker_log "$f"
  done
  [[ "$n" -gt 0 ]] || true
  return 0
}

# PR state for the worker's ticket: the PRs its dispatch record holds (copied from the report at
# resolve), else, for each sub-repo its worktree checks out, the PRs on the head branch ship.sh pushes
# for the ticket. Every read goes through lib/facts.sh, bounded; silent when gh or the record is missing.
status_worker_pr() { # <worker name, worker-<N>>
  local num rec wt primary r slug br line pnum pstate
  [[ "${GOVERN_STATUS_PR:-1}" != "0" ]] || return 0
  command -v gh >/dev/null 2>&1 || return 0
  num="$(printf '%s' "$1" | sed -n -E 's/^worker-([0-9]+).*$/\1/p')"
  [[ -n "$num" ]] || return 0
  rec="$(govern::ticket_record "$num" 2>/dev/null || true)"
  [[ -n "$rec" ]] || return 0
  if [[ "$(jq '(.prs // []) | length' <<<"$rec" 2>/dev/null || echo 0)" -gt 0 ]]; then
    while IFS=$'\t' read -r r pnum; do
      [[ -n "$r" && -n "$pnum" ]] || continue
      pstate="$(govern::pr_state "$r" "$pnum" 2>/dev/null || true)"
      printf '    PR: %s#%s %s\n' "$r" "$pnum" "${pstate:-?}"
    done < <(jq -r '.prs[] | "\(.repo)\t\(.number)"' <<<"$rec" 2>/dev/null || true)
    return 0
  fi
  wt="$(jq -r '.path // ""' <<<"$rec" 2>/dev/null || true)"
  primary="$(jq -r '.primary // empty' <<<"$rec" 2>/dev/null || true)"
  [[ "$primary" =~ ^[0-9]+$ ]] || primary="$num"
  [[ -n "$wt" && -d "$wt" ]] || return 0
  for r in "${REPOS[@]}"; do
    [[ -d "$wt/$r" ]] || continue
    br="$(govern::ticket_branch "$primary" "$r" 2>/dev/null || true)"
    [[ -n "$br" ]] || continue
    line="$(govern::branch_prs "$r" "$br" 2>/dev/null | sed -n '1p' || true)"
    [[ -n "$line" ]] && printf '    PR: %s#%s %s\n' "$r" "$(cut -f1 <<<"$line")" "$(cut -f2 <<<"$line")"
  done
  return 0
}

# The last .log path the worker's transcript mentions that still exists on disk, with its tail.
status_worker_log() { # <transcript>
  local p lp=""
  while IFS= read -r p; do
    [[ -f "$p" ]] && lp="$p"
  done < <(grep -oE '/[A-Za-z0-9_./-]+\.log' "$1" 2>/dev/null | awk '!seen[$0]++' || true)
  [[ -n "$lp" ]] || return 0
  printf '    log: %s\n' "$lp"
  tail -n 3 "$lp" 2>/dev/null | sed 's/^/      /'
  return 0
}

status_focus() { # the operator's recorded focus area on one line, nothing when none is recorded
  local area
  area="$(govern::focus_section Area "$QUEUE_DIR/focus.md" | tr '\n' ' ')"
  area="${area% }"
  [[ -z "$area" ]] || printf 'focus: %s\n' "$area"
  return 0
}

status_focus
status_workers
exit 0
