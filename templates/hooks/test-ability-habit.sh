#!/usr/bin/env bash
# The ability habit's hook (ability-habit.sh): one suggestion per session when a command or an edit
# repeats, read from the tool call's structured input.
#
# Contract:
#   1. The same Bash command run SHIPLOOP_ABILITY_REPEAT times (default 3) adds one [ABILITY] note
#      as PostToolUse additionalContext, on the run that reaches the count, never before.
#   2. One note per session: a second repeat in the same session says nothing; a new session can.
#   3. An entry point (`npm run x`, `bash scripts/x.sh`, `./x`), plain git porcelain, and a command
#      under three words are never counted.
#   4. The same file edited SHIPLOOP_ABILITY_EDITS times (default 6) adds the scoped-rule note;
#      markdown and the workspace's knowledge files are never counted.
#   5. Silent inside a subagent (agent_id in the payload) and with SHIPLOOP_ABILITY_HABIT=0.
#   6. SessionStart speaks once when the workspace's .git/shiploop-first-session marker exists,
#      removing it; without the marker it is silent.
#
# Self-contained: no assert.sh. Exit 77 = SKIP (python3 missing, or the hook not beside this test).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$DIR/ability-habit.sh"
[ -f "$HOOK" ] || { echo "SKIP: ability-habit.sh not found beside this test"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 77; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }
check_contains() { case "$1" in *"$2"*) ok "$3" ;; *) bad "$3 (got: ${1:0:200})" ;; esac; }
check_empty()    { [ -z "$1" ] && ok "$2" || bad "$2 (got: ${1:0:200})"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"
unset SHIPLOOP_ABILITY_HABIT SHIPLOOP_ABILITY_REPEAT SHIPLOOP_ABILITY_EDITS GOVERN_RUN

bashcall() { # <session> <command> [agent_id]
  python3 -c '
import json, sys
d = {"hook_event_name": "PostToolUse", "session_id": sys.argv[1], "tool_name": "Bash",
     "tool_input": {"command": sys.argv[2]}, "transcript_path": "/tmp/x/" + sys.argv[1] + ".jsonl"}
if sys.argv[3]: d["agent_id"] = sys.argv[3]
print(json.dumps(d))' "$1" "$2" "${3:-}" 2>/dev/null | bash "$HOOK" 2>/dev/null
}
editcall() { # <session> <file>
  python3 -c '
import json, sys
print(json.dumps({"hook_event_name": "PostToolUse", "session_id": sys.argv[1], "tool_name": "Edit",
                  "tool_input": {"file_path": sys.argv[2], "old_string": "a", "new_string": "b"}}))' "$1" "$2" \
    | bash "$HOOK" 2>/dev/null
}

CMD='curl -s localhost:3000/health | jq .status'
# 1.
o1="$(bashcall s1 "$CMD")"; o2="$(bashcall s1 "$CMD")"
check_empty "$o1$o2" "1. the first two runs of a command say nothing"
o3="$(bashcall s1 "$CMD")"
check_contains "$o3" '"hookEventName": "PostToolUse"' "1. the third run adds PostToolUse context"
check_contains "$o3" "[ABILITY] This command has run 3 times this session" "1. the note names the repeat count"
check_contains "$o3" "jq .status" "1. the note quotes the command"
# whitespace-normalized: the same command with extra spaces counts as the same
o="$(bashcall s1b 'ls   -la  /var/log | wc -l')"; o="$o$(bashcall s1b 'ls -la /var/log | wc -l')"; o3b="$(bashcall s1b 'ls -la  /var/log  | wc -l')"
check_contains "$o3b" "[ABILITY]" "1. whitespace differences do not hide a repeat"

# 2.
o4="$(bashcall s1 "$CMD")"; o5="$(bashcall s1 'git log --oneline | wc -l')"; o5="$o5$(bashcall s1 'git log --oneline | wc -l')$(bashcall s1 'git log --oneline | wc -l')"
check_empty "$o4$o5" "2. one note per session: later repeats in the same session are silent"
o6="$(bashcall s2 "$CMD")$(bashcall s2 "$CMD")$(bashcall s2 "$CMD")"
check_contains "$o6" "[ABILITY]" "2. a new session can get its own note"

# 3.
for c in 'npm run build -- --watch' 'bash scripts/deploy.sh prod now' './bin/release patch now' 'git status --short --branch' 'ls -la' \
         'cd /repo/app && git status --short' 'cd app && npm run build -- --watch'; do
  o="$(bashcall "s3-$c" "$c")$(bashcall "s3-$c" "$c")$(bashcall "s3-$c" "$c")$(bashcall "s3-$c" "$c")"
  check_empty "$o" "3. not counted: $c"
done
o=""; for i in 1 2 3; do o="$o$(bashcall s3cd 'cd app && curl -s localhost:3000/health')"; done
check_contains "$o" "[ABILITY]" "3. a real command behind a cd is still counted"

# 4.
o=""; for i in 1 2 3 4 5; do o="$o$(editcall s4 /repo/src/app.ts)"; done
check_empty "$o" "4. five edits of one file say nothing"
o="$(editcall s4 /repo/src/app.ts)"
check_contains "$o" "app.ts has been edited 6 times" "4. the sixth edit of the same file adds the scoped-rule note"
check_contains "$o" ".claude/rules/" "4. the note points at a scoped rule"
o=""; for i in 1 2 3 4 5 6 7; do o="$o$(editcall s4b /repo/CLAUDE.md)$(editcall s4b /repo/docs/guide.md)"; done
check_empty "$o" "4. markdown and CLAUDE.md edits are never counted"
o=""; for i in 1 2 3; do o="$o$(SHIPLOOP_ABILITY_EDITS=2 editcall s4c /repo/src/x.go)"; done
check_contains "$o" "x.go has been edited 2 times" "4. SHIPLOOP_ABILITY_EDITS sets the edit count"

# 5.
o="$(bashcall s5 "$CMD" agent-1)$(bashcall s5 "$CMD" agent-1)$(bashcall s5 "$CMD" agent-1)"
check_empty "$o" "5. silent inside a subagent"
o="$(SHIPLOOP_ABILITY_HABIT=0 bashcall s6 "$CMD")$(SHIPLOOP_ABILITY_HABIT=0 bashcall s6 "$CMD")$(SHIPLOOP_ABILITY_HABIT=0 bashcall s6 "$CMD")"
check_empty "$o" "5. silent with SHIPLOOP_ABILITY_HABIT=0"

# 6.
WS="$T/ws"; mkdir -p "$WS/.git"
ss() { printf '{"hook_event_name":"SessionStart","session_id":"%s","source":"startup"}' "$1" | GOVERN_WS_ROOT="$WS" bash "$HOOK" 2>/dev/null; }
check_empty "$(ss a)" "6. no marker: SessionStart is silent"
: > "$WS/.git/shiploop-first-session"
o="$(ss b)"
check_contains "$o" "[ABILITY] First session with shiploop" "6. the marker makes the first session start speak"
case "$o" in *CLAUDE.md*) bad "6. the line names no CLAUDE.md section" ;; *) ok "6. the line names no CLAUDE.md section" ;; esac
[ ! -f "$WS/.git/shiploop-first-session" ] && ok "6. the marker is removed once spoken" || bad "6. the marker is removed once spoken"
check_empty "$(ss c)" "6. the next session start is silent"

echo
echo "ability-habit: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
