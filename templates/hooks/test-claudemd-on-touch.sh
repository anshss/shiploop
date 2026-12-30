#!/usr/bin/env bash
# Guard for templates/hooks/claudemd-on-touch.sh, the hook that delivers a worktree's CLAUDE.md
# files when the worktree base is outside the workspace root and Claude Code loads none of them.
#
# Both directions per behavior: it emits the chain once, top-down, and it stays quiet for a path
# Claude Code loads itself, for a file already served, and for the meta root's own copy.
#
# Self-contained: no assert.sh, no scaffolded workspace. Exit 77 = SKIP.
# Run: bash templates/hooks/test-claudemd-on-touch.sh
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$DIR/claudemd-on-touch.sh"
[ -f "$HOOK" ] || { echo "SKIP: claudemd-on-touch.sh not found beside this test"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 77; }

pass=0; fail=0
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
WS="$ROOT/ws"; BASE="$ROOT/wt"; STATE="$ROOT/state"
mkdir -p "$WS/scripts/lib" "$WS/alpha/src" "$STATE" "$BASE/t1/alpha/src" "$BASE/t1/alpha/big" "$BASE/t1/queue"
printf 'WORKTREE_BASE="%s"\n' "$BASE" > "$WS/scripts/lib/workspace.sh"
printf '# workspace root rules\n' > "$WS/CLAUDE.md"
printf '# alpha rules\n' > "$WS/alpha/CLAUDE.md"
printf '# workspace root rules (worktree copy)\n' > "$BASE/t1/CLAUDE.md"
printf '# alpha rules, worktree\n\n- alpha-marker\n' > "$BASE/t1/alpha/CLAUDE.md"
printf '# src rules, worktree\n\n- src-marker\n' > "$BASE/t1/alpha/src/CLAUDE.md"
touch "$BASE/t1/alpha/src/main.go" "$BASE/t1/queue/tickets.md" "$BASE/t1/alpha/big/x.go" "$WS/alpha/src/main.go"

# run <session> <tool> <path> [project-dir] -> additionalContext, or ""
run() {
  python3 -c '
import json, sys
sid, tool, fp = sys.argv[1:4]
key = "notebook_path" if tool == "NotebookEdit" else "file_path"
print(json.dumps({"tool_name": tool, "session_id": sid, "tool_input": {key: fp}}))
' "$1" "$2" "$3" \
  | GOVERN_WS_ROOT="$WS" CLAUDE_PROJECT_DIR="${4:-$WS}" GOVERN_RULES_STATE_DIR="$STATE" bash "$HOOK" 2>/dev/null \
  | python3 -c 'import sys,json
try: d=json.load(sys.stdin)
except Exception: print(""); raise SystemExit
print(d.get("hookSpecificOutput",{}).get("additionalContext",""))' 2>/dev/null
}
ok()  { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
check_has()  { if has "$2" "$3"; then ok "$1"; else bad "$1 (missing: $3; got: ${2:0:80})"; fi; }
check_lacks() { if has "$2" "$3"; then bad "$1 (found: $3)"; else ok "$1"; fi; }
check_silent() { [ -z "$2" ] && ok "$1" || bad "$1 (expected silence, got: ${2:0:80})"; }

echo "a Read under a worktree outside the root emits the chain top-down"
out="$(run s1 Read "$BASE/t1/alpha/src/main.go")"
check_has "the repo CLAUDE.md is emitted with the worktree header" "$out" "Contents of $BASE/t1/alpha/CLAUDE.md (worktree copy; Claude Code does not load this path itself):"
check_has "the directory CLAUDE.md is emitted" "$out" "src-marker"
a="${out%%alpha-marker*}"; b="${out%%src-marker*}"
[ "${#a}" -lt "${#b}" ] && ok "the repo file comes before the directory file" || bad "order is not top-down"
check_lacks "the meta-root copy is never emitted" "$out" "worktree copy)"$'\n\n'"# workspace root rules"
check_lacks "and its text is absent" "$out" "workspace root rules (worktree copy)"

echo "once per session"
check_silent "a second Read in the same directory is silent" "$(run s1 Read "$BASE/t1/alpha/src/main.go")"
check_silent "a Write beside it is silent" "$(run s1 Write "$BASE/t1/alpha/src/new.go")"
out="$(run s1 Edit "$BASE/t1/alpha/other.go")"
check_silent "a file one level up whose chain was already served is silent" "$out"

echo "a changed file is emitted again"
printf '# alpha rules, worktree\n\n- alpha-marker\n- alpha-changed\n' > "$BASE/t1/alpha/CLAUDE.md"
out="$(run s1 Read "$BASE/t1/alpha/src/main.go")"
check_has "the changed repo CLAUDE.md re-emits" "$out" "alpha-changed"
check_lacks "the unchanged directory CLAUDE.md does not" "$out" "src-marker"

echo "a new session is served again"
out="$(run s2 NotebookEdit "$BASE/t1/alpha/src/main.go")"
check_has "a new session id emits the chain (notebook_path too)" "$out" "alpha-changed"

echo "paths Claude Code loads itself, and paths outside any worktree, stay silent"
check_silent "a file under CLAUDE_PROJECT_DIR is silent" "$(run s3 Read "$WS/alpha/src/main.go")"
check_silent "a worktree launched session (project dir is the worktree) is silent" "$(run s4 Read "$BASE/t1/alpha/src/main.go" "$BASE/t1")"
check_silent "a worktree file with no CLAUDE.md above it but the meta root is silent" "$(run s5 Read "$BASE/t1/queue/tickets.md")"
check_silent "a file elsewhere is silent" "$(run s6 Read "/etc/hosts")"
check_silent "a relative path is silent" "$(run s7 Read "alpha/src/main.go")"
out="$(printf 'not json' | GOVERN_WS_ROOT="$WS" CLAUDE_PROJECT_DIR="$WS" GOVERN_RULES_STATE_DIR="$STATE" bash "$HOOK" 2>&1)"; rc=$?
[ "$rc" = "0" ] && [ -z "$out" ] && ok "garbage on stdin exits 0, silent" || bad "garbage on stdin (rc=$rc, out=${out:0:60})"

echo "once per agent, and again for the session after a compaction"
# as <agent_id> <transcript> [env...]: one Read in session ag -> additionalContext, or ""
as() {
  local aid="$1" tp="$2"; shift 2
  python3 -c '
import json, sys
d = {"tool_name": "Read", "session_id": "ag", "transcript_path": sys.argv[2], "tool_input": {"file_path": sys.argv[3]}}
if sys.argv[1]: d["agent_id"] = sys.argv[1]
print(json.dumps(d))' "$aid" "$tp" "$BASE/t1/alpha/src/main.go" \
  | env GOVERN_WS_ROOT="$WS" CLAUDE_PROJECT_DIR="$WS" GOVERN_RULES_STATE_DIR="$STATE" "$@" bash "$HOOK" 2>/dev/null
}
rearm() { printf '{"hook_event_name":"SessionStart","source":"compact","session_id":"ag"}' | env GOVERN_RULES_STATE_DIR="$STATE" "$@" bash "$DIR/rules-rearm.sh"; }
check_has "the session gets the chain" "$(as "" /p/ag.jsonl)" "src-marker"
check_has "a first subagent gets it too" "$(as a1 /p/ag.jsonl)" "src-marker"
check_has "a second subagent, named by its transcript, gets it too" "$(as "" /p/ag/subagents/agent-a2.jsonl)" "src-marker"
check_silent "each only once" "$(as "" /p/ag.jsonl)$(as a1 /p/ag.jsonl)$(as a2 /p/ag.jsonl)"
rearm
check_has "after a compaction the session gets it again" "$(as "" /p/ag.jsonl)" "src-marker"
check_silent "a subagent does not" "$(as a1 /p/ag.jsonl)"

echo "where the stamps go"
mkdir -p "$ROOT/cmd" "$ROOT/tmp"
check_has "GOVERN_CMD_STATE_DIR from outside is used" "$(as "" /p/ag.jsonl GOVERN_CMD_STATE_DIR="$ROOT/cmd")" "src-marker"
[ -n "$(ls -A "$ROOT/cmd")" ] && ok "its stamps are there" || bad "GOVERN_CMD_STATE_DIR was overwritten"
check_has "with neither set the chain arrives" "$(as "" /p/ag.jsonl GOVERN_RULES_STATE_DIR= TMPDIR="$ROOT/tmp")" "src-marker"
[ "$(ls -A "$ROOT/tmp")" = "shiploop-ag" ] && ok "and is stamped inside the session's state dir" || bad "stamps misplaced: $(ls -A "$ROOT/tmp" | tr '\n' ' ')"

echo "size limits"
python3 -c 'print("# big rules\n\n- big-marker\n" + "x" * 9600)' > "$BASE/t1/alpha/big/CLAUDE.md"
out="$(run s8 Read "$BASE/t1/alpha/big/x.go")"
check_has "a 9,600-char file is emitted as a path line" "$out" "Read this file before editing under $BASE/t1/alpha/big: it holds that directory's rules."
check_lacks "and its text is not inlined" "$out" "big-marker"
check_has "the smaller file above it is still inlined" "$out" "alpha-changed"
mkdir -p "$BASE/t2/alpha/a/b"
python3 -c 'print("# one\n" + "y" * 6000)' > "$BASE/t2/alpha/CLAUDE.md"
python3 -c 'print("# two\n" + "z" * 6000)' > "$BASE/t2/alpha/a/CLAUDE.md"
python3 -c 'print("# three\n- three-marker")' > "$BASE/t2/alpha/a/b/CLAUDE.md"
touch "$BASE/t2/alpha/a/b/f.go"
out="$(run s9 Read "$BASE/t2/alpha/a/b/f.go")"
[ "${#out}" -lt 10000 ] && ok "the total emitted per call stays under 10,000 chars (${#out})" || bad "total is ${#out} chars"
check_has "the first file is inlined" "$out" "yyyyyyyyyy"
check_has "the file that would not fit becomes a path line" "$out" "Read this file before editing under $BASE/t2/alpha/a:"
check_lacks "its text is not inlined" "$out" "zzzzzzzzzz"
check_has "a later small file still arrives" "$out" "three-marker"

echo
echo "$pass passed, $fail failed"
[ "$fail" = "0" ]
