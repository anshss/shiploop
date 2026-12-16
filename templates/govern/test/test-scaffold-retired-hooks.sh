#!/usr/bin/env bash
# A settings.json that still wires a retired hook script (the wall-clock guard and its resume
# credit) loses those entries on settings-merge, even when an edited copy of the script is still on
# disk; every other entry, including an operator's own hook sharing a stanza, survives.
#   1. both retired entries are removed and the stanzas and events that held only them go too.
#   2. an unrelated hook in the same stanza stays, and the missing harness hooks are still added.
#   3. a second merge changes nothing.
# Asserts on the hub's scaffold.sh, so it runs only from a hub checkout (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -d "$HUB/templates" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
W="$ROOT/ws"; mkdir -p "$W/.claude" "$W/scripts"
printf '#!/usr/bin/env bash\n# locally edited copy\nexit 0\n' > "$W/scripts/agent-watchdog-guard.sh"
cat > "$W/.claude/settings.json" <<EOF
{ "hooks": {
  "PreToolUse": [ { "matcher": "*", "hooks": [
    { "type": "command", "command": "bash $W/scripts/agent-watchdog-guard.sh 2>/dev/null || true", "timeout": 10 },
    { "type": "command", "command": "bash $W/scripts/my-own-hook.sh", "timeout": 5 }
  ] } ],
  "SessionStart": [ { "matcher": "*", "hooks": [
    { "type": "command", "command": "bash $W/scripts/session-snapshot.sh 2>/dev/null || true", "timeout": 15 }
  ] } ],
  "PostToolUse": [ { "matcher": "SendMessage", "hooks": [
    { "type": "command", "command": "bash $W/scripts/agent-resume-credit.sh 2>/dev/null || true", "timeout": 10 }
  ] } ] } }
EOF
scaf() {
  bash "$HUB/scaffold.sh" --workspace-dir "$W" --templates "$HUB/templates" \
    --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "" \
    --worktree-base "$W.wt" --component settings-merge >"$ROOT/scaf.log" 2>&1
}
S="$W/.claude/settings.json"
scaf; assert_eq "$?" "0" "settings-merge exits 0"
cmds="$(jq -r '[.hooks[][]?.hooks[]?.command] | join("\n")' "$S")"
assert_not_contains "$cmds" "agent-watchdog-guard.sh" "1. the watchdog entry is removed from an existing settings.json"
assert_not_contains "$cmds" "agent-resume-credit.sh" "1. the resume credit entry is removed"
assert_not_contains "$cmds" "session-snapshot.sh" "1. the retired session snapshot entry is removed"
assert_eq "$(jq -r '[.hooks.PostToolUse[]? | select(.matcher == "SendMessage")] | length' "$S")" "0" \
  "1. the stanza that held only the retired entry is gone"
assert_contains "$cmds" "my-own-hook.sh" "2. an operator's own hook in the same stanza stays"
assert_contains "$cmds" "advisor-steer-guard.sh" "2. the current harness hooks are still added"
before="$(cat "$S")"
scaf
assert_eq "$(cat "$S")" "$before" "3. a second merge changes nothing"
assert_done
