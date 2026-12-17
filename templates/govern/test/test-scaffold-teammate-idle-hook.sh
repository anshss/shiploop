#!/usr/bin/env bash
# Regression for interactive-lane idle supervision actually being WIRED, not just reachable by
# agent-progress-guard.sh's own tests. The hook handles a `TeammateIdle` event, and a branch with no
# registration for that event is dead code in production even while it is green in CI.
#
# The plugin registers every shiploop hook (hooks/hooks.json); a workspace's settings.json registers
# none. Contract:
#   1. hooks.json carries a TeammateIdle entry running agent-progress-guard.sh through the resolver,
#      the same script SubagentStop runs.
#   2. TeammateIdle keeps the script's stderr and exit status (exit 2 with the reason on stderr is
#      what keeps a teammate working), so its command carries no `2>/dev/null || true` wrapper;
#      SubagentStop's does.
#   3. A fresh scaffold's settings.json registers neither event, so nothing fires twice.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/hooks/hooks.json" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
HJ="$HUB/hooks/hooks.json"

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

# ── 1. the plugin wires TeammateIdle alongside SubagentStop ────────────────────────────────────
teammate_cmd="$(jq -r '.hooks.TeammateIdle[0].hooks[0].command // ""' "$HJ")"
subagent_cmd="$(jq -r '[.hooks.SubagentStop[].hooks[].command | select(test("agent-progress-guard"))][0] // ""' "$HJ")"
assert_contains "$teammate_cmd" "--hook hooks/agent-progress-guard.sh" "1. TeammateIdle runs agent-progress-guard.sh through the resolver"
assert_contains "$subagent_cmd" "--hook hooks/agent-progress-guard.sh" "1. SubagentStop runs the same script"

# ── 2. TeammateIdle passes stderr and exit 2 through; SubagentStop is wrapped ──────────────────
assert_not_contains "$teammate_cmd" "2>/dev/null" "2. TeammateIdle keeps the guard's stderr"
assert_not_contains "$teammate_cmd" "|| true" "2. TeammateIdle keeps the guard's exit status"
assert_contains "$subagent_cmd" "2>/dev/null || true" "2. SubagentStop's entry is wrapped"

# ── 3. a fresh scaffold registers neither event ────────────────────────────────────────────────
W1="$ROOT/ws1"; mkdir -p "$W1"
bash "$HUB/scaffold.sh" --workspace-dir "$W1" --pm npm --org testorg --repos "alpha::echo alpha" \
  --merge-allowlist "" --worktree-base "$W1.wt" --component settings --yes >"$ROOT/scaf.log" 2>&1
assert_eq "$?" "0" "3. fresh --component settings exits 0"
assert_eq "$(jq -r '.hooks.TeammateIdle // .hooks.SubagentStop // "none"' "$W1/.claude/settings.json")" "none" \
  "3. a fresh settings.json registers neither TeammateIdle nor SubagentStop"

assert_done
