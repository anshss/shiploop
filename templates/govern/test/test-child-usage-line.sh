#!/usr/bin/env bash
# The advisor's per-child usage line (hooks/child-usage-line.sh):
#   1. a completed foreground Agent response yields one line with type, model, turns and the whole
#      run's token totals summed from the child's transcript;
#   2. an async_launched response yields the launch-model line;
#   3. a UserPromptSubmit prompt carrying a background child's task notification yields that child's
#      line, and a prompt without one (or naming a task with no child transcript) yields nothing;
#   4. GOVERN_CHILD_USAGE_LINE=0 yields nothing in all three;
#   5. a fresh scaffold and a settings merge on an existing workspace each wire the PostToolUse
#      Agent entry and the UserPromptSubmit entry exactly once.
# Asserts on the hub's templates and scaffold.sh, so it runs only from a hub checkout
# (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
HOOK="$HUB/templates/hooks/child-usage-line.sh"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HOOK" ] || { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

W="$ROOT/fake"; mkdir -p "$W/scripts/govern/lib"
mk_ws_stub "$W"
cp "$HOOK" "$W/scripts/child-usage-line.sh"
cp "$HUB/templates/govern/lib/common.sh" "$W/scripts/govern/lib/common.sh"
cp "$HUB/templates/govern/lib/lock.sh" "$HUB/templates/govern/lib/facts.sh" "$HUB/templates/govern/lib/tickets.sh" "$W/scripts/govern/lib/"  # common.sh sources them
for lib in flows pregate landed valjob valpending plan; do [ -f "$HUB/templates/govern/lib/$lib.sh" ] && cp "$HUB/templates/govern/lib/$lib.sh" "$W/scripts/govern/lib/"; done

# A parent transcript path with a child transcript beside it. Two responses (ids m1, m2); m1 is
# written as two lines sharing one message id, the first carrying zeros.
SESSION="$ROOT/proj/sess1"; mkdir -p "$SESSION/subagents"
PARENT="$ROOT/proj/sess1.jsonl"; : > "$PARENT"
CHILD="$SESSION/subagents/agent-abc123.jsonl"
{
  echo '{"type":"assistant","timestamp":"2026-12-15T10:00:00.000Z","message":{"id":"m1","model":"claude-sonnet-5-5","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
  echo '{"type":"assistant","timestamp":"2026-12-15T10:00:01.000Z","message":{"id":"m1","model":"claude-sonnet-5-5","usage":{"input_tokens":1200,"output_tokens":50,"cache_read_input_tokens":0,"cache_creation_input_tokens":3000}}}'
  echo '{"type":"assistant","timestamp":"2026-12-15T10:00:05.000Z","message":{"id":"m2","model":"claude-sonnet-5-5","usage":{"input_tokens":10,"output_tokens":400,"cache_read_input_tokens":4200,"cache_creation_input_tokens":100}}}'
} > "$CHILD"
printf '{"agentType":"investigator"}' > "$SESSION/subagents/agent-abc123.meta.json"
WANT='Child usage: investigator on claude-sonnet-5-5, 2 turns, whole run tokens: input 1,210, cache read 4,200, cache write 3,100, output 450.'

run() { printf '%s' "$1" | env -u GOVERN_WS_ROOT "${@:2}" bash "$W/scripts/child-usage-line.sh"; }
ctx() { jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null; }

post_done="$(jq -nc --arg tp "$PARENT" '{hook_event_name:"PostToolUse",tool_name:"Agent",transcript_path:$tp,tool_input:{subagent_type:"investigator"},tool_response:{status:"completed",agentId:"abc123",resolvedModel:"claude-sonnet-5-5"}}')"
post_async="$(jq -nc --arg tp "$PARENT" '{hook_event_name:"PostToolUse",tool_name:"Agent",transcript_path:$tp,tool_input:{subagent_type:"worker"},tool_response:{status:"async_launched",agentId:"abc123",resolvedModel:"claude-opus-5-5"}}')"
mkprompt() { jq -nc --arg tp "$PARENT" --arg p "$1" '{hook_event_name:"UserPromptSubmit",transcript_path:$tp,prompt:$p}'; }
notif="$(printf '<task-notification>\n<task-id>abc123</task-id>\n<tool-use-id>toolu_x</tool-use-id>\n<status>completed</status>\n<summary>Agent done</summary>\n</task-notification>')"

# 1
out="$(run "$post_done" GOVERN_CHILD_USAGE_LINE=1)"
assert_eq "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" "PostToolUse" "1. the output names the PostToolUse event"
assert_eq "$(printf '%s' "$out" | ctx)" "$WANT" "1. a completed foreground child yields one line: type, model, turns, whole-run tokens"
# 2
assert_eq "$(run "$post_async" GOVERN_CHILD_USAGE_LINE=1 | ctx)" "Child usage: worker launched in the background on claude-opus-5-5." "2. async_launched yields the launch-model line"
# 3
out="$(run "$(mkprompt "$notif")" GOVERN_CHILD_USAGE_LINE=1)"
assert_eq "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" "UserPromptSubmit" "3. the output names the UserPromptSubmit event"
assert_eq "$(printf '%s' "$out" | ctx)" "$WANT" "3. a background child's task notification yields that child's line (type from its meta file)"
assert_eq "$(run "$(mkprompt "just a normal prompt")" GOVERN_CHILD_USAGE_LINE=1)" "" "3. a prompt without a notification yields nothing"
other="$(printf '<task-notification>\n<task-id>bq9zzzz</task-id>\n<status>completed</status>\n</task-notification>')"
assert_eq "$(run "$(mkprompt "$other")" GOVERN_CHILD_USAGE_LINE=1)" "" "3. a task id with no child transcript yields nothing"
# 4
assert_eq "$(run "$post_done" GOVERN_CHILD_USAGE_LINE=0)" "" "4. kill switch: completed child yields nothing"
assert_eq "$(run "$post_async" GOVERN_CHILD_USAGE_LINE=0)" "" "4. kill switch: async launch yields nothing"
assert_eq "$(run "$(mkprompt "$notif")" GOVERN_CHILD_USAGE_LINE=0)" "" "4. kill switch: notification yields nothing"
assert_eq "$(run "" GOVERN_CHILD_USAGE_LINE=1)" "" "3. an empty payload yields nothing"

# 5. the scaffold
count_cmds() { jq -r --arg ev "$1" --arg m "$2" '[.hooks[$ev][]? | select(.matcher == $m) | .hooks[].command | select(contains("child-usage-line.sh"))] | length' "$3"; }
S="$ROOT/ws"; mkdir -p "$S"
bash "$HUB/scaffold.sh" --workspace-dir "$S" --templates "$HUB/templates" --pm npm --org testorg \
  --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$S.wt" --component core-scripts --yes >"$ROOT/scaf.log" 2>&1
[ -f "$S/scripts/child-usage-line.sh" ] && printf 'ok   - 5. the hook is installed to scripts/\n' || { echo "FAIL - 5. the hook is installed to scripts/"; ASSERT_FAILS=$((ASSERT_FAILS+1)); }
bash "$HUB/scaffold.sh" --workspace-dir "$S" --templates "$HUB/templates" --pm npm --org testorg \
  --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$S.wt" --component settings --yes >"$ROOT/scaf.log" 2>&1
assert_eq "$(count_cmds PostToolUse Agent "$S/.claude/settings.json")" "1" "5. fresh scaffold: PostToolUse Agent entry wired once"
assert_eq "$(count_cmds UserPromptSubmit '*' "$S/.claude/settings.json")" "1" "5. fresh scaffold: UserPromptSubmit entry wired once"

W2="$ROOT/ws2"; mkdir -p "$W2/.claude"
printf '{ "hooks": { "SessionStart": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "bash %s/scripts/session-reconcile.sh 2>/dev/null || true", "timeout": 15 } ] } ] } }\n' "$W2" > "$W2/.claude/settings.json"
for _ in 1 2; do
  bash "$HUB/scaffold.sh" --workspace-dir "$W2" --templates "$HUB/templates" --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$W2.wt" --component settings-merge >"$ROOT/scaf2.log" 2>&1
done
assert_eq "$(count_cmds PostToolUse Agent "$W2/.claude/settings.json")" "1" "5. settings-merge (run twice): PostToolUse Agent entry wired once"
assert_eq "$(count_cmds UserPromptSubmit '*' "$W2/.claude/settings.json")" "1" "5. settings-merge (run twice): UserPromptSubmit entry wired once"
assert_done
