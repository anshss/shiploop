#!/usr/bin/env bash
# The workspace hooks registry: a file in scripts/hooks/ that declares itself in its header gets one
# entry in .claude/settings.json from scaffold.sh's settings-merge, and the runner
# (lib/hub-resolve.sh --hook scripts/hooks/<name>.sh) switches it by its declared component and runs
# the workspace's file.
#   1. two declared hooks get two entries, each the CLAUDE_PROJECT_DIR command (no absolute path),
#      with the declared matcher and timeout; a file with no known event is not registered and named;
#      a hand-written entry is untouched; a registry entry whose file is gone is removed;
#   2. a second merge changes nothing;
#   3. the runner: a hook whose component is off exits before running (its side effect is absent),
#      by a workspace.sh literal, by the environment, and by a table switch; a hook with no
#      component runs with the payload on stdin and GOVERN_WS_ROOT set; a missing file is silent;
#   4. a header's matcher change moves the entry, a deleted file's entry leaves, the hand-written
#      entry still stands;
#   5. a fresh --component settings --yes registers the declared hooks too.
# Asserts on the hub's scaffold.sh and runner, so it runs only from a hub checkout
# (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/lib/hub-resolve.sh" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
W="$ROOT/ws"
S="$W/.claude/settings.json"
PREFIX='bash "${CLAUDE_PROJECT_DIR}/scripts/lib/hub-resolve.sh" --hook scripts/hooks/'
scaf() { # <component> [--yes]
  bash "$HUB/scaffold.sh" --workspace-dir "$W" --templates "$HUB/templates" \
    --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "" \
    --worktree-base "$W.wt" --component "$1" ${2:-} >"$ROOT/scaf.log" 2>&1
}
# fire <event> <name>: run the registered command for scripts/hooks/<name>.sh the way Claude Code
# does, through a shell with CLAUDE_PROJECT_DIR set, from the workspace.
fire() {
  local cmd
  cmd="$(jq -r --arg e "$1" --arg c "$PREFIX$2" '.hooks[$e][]?.hooks[]? | select(.command == $c) | .command' "$S" | sed -n 1p)"
  [ -n "$cmd" ] || { echo "no entry for $2 under $1"; return 9; }
  ( cd "$W" && printf '{"session_id":"s1","hook_event_name":"%s"}' "$1" \
      | env -u SHIPLOOP_PROFILE_RESOLVED -u SHIPLOOP_PROFILE_SET -u GOVERN_WS_ROOT \
          CLAUDE_PROJECT_DIR="$W" SHIPLOOP_PLUGIN_ROOT="$HUB" "${@:3}" bash -c "$cmd" )
}

mkdir -p "$W/.claude" "$W/scripts/hooks" "$W/scripts/lib"
cp "$HUB/templates/lib/hub-resolve.sh" "$W/scripts/lib/hub-resolve.sh"
printf 'META_NAME=registry\nexport TENANT_SWITCH=0\n' > "$W/scripts/lib/workspace.sh"
jq -n --arg hand "bash $W/scripts/hand-guard.sh" --arg gone "${PREFIX}gone.sh" '
  { env: { MY_OWN: "keep" },
    hooks: {
      Stop: [ { matcher: "*", hooks: [ { type: "command", command: $hand, timeout: 20 } ] } ],
      PreToolUse: [ { matcher: "Bash", hooks: [ { type: "command", command: $gone } ] } ] } }' > "$S"
cat > "$W/scripts/hooks/prompt-note.sh" <<'EOF'
#!/usr/bin/env bash
# event: UserPromptSubmit
# timeout: 5
# what: records the payload it was handed
cat > "$GOVERN_WS_ROOT/prompt-note.payload"
EOF
cat > "$W/scripts/hooks/agent-gate.sh" <<'EOF'
#!/usr/bin/env bash

# event: PreToolUse
# matcher: Agent|Task
# component: TENANT_SWITCH
# what: leaves a marker when it runs
: > "$GOVERN_WS_ROOT/agent-gate.ran"
EOF
cat > "$W/scripts/hooks/learn-side.sh" <<'EOF'
#!/usr/bin/env bash
# event: SessionStart
# component: SHIPLOOP_LEARNINGS
# what: leaves a marker when it runs
: > "$GOVERN_WS_ROOT/learn-side.ran"
EOF
printf '#!/usr/bin/env bash\n# event: OnFullMoon\n# what: not a hook event\necho x\n' > "$W/scripts/hooks/bad-event.sh"
hand_before="$(jq -c '.hooks.Stop' "$S")"

# ── 1. first merge ──
scaf settings-merge; assert_eq "$?" "0" "1. settings-merge exits 0"
assert_eq "$(jq -r --arg p "$PREFIX" '[.hooks[][].hooks[] | select(.command | startswith($p))] | length' "$S")" "3" \
  "1. three declared hooks, three registry entries"
assert_eq "$(jq -r --arg c "${PREFIX}prompt-note.sh" '.hooks.UserPromptSubmit[] | select(.hooks[0].command == $c) | [(.matcher // "none"), .hooks[0].timeout] | join(",")' "$S")" \
  "none,5" "1. the UserPromptSubmit entry carries no matcher and the declared timeout"
assert_eq "$(jq -r --arg c "${PREFIX}agent-gate.sh" '.hooks.PreToolUse[] | select(.hooks[0].command == $c) | [.matcher, (.hooks[0].timeout // "none")] | join(",")' "$S")" \
  "Agent|Task,none" "1. the PreToolUse entry carries the declared matcher and no timeout"
assert_eq "$(jq -r '[.hooks[][].hooks[].command | select(test("^bash /"))] | length' "$S")" "1" \
  "1. no registry entry names an absolute path (only the hand-written one does)"
assert_eq "$(jq -c '.hooks.Stop' "$S")" "$hand_before" "1. the hand-written entry is untouched"
assert_not_contains "$(cat "$S")" "gone.sh" "1. the entry whose file is gone is removed"
assert_not_contains "$(cat "$S")" "OnFullMoon" "1. an unknown event is never written"
assert_not_contains "$(cat "$S")" "bad-event.sh" "1. a file with no known event is not registered"
assert_contains "$(cat "$ROOT/scaf.log")" "scripts/hooks/bad-event.sh: not registered" "1. and the merge names it"
assert_eq "$(jq -r '.env.MY_OWN' "$S")" "keep" "1. an operator env key survives"

# ── 2. idempotent ──
before="$(cat "$S")"
scaf settings-merge
assert_eq "$(cat "$S")" "$before" "2. a second merge changes nothing"

# ── 3. the runner ──
rm -f "$W/agent-gate.ran"
fire PreToolUse agent-gate.sh; assert_eq "$?" "0" "3. a switched-off hook exits 0"
assert_eq "$([ -e "$W/agent-gate.ran" ] && echo ran || echo absent)" "absent" \
  "3. a component off by a workspace.sh literal exits before the hook runs"
fire PreToolUse agent-gate.sh TENANT_SWITCH=1
assert_eq "$([ -e "$W/agent-gate.ran" ] && echo ran || echo absent)" "ran" "3. the environment turns it back on"
rm -f "$W/agent-gate.ran"
printf 'META_NAME=registry\nexport TENANT_SWITCH=1\n' > "$W/scripts/lib/workspace.sh"
fire PreToolUse agent-gate.sh TENANT_SWITCH=0
assert_eq "$([ -e "$W/agent-gate.ran" ] && echo ran || echo absent)" "absent" "3. the environment's off beats workspace.sh's on"
fire PreToolUse agent-gate.sh
assert_eq "$([ -e "$W/agent-gate.ran" ] && echo ran || echo absent)" "ran" "3. workspace.sh's on runs it"
fire SessionStart learn-side.sh SHIPLOOP_LEARNINGS=0
assert_eq "$([ -e "$W/learn-side.ran" ] && echo ran || echo absent)" "absent" "3. a table switch that is off keeps its hook from running"
fire SessionStart learn-side.sh
assert_eq "$([ -e "$W/learn-side.ran" ] && echo ran || echo absent)" "ran" "3. and on, it runs"
fire UserPromptSubmit prompt-note.sh; assert_eq "$?" "0" "3. a hook with no component exits 0"
assert_contains "$(cat "$W/prompt-note.payload" 2>/dev/null)" '"session_id":"s1"' \
  "3. it runs with the payload on stdin and GOVERN_WS_ROOT set"
out="$( cd "$W" && echo '{}' | CLAUDE_PROJECT_DIR="$W" SHIPLOOP_PLUGIN_ROOT="$HUB" \
  bash scripts/lib/hub-resolve.sh --hook scripts/hooks/not-there.sh 2>&1 )"; rc=$?
assert_eq "$rc:$out" "0:" "3. a missing workspace hook is silent"
out="$( cd "$W" && echo '{}' | CLAUDE_PROJECT_DIR="$W" SHIPLOOP_PLUGIN_ROOT="$HUB" \
  bash scripts/lib/hub-resolve.sh --hook scripts/hooks/../lib/workspace.sh 2>&1 )"; rc=$?
assert_eq "$rc:$out" "0:" "3. a path leaving scripts/hooks/ is never run"

# ── 3b. a workspace hook that crashes is logged ──
printf '#!/usr/bin/env bash\n# event: UserPromptSubmit\necho boom >&2\nexit 5\n' > "$W/scripts/hooks/crash.sh"
( cd "$W" && echo '{}' | CLAUDE_PROJECT_DIR="$W" SHIPLOOP_PLUGIN_ROOT="$HUB" \
  bash scripts/lib/hub-resolve.sh --hook scripts/hooks/crash.sh >/dev/null 2>&1 ); rc=$?
assert_eq "$rc" "5" "3b. its exit code passes through"
assert_eq "$(cut -f2-4 "$W/governor/hook-errors.log" 2>/dev/null)" "scripts/hooks/crash.sh	5	boom" "3b. and it writes one line"
rm -f "$W/scripts/hooks/crash.sh" "$W/governor/hook-errors.log"

# ── 4. header changes and deletion ──
sed 's/^# matcher: Agent|Task$/# matcher: Agent/' "$W/scripts/hooks/agent-gate.sh" > "$ROOT/ag" && mv "$ROOT/ag" "$W/scripts/hooks/agent-gate.sh"
rm -f "$W/scripts/hooks/prompt-note.sh"
scaf settings-merge; assert_eq "$?" "0" "4. the merge after the changes exits 0"
assert_eq "$(jq -r --arg c "${PREFIX}agent-gate.sh" '[.hooks.PreToolUse[] | select(any(.hooks[]; .command == $c)) | .matcher] | join(",")' "$S")" \
  "Agent" "4. a changed matcher moves the entry (one entry, the new matcher)"
assert_not_contains "$(cat "$S")" "prompt-note.sh" "4. a deleted file's entry is removed"
assert_eq "$(jq -r '.hooks.UserPromptSubmit // "absent"' "$S")" "absent" "4. an event left empty by the registry is dropped"
assert_eq "$(jq -c '.hooks.Stop' "$S")" "$hand_before" "4. the hand-written entry still stands"

# ── 5. a fresh settings file registers them too ──
scaf settings --yes; assert_eq "$?" "0" "5. a fresh --component settings --yes exits 0"
assert_eq "$(jq -r --arg p "$PREFIX" '[.hooks[][].hooks[] | select(.command | startswith($p))] | length' "$S")" "2" \
  "5. the fresh file carries the two declared hooks"

assert_done
