#!/usr/bin/env bash
# The stuck-worker alerts: tools/worker-alerts.sh (the one implementation of the checks) and the way
# tools/fleet-monitor.sh relays its lines. Everything is synthetic: a throwaway CLAUDE_CONFIG_DIR,
# session id, workspace marker and subagent transcripts, with small thresholds.
#
# HUB-CONTEXT TEST (the monitor ships with the plugin; see tools/hub-context-tests.txt).
#
# The check, run directly:
#   1. silent inside a Bash call past its timeout plus grace -> one line naming the subagent, the
#      command and the options the advisor has
#   2. inside the call's timeout -> nothing (an explicit timeout, and the default-timeout fallback)
#   3. silent outside a call -> one line
#   4. stopped by its own final message -> nothing
#   5. stopped by a <task-notification> in the session transcript -> nothing; written after the
#      stop, a later write of the subagent makes it watched again
#   6. a nested child stopped by a notification in its parent agent's transcript -> nothing
#   7. a parent waiting on a running child -> nothing for the parent
#   8. a hung foreground subagent -> one line, for the child
#   9. five identical failing Bash calls -> one line; identical calls that succeed -> nothing;
#      an edit between failing runs -> nothing
#  10. a second pass -> no duplicate; new activity re-arms a silent episode; a different command
#      re-arms a repeat episode
#  11. no session id, no workspace marker, GOVERN_WORKER_ALERTS=0 -> nothing
# Through the monitor:
#  12. the line reaches stdout once across polls, and the three silent conditions above print
#      nothing through the monitor
#  13. more alerts in one poll than the rate limit -> the excess is one line naming each subagent,
#      printed in that same poll
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/tools/fleet-monitor.sh" ] && [ -f "$HUB/tools/worker-alerts.sh" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
MON="$HUB/tools/fleet-monitor.sh"
CHK="$HUB/tools/worker-alerts.sh"

T="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
WS="$T/ws"; mkdir -p "$WS/scripts/lib" "$WS/governor"; : > "$WS/scripts/lib/workspace.sh"
NOWS="$T/nows"; mkdir -p "$NOWS"
CFG="$T/cfg"; SID="sess-1"
SESS="$CFG/projects/-ws/$SID"; SUB="$SESS/subagents"
mkdir -p "$SUB"
NOW="$(date +%s)"

iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
settime() { # <file> <epoch>
  touch -d "@$2" "$1" 2>/dev/null || touch -t "$(date -r "$2" +%Y%m%d%H%M.%S)" "$1"
}

# ── transcript builders (one JSON object per line, appended to $F) ──────────────────────────────
tool_use() { # <id> <name> <input-json> <epoch>
  printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' \
    "$(iso "$4")" "$1" "$2" "$3" >> "$F"
}
tool_result() { # <id> <is_error true|false> <epoch>
  printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"x"}]}}\n' \
    "$(iso "$3")" "$1" "$2" >> "$F"
}
final_text() { # <epoch>
  printf '{"type":"assistant","timestamp":"%s","message":{"role":"assistant","content":[{"type":"text","text":"done"}]}}\n' "$(iso "$1")" >> "$F"
}
notice() { # <file> <agent id> <epoch>  (a <task-notification> landing in a parent transcript)
  printf '{"type":"user","timestamp":"%s","message":{"role":"user","content":"<task-notification>\\n<task-id>%s</task-id>\\n<status>completed</status>\\n</task-notification>"}}\n' \
    "$(iso "$3")" "$2" >> "$1"
}
new_agent() { # <id> <description> [parent id] [spawning tool_use id] -> sets F, creates meta + empty transcript
  F="$SUB/agent-$1.jsonl"; : > "$F"
  jq -cn --arg d "$2" --arg p "${3:-}" --arg t "${4:-}" \
    '{agentType:"worker", description:$d} + (if $p != "" then {parentAgentId:$p} else {} end) + (if $t != "" then {toolUseId:$t} else {} end)' \
    > "$SUB/agent-$1.meta.json"
}
reset_fixture() { rm -rf "$SUB" "$SESS.jsonl"; mkdir -p "$SUB"; : > "$SESS.jsonl"; }

# check [env assignments...] -> the check's stdout; a fresh state dir unless STATE is set
check() {
  local st="${STATE:-$(mktemp -d "$T/st.XXXXXX")}"
  ( cd "${CHK_CWD:-$WS}" && env CLAUDE_CONFIG_DIR="$CFG" CLAUDE_CODE_SESSION_ID="$SID" \
      GOVERN_WORKER_SILENCE_S=60 GOVERN_WORKER_SILENCE_GRACE_S=30 GOVERN_WORKER_REPEAT_N=5 \
      BASH_DEFAULT_TIMEOUT_MS=60000 BASH_MAX_TIMEOUT_MS=600000 GOVERN_WORKER_ALERTS=1 \
      GOVERN_WORKER_ALERTS_STATE="$st" "$@" bash "$CHK" </dev/null 2>&1 )
}
lines() { printf '%s' "$1" | grep -c . | tr -d ' '; }

# ── 1. silent inside a Bash call past timeout + grace ───────────────────────────────────────────
reset_fixture
new_agent a1 "Fix the retry ladder"
tool_use t1 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-200))
settime "$F" $((NOW-200))
out="$(check)"
assert_eq "$(lines "$out")" "1" "1. a call past its timeout plus grace is one line"
assert_contains "$out" "Fix the retry ladder" "1. the line names the subagent by description"
assert_contains "$out" "(a1)" "1. ...and by id"
assert_contains "$out" "npm run slow-suite" "1. ...and the command it is inside"
assert_contains "$out" "SendMessage" "1. ...and says the advisor can SendMessage"
assert_contains "$out" "TaskStop" "1. ...or TaskStop"
assert_contains "$out" "leave it" "1. ...or leave it"

# ── 2. inside the timeout -> nothing ────────────────────────────────────────────────────────────
reset_fixture
new_agent a2 "Inside its timeout"
tool_use t1 Bash '{"command":"sleep 100","timeout":300000}' $((NOW-200))
settime "$F" $((NOW-200))
assert_eq "$(check)" "" "2. a call still inside its own (long) timeout is never an alert"
reset_fixture
new_agent a2b "Default timeout"
tool_use t1 Bash '{"command":"sleep 100"}' $((NOW-50))
settime "$F" $((NOW-50))
assert_eq "$(check)" "" "2. a call with no timeout inside the default plus grace is never an alert"
reset_fixture
new_agent a2c "Default timeout past"
tool_use t1 Bash '{"command":"sleep 100"}' $((NOW-200))
settime "$F" $((NOW-200))
assert_eq "$(lines "$(check)")" "1" "2. ...and past BASH_DEFAULT_TIMEOUT_MS plus grace it is one line"
assert_eq "$(lines "$(check BASH_DEFAULT_TIMEOUT_MS=500000)")" "0" "2. ...measured against the configured default"

# ── 3. silent outside a call ────────────────────────────────────────────────────────────────────
reset_fixture
new_agent a3 "Gone quiet"
tool_use t1 Bash '{"command":"ls"}' $((NOW-300)); tool_result t1 false $((NOW-299))
settime "$F" $((NOW-200))
out="$(check)"
assert_eq "$(lines "$out")" "1" "3. nothing written for the silence limit, outside any call, is one line"
assert_contains "$out" "Gone quiet" "3. ...naming the subagent"
reset_fixture
new_agent a3b "Recently active"
tool_use t1 Bash '{"command":"ls"}' $((NOW-20)); tool_result t1 false $((NOW-19))
settime "$F" $((NOW-19))
assert_eq "$(check)" "" "3. a subagent that wrote recently is not silent"

# ── 4. stopped by its own final message ─────────────────────────────────────────────────────────
reset_fixture
new_agent a4 "Finished"
tool_use t1 Bash '{"command":"ls"}' $((NOW-900)); tool_result t1 false $((NOW-899)); final_text $((NOW-890))
settime "$F" $((NOW-890))
assert_eq "$(check)" "" "4. a subagent whose last entry is a final assistant message is stopped"

# ── 5. stopped by a notification in the session transcript ──────────────────────────────────────
reset_fixture
new_agent a5 "Killed by restart"
tool_use t1 Bash '{"command":"npm test","timeout":60000}' $((NOW-500))
settime "$F" $((NOW-500))
notice "$SESS.jsonl" a5 $((NOW-400))
assert_eq "$(check)" "" "5. a notification newer than the subagent's last write stops it"
STATE="$(mktemp -d "$T/st.XXXXXX")"
assert_eq "$(check)" "" "5. (first pass) stopped"
tool_use t2 Bash '{"command":"npm test again","timeout":60000}' $((NOW-300)); settime "$F" $((NOW-300))
assert_eq "$(lines "$(check)")" "1" "5. a later write by the subagent makes it watched again"
unset STATE

# ── 6. nested child stopped by a notification in its parent agent's transcript ──────────────────
reset_fixture
new_agent p6 "Parent six"
tool_use tp1 Agent '{"description":"Child six"}' $((NOW-20)); tool_result tp1 false $((NOW-19))
tool_use tp2 Bash '{"command":"ls"}' $((NOW-10)); tool_result tp2 false $((NOW-9))
settime "$F" $((NOW-9))
PF="$F"
new_agent c6 "Child six" p6 tp1
tool_use tc1 Bash '{"command":"npm test","timeout":60000}' $((NOW-500)); settime "$F" $((NOW-500))
notice "$PF" c6 $((NOW-300))
settime "$PF" $((NOW-9))
assert_eq "$(check)" "" "6. a nested child stopped by a notification in its parent agent's transcript is not alerted"

# ── 7. a parent waiting on a running child -> nothing for the parent ────────────────────────────
reset_fixture
new_agent p7 "Parent seven"
tool_use tp1 Agent '{"description":"Child seven"}' $((NOW-900)); settime "$F" $((NOW-900))
new_agent c7 "Child seven" p7 tp1
tool_use tc1 Bash '{"command":"ls"}' $((NOW-5)); tool_result tc1 false $((NOW-4)); settime "$F" $((NOW-4))
assert_eq "$(check)" "" "7. a parent waiting on an active child raises nothing, and the active child is fine"

# ── 8. a hung foreground subagent -> one line, for the child ────────────────────────────────────
reset_fixture
new_agent p8 "Parent eight"
tool_use tp1 Agent '{"description":"Child eight"}' $((NOW-900)); settime "$F" $((NOW-900))
new_agent c8 "Child eight" p8 tp1
tool_use tc1 Bash '{"command":"ls"}' $((NOW-400)); tool_result tc1 false $((NOW-399)); settime "$F" $((NOW-399))
out="$(check)"
assert_eq "$(lines "$out")" "1" "8. a hung child under a waiting parent is exactly one line"
assert_contains "$out" "Child eight" "8. ...and it is the child that is named"
assert_not_contains "$out" "Parent eight" "8. ...never the parent"

# ── 9. repeated failure ─────────────────────────────────────────────────────────────────────────
reset_fixture
new_agent a9 "Retrying forever"
for k in 1 2 3 4 5; do tool_use r$k Bash '{"command":"make test"}' $((NOW-50+k)); tool_result r$k true $((NOW-50+k)); done
settime "$F" $((NOW-45))
out="$(check)"
assert_eq "$(lines "$out")" "1" "9. five identical failing Bash calls are one line"
assert_contains "$out" "make test" "9. ...naming the command"
reset_fixture
new_agent a9b "Succeeding"
for k in 1 2 3 4 5; do tool_use r$k Bash '{"command":"make test"}' $((NOW-50+k)); tool_result r$k false $((NOW-50+k)); done
settime "$F" $((NOW-45))
assert_eq "$(check)" "" "9. five identical calls that succeed are nothing"
reset_fixture
new_agent a9c "Edit between"
tool_use r1 Bash '{"command":"make test"}' $((NOW-50)); tool_result r1 true $((NOW-50))
tool_use r2 Bash '{"command":"make test"}' $((NOW-49)); tool_result r2 true $((NOW-49))
tool_use e1 Edit '{"file_path":"/x","old_string":"a","new_string":"b"}' $((NOW-48)); tool_result e1 false $((NOW-48))
tool_use r3 Bash '{"command":"make test"}' $((NOW-47)); tool_result r3 true $((NOW-47))
tool_use r4 Bash '{"command":"make test"}' $((NOW-46)); tool_result r4 true $((NOW-46))
tool_use r5 Bash '{"command":"make test"}' $((NOW-45)); tool_result r5 true $((NOW-45))
settime "$F" $((NOW-45))
assert_eq "$(check)" "" "9. an edit among the last calls is an edit-then-rerun cycle, not a repeat"

# ── 10. episodes ────────────────────────────────────────────────────────────────────────────────
reset_fixture
new_agent a10 "Episode"
tool_use t1 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-200)); settime "$F" $((NOW-200))
STATE="$(mktemp -d "$T/st.XXXXXX")"
assert_eq "$(lines "$(check)")" "1" "10. first pass alerts"
assert_eq "$(check)" "" "10. a second pass over the same silence prints no duplicate"
tool_result t1 true $((NOW-150)); tool_use t2 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-120)); settime "$F" $((NOW-120))
assert_eq "$(lines "$(check)")" "1" "10. new activity re-arms the silent episode"
unset STATE
reset_fixture
new_agent a10b "Repeat episode"
for k in 1 2 3 4 5; do tool_use r$k Bash '{"command":"make test"}' $((NOW-50+k)); tool_result r$k true $((NOW-50+k)); done
settime "$F" $((NOW-45))
STATE="$(mktemp -d "$T/st.XXXXXX")"
assert_eq "$(lines "$(check)")" "1" "10. repeat: first pass alerts"
assert_eq "$(check)" "" "10. repeat: a second pass prints no duplicate"
tool_use r6 Bash '{"command":"make lint"}' $((NOW-40)); tool_result r6 true $((NOW-40)); settime "$F" $((NOW-40))
assert_eq "$(check)" "" "10. repeat: a different command ends the episode"
for k in 7 8 9 10 11; do tool_use r$k Bash '{"command":"make lint"}' $((NOW-30+k)); tool_result r$k true $((NOW-30+k)); done
settime "$F" $((NOW-19))
assert_eq "$(lines "$(check)")" "1" "10. repeat: the new command repeating is a new episode"
unset STATE

# ── 11. the silent conditions ───────────────────────────────────────────────────────────────────
reset_fixture
new_agent a11 "Would alert"
tool_use t1 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-200)); settime "$F" $((NOW-200))
assert_eq "$(lines "$(check)")" "1" "11. (control) the fixture does alert"
assert_eq "$(check CLAUDE_CODE_SESSION_ID=)" "" "11. no session id -> nothing"
assert_eq "$(check CLAUDE_CODE_SESSION_ID=other-session)" "" "11. a session folder that does not exist -> nothing"
assert_eq "$(CHK_CWD="$NOWS" check)" "" "11. no scripts/lib/workspace.sh at or above the directory -> nothing"
assert_eq "$(check GOVERN_WORKER_ALERTS=0)" "" "11. GOVERN_WORKER_ALERTS=0 -> nothing"
assert_eq "$(CHK_CWD="$WS/governor" check | grep -c . | tr -d ' ')" "1" "11. a subdirectory of the workspace still counts"

# ── 12. through the monitor ─────────────────────────────────────────────────────────────────────
run_mon() { # <log> <cwd> [env assignments...] ; leaves the pid in MPID
  local log="$1" cwd="$2"; shift 2
  ( cd "$cwd" && exec env -u CLAUDE_PROJECT_DIR \
      CLAUDE_CONFIG_DIR="$CFG" CLAUDE_CODE_SESSION_ID="$SID" \
      GOVERN_MONITOR_POLL_S=1 GOVERN_MONITOR_DEDUPE_S=120 GOVERN_MONITOR_MAX_PER_MIN=6 \
      GOVERN_WORKER_SILENCE_S=60 GOVERN_WORKER_SILENCE_GRACE_S=30 \
      BASH_DEFAULT_TIMEOUT_MS=60000 GOVERN_WORKER_ALERTS=1 "$@" \
      bash "$MON" </dev/null >"$log" 2>&1 ) & MPID=$!
  bg_reap "$MPID"
}
reset_fixture
new_agent m1 "Monitor visible"
tool_use t1 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-200)); settime "$F" $((NOW-200))
run_mon "$T/mon1.log" "$WS"
sleep 3
out="$(cat "$T/mon1.log")"
assert_contains "$out" "Monitor visible" "12. the monitor prints the stuck-worker line"
assert_eq "$(grep -c 'Monitor visible' "$T/mon1.log" | tr -d ' ')" "1" "12. the line appears once across several polls"
kill "$MPID" 2>/dev/null; wait "$MPID" 2>/dev/null

run_mon "$T/mon2.log" "$WS" CLAUDE_CODE_SESSION_ID=
sleep 2
out="$(cat "$T/mon2.log")"
assert_not_contains "$out" "Monitor visible" "12. no session id: no alert from the monitor"
kill "$MPID" 2>/dev/null; wait "$MPID" 2>/dev/null

run_mon "$T/mon3.log" "$NOWS"
sleep 3
assert_eq "$(wc -c < "$T/mon3.log" | tr -d ' ')" "0" "12. no workspace marker: the monitor prints nothing"
kill "$MPID" 2>/dev/null; wait "$MPID" 2>/dev/null

run_mon "$T/mon4.log" "$WS" GOVERN_WORKER_ALERTS=0
sleep 3
assert_not_contains "$(cat "$T/mon4.log")" "Monitor visible" "12. GOVERN_WORKER_ALERTS=0: the monitor raises no alert"
kill "$MPID" 2>/dev/null; wait "$MPID" 2>/dev/null

# ── 13. past the rate limit every alert is still delivered ──────────────────────────────────────
reset_fixture
for n in 1 2 3 4; do
  new_agent "o$n" "Overflow $n"
  tool_use t1 Bash '{"command":"npm run slow-suite","timeout":60000}' $((NOW-200)); settime "$F" $((NOW-200))
done
run_mon "$T/mon5.log" "$WS" GOVERN_MONITOR_MAX_PER_MIN=1
sleep 4
out="$(cat "$T/mon5.log")"
kill "$MPID" 2>/dev/null; wait "$MPID" 2>/dev/null
assert_eq "$(lines "$out")" "2" "13. four alerts at a limit of one are one alert line and one joined line"
for n in 1 2 3 4; do
  assert_contains "$out" "\"Overflow $n\" (o$n)" "13. subagent o$n is named"
done
assert_contains "$out" "3 more stuck-subagent alert(s)" "13. the joined line counts the other three"

assert_done
