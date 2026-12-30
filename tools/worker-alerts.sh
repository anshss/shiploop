#!/usr/bin/env bash
# shiploop stuck-worker check: one pass over the running subagents of THIS session, printing one
# `<dedupe-key><TAB><message><TAB><short name>` line per newly stuck subagent. tools/fleet-monitor.sh
# calls it on every poll and turns each line into a notification in the advisor's session, or, past
# its rate limit, lists the short names together in one. A line printed here counts as sent (its
# episode is marked), so the caller has to deliver every one.
#
# Why this is an alert to the advisor and not a cap on the worker. A subagent runs inside the
# advisor's session: the advisor can stop it (TaskStop), steer it (SendMessage) or leave it alone at
# any moment, and every shipped agent type already has a turn limit that stops it with its context
# kept. What the advisor cannot do is SEE a subagent that has gone quiet, so the missing piece is
# visibility, not another ceiling. A ceiling on elapsed time also cuts off workers that are still
# converging (they simply take long), loses their context, and tells the advisor nothing, so no
# check here ever denies or kills anything. Elapsed time is only ever measured against what the
# subagent is itself waiting on: a call still inside its own timeout is never an alert.
#
# Two signals, each one line per episode:
#   * SILENT: inside one tool call longer than that call's timeout plus the grace, or, outside any
#     call, nothing written for GOVERN_WORKER_SILENCE_S. A subagent waiting on a running child of
#     its own is never silent (the child is watched on its own), and a stopped subagent is never
#     watched.
#   * REPEATING A FAILURE: its last GOVERN_WORKER_REPEAT_N tool calls are the same Bash command
#     back to back, each with an error result. Identical commands that succeed, or an edit between
#     the runs, are not this.
# A SILENT episode re-arms when the subagent writes again; a REPEAT episode re-arms when it runs a
# different command.
#
# Where things are read from (all under the session's own folder, any agent type at any depth):
#   <config>/projects/<slug>/<session-id>.jsonl                      the session transcript
#   <config>/projects/<slug>/<session-id>/subagents/agent-<id>.jsonl one per subagent (+ .meta.json)
# A subagent is STOPPED when its own last message is a final assistant message (no tool call), or
# when its parent's transcript holds a <task-notification> naming it that is not older than the
# subagent's last write. The parent is the transcript of the meta's parentAgentId, else the session
# transcript; parents are read incrementally from a kept offset.
#
# Silent unless ALL hold: GOVERN_WORKER_ALERTS is not 0, jq is installed, the session has an id,
# its folder exists, and a scripts/lib/workspace.sh exists at or above the session's directory.
# Never fails: every error path prints nothing and exits 0.
#
# State (per-agent parse cache, stop notices, episode markers, parent offsets) lives in
# $GOVERN_WORKER_ALERTS_STATE, which the caller keeps between passes. Without it the script uses a
# per-session directory under TMPDIR.
#
# Tunables: GOVERN_WORKER_SILENCE_S (600), GOVERN_WORKER_SILENCE_GRACE_S (300),
# GOVERN_WORKER_REPEAT_N (5). A Bash call without a timeout is measured against
# BASH_DEFAULT_TIMEOUT_MS (Claude Code's own default is 120000), and every Bash limit is capped at
# the larger of BASH_MAX_TIMEOUT_MS (default 600000) and the default.
set -uo pipefail

[[ "${GOVERN_WORKER_ALERTS:-1}" == "0" ]] && exit 0
command -v jq >/dev/null 2>&1 || exit 0
SESSION_ID="${CLAUDE_CODE_SESSION_ID:-}"
[[ -n "$SESSION_ID" ]] || exit 0

num() { # <value> <default>
  case "$1" in (""|*[!0-9]*) printf '%s' "$2" ;; (*) printf '%s' "$1" ;; esac
  return 0
}
SILENCE_S="$(num "${GOVERN_WORKER_SILENCE_S:-}" 600)"
GRACE_S="$(num "${GOVERN_WORKER_SILENCE_GRACE_S:-}" 300)"
REPEAT_N="$(num "${GOVERN_WORKER_REPEAT_N:-}" 5)"
[[ "$REPEAT_N" -ge 1 ]] || REPEAT_N=5
BASH_DEFAULT_MS="$(num "${BASH_DEFAULT_TIMEOUT_MS:-}" 120000)"
BASH_MAX_MS="$(num "${BASH_MAX_TIMEOUT_MS:-}" 600000)"
[[ "$BASH_MAX_MS" -ge "$BASH_DEFAULT_MS" ]] || BASH_MAX_MS="$BASH_DEFAULT_MS"

# Workspace gate: the monitor runs in every session; only a shiploop workspace gets alerts.
in_workspace() {
  local d i
  for d in "${CLAUDE_PROJECT_DIR:-}" "$PWD"; do
    [[ -n "$d" && -d "$d" ]] || continue
    d="$(cd "$d" 2>/dev/null && pwd)" || continue
    i=0
    while [[ -n "$d" && "$d" != "/" && "$i" -lt 12 ]]; do
      [[ -f "$d/scripts/lib/workspace.sh" ]] && return 0
      d="$(dirname "$d")"; i=$((i+1))
    done
  done
  return 1
}
in_workspace || exit 0

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SUBDIR=""; SESSION_FILE=""
for d in "$CONFIG_DIR"/projects/*/"$SESSION_ID"; do
  if [[ -d "$d/subagents" ]]; then SUBDIR="$d/subagents"; SESSION_FILE="$d.jsonl"; break; fi
done
[[ -n "$SUBDIR" ]] || exit 0

STATE="${GOVERN_WORKER_ALERTS_STATE:-${TMPDIR:-/tmp}/shiploop-worker-alerts-$(id -u)-$SESSION_ID}"
mkdir -p "$STATE/a" "$STATE/n" "$STATE/o" "$STATE/m" "$STATE/t" "$STATE/e" 2>/dev/null || exit 0

US=$'\037'
NOW="$(date +%s)"

# One stat for every file. GNU first, BSD second; the output is "<mtime> <size> <path>".
stat_all() { # <file>...
  stat -c '%Y %s %n' "$@" 2>/dev/null || stat -f '%m %z %N' "$@" 2>/dev/null
}

shopt -s nullglob
FILES=("$SUBDIR"/agent-*.jsonl)
[[ "${#FILES[@]}" -gt 0 ]] || exit 0

IDS=(); MT=(); SZ=()
while read -r m s p; do
  [[ -n "$p" && "$m" =~ ^[0-9]+$ ]] || continue
  b="${p##*/}"; b="${b#agent-}"; b="${b%.jsonl}"
  IDS+=("$b"); MT+=("$m"); SZ+=("$s")
done < <(stat_all "${FILES[@]}")
[[ "${#IDS[@]}" -gt 0 ]] || exit 0

field() { # <delimited-line> <1-based index> ; fields joined by $US, empty fields preserved
  local line="$1" n="$2" i=1 rest
  rest="$line"
  while [[ "$i" -lt "$n" ]]; do
    [[ "$rest" == *"$US"* ]] || { printf ''; return 0; }
    rest="${rest#*"$US"}"; i=$((i+1))
  done
  printf '%s' "${rest%%"$US"*}"
  return 0
}

# ── meta: description, parent, spawning tool call (static, cached once per agent) ───────────────
load_meta() { # <id>
  local id="$1" mf="$SUBDIR/agent-$1.meta.json" out
  [[ -f "$STATE/m/$id" ]] && return 0
  [[ -f "$mf" ]] || return 0
  out="$(jq -r --arg us "$US" '[ (.description // .agentType // ""), (.parentAgentId // ""), (.toolUseId // "") ]
         | map(gsub("[\\t\\r\\n]+"; " ")) | join($us)' "$mf" 2>/dev/null)" || return 0
  [[ -n "$out" ]] || return 0
  printf '%s\n' "$out" > "$STATE/m/$id"
  [[ -n "$(field "$out" 3)" ]] && printf '%s\n' "$id" > "$STATE/t/$(field "$out" 3)"
  return 0
}
i=0
while [[ "$i" -lt "${#IDS[@]}" ]]; do load_meta "${IDS[$i]}"; i=$((i+1)); done

# ── parents' transcripts: which subagents has a <task-notification> named, and when ─────────────
scan_notices() { # <file> <state-key> <size>
  local f="$1" key="$2" size="$3" off chunk total partial
  [[ -f "$f" ]] || return 0
  off="$(cat "$STATE/o/$key" 2>/dev/null || true)"; off="$(num "$off" 0)"
  [[ "$size" -ge "$off" ]] || off=0
  [[ "$size" -gt "$off" ]] || return 0
  chunk="$STATE/chunk.$$"
  tail -c +"$((off + 1))" "$f" > "$chunk" 2>/dev/null || { rm -f "$chunk"; return 0; }
  total="$(wc -c < "$chunk" | tr -d ' ')"
  partial=0
  if [[ -n "$(tail -c 1 "$chunk" | tr -d '\n')" ]]; then partial="$(tail -n 1 "$chunk" | wc -c | tr -d ' ')"; fi
  LC_ALL=C grep -a '<task-notification>' "$chunk" 2>/dev/null | LC_ALL=C grep -av prompt_snapshot \
    | jq -R -r --arg us "$US" '
        fromjson? | select(type == "object")
        | (.timestamp // "" | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0) as $t
        | [ (.message.content? | if type == "string" then . elif type == "array" then (.[] | select(type == "object" and .type == "text") | .text) else empty end),
            (.attachment.prompt? // empty) ]
        | .[] | select(type == "string" and startswith("<task-notification>"))
        | scan("<task-id>([A-Za-z0-9_-]+)</task-id>") | .[0] + $us + ($t | tostring)' 2>/dev/null \
    | while IFS="$US" read -r nid nts; do
        [[ -n "$nid" && "$nts" =~ ^[0-9]+$ ]] || continue
        prev="$(cat "$STATE/n/$nid" 2>/dev/null || true)"; prev="$(num "$prev" 0)"
        [[ "$nts" -gt "$prev" ]] && printf '%s\n' "$nts" > "$STATE/n/$nid"
      done
  rm -f "$chunk"
  printf '%s\n' "$((off + total - partial))" > "$STATE/o/$key"
  return 0
}

# Parents worth reading: the session transcript, and every agent some other agent names as parent.
PARENTS=" "
i=0
while [[ "$i" -lt "${#IDS[@]}" ]]; do
  ml="$(cat "$STATE/m/${IDS[$i]}" 2>/dev/null || true)"
  pid="$(field "$ml" 2)"
  [[ -n "$pid" ]] && PARENTS="$PARENTS$pid "
  i=$((i+1))
done
if [[ -f "$SESSION_FILE" ]]; then
  ssize="$(wc -c < "$SESSION_FILE" | tr -d ' ')"
  scan_notices "$SESSION_FILE" "_session" "${ssize:-0}"
fi
i=0
while [[ "$i" -lt "${#IDS[@]}" ]]; do
  case "$PARENTS" in
    *" ${IDS[$i]} "*) scan_notices "$SUBDIR/agent-${IDS[$i]}.jsonl" "${IDS[$i]}" "${SZ[$i]}" ;;
  esac
  i=$((i+1))
done

# ── per-agent parse of the transcript tail, only when the file changed ──────────────────────────
parse_agent() { # <id> -> one $US-joined line on stdout
  tail -c 400000 "$SUBDIR/agent-$1.jsonl" 2>/dev/null | LC_ALL=C tr -d '\000' \
    | jq -rRn --argjson n "$REPEAT_N" --arg us "$US" '
        def ts: (.timestamp // "" | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch 0);
        def one: gsub("[\\t\\r\\n\u001f]+"; " ") | .[0:140];
        [inputs | fromjson? | select(type == "object" and (.type == "assistant" or .type == "user"))] as $e
        | ([ $e[] | . as $en | select(.type == "assistant")
             | (.message.content | if type == "array" then .[] else empty end)
             | select(type == "object" and .type == "tool_use")
             | {id: .id, name: .name, input: (.input // {}), ts: ($en | ts)} ]) as $tu
        | ([ $e[] | select(.type == "user")
             | (.message.content | if type == "array" then .[] else empty end)
             | select(type == "object" and .type == "tool_result")
             | {id: .tool_use_id, err: (.is_error == true)} ]) as $tr
        | ($e | last // null) as $last
        | (if $last == null or $last.type != "assistant" then 0
           else ($last.message.content | if type == "array" then . else [] end) as $c
             | if ([ $c[] | select(type == "object" and .type == "tool_use") ] | length) == 0
                  and ([ $c[] | select(type == "object" and .type == "text") ] | length) > 0
               then 1 else 0 end
           end) as $final
        | ([ $tu[] | select(. as $t | [ $tr[] | select(.id == $t.id) ] | length == 0) ] | last // null) as $pend
        | (if ($tu | length) >= $n then $tu[-$n:] else [] end) as $lastn
        | (if ($lastn | length) == $n
              and ($lastn | all(.name == "Bash"))
              and ($lastn | map(.input.command // "") | unique | length) == 1
              and ($lastn | all(. as $t | [ $tr[] | select(.id == $t.id and .err) ] | length > 0))
           then ($lastn[0].input.command // "") else null end) as $rep
        | [ ($final | tostring),
            ($pend.id // ""), ($pend.name // ""), (($pend.ts // 0) | tostring),
            (($pend.input.timeout // "") | tostring),
            (if $pend == null then ""
             elif $pend.name == "Bash" then ($pend.input.command // "" | one)
             elif ($pend.name == "Agent" or $pend.name == "Task") then ($pend.input.description // "" | one)
             else ($pend.input | tostring | one) end),
            (if $rep == null then "" else ($rep | @base64) end),
            (if $rep == null then "" else ($rep | one) end) ]
        | join($us)' 2>/dev/null
}

# Cache line fields: 1 mtime, 2 size, 3 final, 4 pend id, 5 pend name, 6 pend ts, 7 pend timeout,
# 8 pend desc, 9 repeat command (base64), 10 repeat command (short).
agent_line() { # <id> <mtime> <size> -> cached or fresh parse
  local id="$1" m="$2" s="$3" cached res
  cached="$(cat "$STATE/a/$id" 2>/dev/null || true)"
  if [[ -n "$cached" && "$(field "$cached" 1)" == "$m" && "$(field "$cached" 2)" == "$s" ]]; then
    printf '%s' "$cached"; return 0
  fi
  res="$(parse_agent "$id")"
  [[ -n "$res" ]] || res="0$US$US$US$US$US$US$US"
  cached="$m$US$s$US$res"
  printf '%s\n' "$cached" > "$STATE/a/$id"
  printf '%s' "$cached"
  return 0
}

LINES=()
i=0
while [[ "$i" -lt "${#IDS[@]}" ]]; do
  LINES+=("$(agent_line "${IDS[$i]}" "${MT[$i]}" "${SZ[$i]}")")
  i=$((i+1))
done

is_stopped() { # <index>
  local idx="$1" id="${IDS[$1]}" n
  [[ "$(field "${LINES[$idx]}" 3)" == "1" ]] && return 0
  n="$(cat "$STATE/n/$id" 2>/dev/null || true)"
  [[ -n "$n" && "$n" -ge "${MT[$idx]}" ]] && return 0
  return 1
}

index_of() { # <id> -> index or empty
  local k=0
  while [[ "$k" -lt "${#IDS[@]}" ]]; do
    [[ "${IDS[$k]}" == "$1" ]] && { printf '%s' "$k"; return 0; }
    k=$((k+1))
  done
  return 0
}

alert() { # <key> <message> <short name>
  printf '%s\t%s\t%s\n' "$1" "$2" "$3"
  return 0
}

i=0
while [[ "$i" -lt "${#IDS[@]}" ]]; do
  idx="$i"; i=$((i+1))
  id="${IDS[$idx]}"; mtime="${MT[$idx]}"; line="${LINES[$idx]}"
  if is_stopped "$idx"; then continue; fi

  ml="$(cat "$STATE/m/$id" 2>/dev/null || true)"
  desc="$(field "$ml" 1)"; [[ -n "$desc" ]] || desc="unnamed subagent"
  pend_id="$(field "$line" 4)"; pend_name="$(field "$line" 5)"; pend_ts="$(field "$line" 6)"
  pend_tmo="$(field "$line" 7)"; pend_desc="$(field "$line" 8)"
  rep_b64="$(field "$line" 9)"; rep_short="$(field "$line" 10)"
  ep="$(cat "$STATE/e/$id" 2>/dev/null || true)"
  fired_mtime="$(field "$ep" 1)"; fired_rep="$(field "$ep" 2)"

  # ── repeated failure ──
  if [[ -n "$rep_b64" ]]; then
    sig="$(printf '%s' "$rep_b64" | cksum | cut -d' ' -f1)"
    if [[ "$sig" != "$fired_rep" ]]; then
      fired_rep="$sig"
      printf '%s\n' "$fired_mtime$US$fired_rep" > "$STATE/e/$id"
      alert "stuck-repeat-$id-$sig" "shiploop fleet: subagent \"$desc\" ($id) keeps failing: its last $REPEAT_N tool calls were the same Bash command, each with an error ($rep_short). You can SendMessage it, TaskStop it, or leave it." "\"$desc\" ($id) repeating a failure"
    fi
  elif [[ -n "$fired_rep" ]]; then
    fired_rep=""
    printf '%s\n' "$fired_mtime$US" > "$STATE/e/$id"
  fi

  # ── silence ──
  [[ "$fired_mtime" == "$mtime" ]] && continue
  elapsed=0; limit=0; what=""
  if [[ -n "$pend_id" && "$pend_ts" =~ ^[0-9]+$ && "$pend_ts" -gt 0 ]]; then
    case "$pend_name" in
      Bash)
        tmo="$(num "$pend_tmo" "$BASH_DEFAULT_MS")"
        [[ "$tmo" -le "$BASH_MAX_MS" ]] || tmo="$BASH_MAX_MS"
        limit=$(( tmo / 1000 ))
        what="inside one Bash call ($pend_desc) past its ${limit}s timeout"
        elapsed=$(( NOW - pend_ts )) ;;
      Agent|Task)
        tuf="$STATE/t/$pend_id"
        if [[ -f "$tuf" ]]; then
          cid="$(cat "$tuf" 2>/dev/null || true)"
          cidx="$(index_of "$cid")"
          # A child with no transcript yet has only just been spawned.
          if [[ -z "$cidx" ]]; then continue; fi
          if ! is_stopped "$cidx"; then continue; fi
          limit="$SILENCE_S"
          what="waiting on a finished child ($pend_desc)"
          elapsed=$(( NOW - MT[cidx] ))
        else
          limit="$SILENCE_S"
          what="inside one $pend_name call ($pend_desc)"
          elapsed=$(( NOW - pend_ts ))
        fi ;;
      *)
        limit="$SILENCE_S"
        what="inside one $pend_name call ($pend_desc)"
        elapsed=$(( NOW - pend_ts )) ;;
    esac
    if [[ "$elapsed" -gt $(( limit + GRACE_S )) ]]; then
      printf '%s\n' "$mtime$US$fired_rep" > "$STATE/e/$id"
      alert "stuck-silent-$id-$mtime" "shiploop fleet: subagent \"$desc\" ($id) looks stuck: ${elapsed}s $what (plus ${GRACE_S}s grace). You can SendMessage it, TaskStop it, or leave it." "\"$desc\" ($id) silent"
    fi
  else
    elapsed=$(( NOW - mtime ))
    if [[ "$elapsed" -gt "$SILENCE_S" ]]; then
      printf '%s\n' "$mtime$US$fired_rep" > "$STATE/e/$id"
      alert "stuck-silent-$id-$mtime" "shiploop fleet: subagent \"$desc\" ($id) looks stuck: it has written nothing for ${elapsed}s outside any tool call. You can SendMessage it, TaskStop it, or leave it." "\"$desc\" ($id) silent"
    fi
  fi
done
exit 0
