#!/usr/bin/env bash
# The SessionStart hook that names the session's model family (hooks/model-family-line.sh):
#   1. under SHIPLOOP_MODEL_PROFILE=glm it prints two lines: the family and its PICKER models
#      highest first, ending with the spawn-by-type instruction, then the operator's /model hint;
#   2. with no profile, an unreadable profile or a name that is no plain name it prints nothing;
#   3. a scaffolded workspace installs the hook, wires it at SessionStart, and installs the
#      investigator-retry agent definition.
# Asserts on the hub's templates and scaffold.sh, so it runs only from a hub checkout
# (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
HOOK="$HUB/templates/hooks/model-family-line.sh"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HOOK" ] || { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

# ── 1 and 2: the hook, in a fake scaffolded root ──
W="$ROOT/fake"; mkdir -p "$W/scripts/govern/lib" "$W/scripts/lib/model-profiles"
mk_ws_stub "$W"
cp "$HOOK" "$W/scripts/model-family-line.sh"
cp "$HUB/templates/govern/lib/common.sh" "$W/scripts/govern/lib/common.sh"
for lib in flows pregate landed valjob valpending plan; do [ -f "$HUB/templates/govern/lib/$lib.sh" ] && cp "$HUB/templates/govern/lib/$lib.sh" "$W/scripts/govern/lib/"; done
cp "$HUB/templates/lib/model-profiles/"*.conf "$W/scripts/lib/model-profiles/"
run() { env -u GOVERN_MODEL_PROFILE_DIR "$@" bash "$W/scripts/model-family-line.sh"; }

out="$(run SHIPLOOP_MODEL_PROFILE=glm)"
assert_eq "$(printf '%s\n' "$out" | sed -n '1p')" \
  'Model family: glm. Models, highest first: glm-5.4[1m], glm-5.3[1m], glm-5.3-flash[1m]. Spawn by type; never pass `model`; to choose a model, name one of these.' \
  "1. the first line names the family and its PICKER models, highest first"
assert_contains "$(printf '%s\n' "$out" | sed -n '2p')" 'Switch models with `/model` and press `s` (this session only).' "1. the second line tells the operator how to switch"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "2" "1. exactly two lines"
assert_contains "$(run SHIPLOOP_MODEL_PROFILE=claude)" "Models, highest first: claude-opus-5-5, claude-sonnet-5-5, claude-haiku-5-5." "1. the claude family prints its own models"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=)" "" "2. no profile: nothing is printed"
assert_eq "$(env -u SHIPLOOP_MODEL_PROFILE bash "$W/scripts/model-family-line.sh")" "" "2. profile variable unset: nothing is printed"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=nosuch)" "" "2. a profile with no file: nothing is printed"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=../etc)" "" "2. a name that is not a plain name: nothing is printed"

# ── 3. the scaffold ──
S="$ROOT/ws"; mkdir -p "$S"
scaf() { bash "$HUB/scaffold.sh" --workspace-dir "$S" --templates "$HUB/templates" --pm npm --org testorg \
  --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$S.wt" --component "$1" --yes >"$ROOT/scaf.log" 2>&1; }
scaf core-scripts; assert_eq "$?" "0" "3. --component core-scripts exits 0"
[ -f "$S/scripts/model-family-line.sh" ] && printf 'ok   - 3. the hook is installed to scripts/\n' || { echo "FAIL - 3. the hook is installed to scripts/"; ASSERT_FAILS=$((ASSERT_FAILS+1)); }
scaf agents; assert_eq "$?" "0" "3. --component agents exits 0"
[ -f "$S/.claude/agents/investigator-retry.md" ] && printf 'ok   - 3. investigator-retry.md is installed\n' || { echo "FAIL - 3. investigator-retry.md is installed"; ASSERT_FAILS=$((ASSERT_FAILS+1)); }
scaf settings; assert_eq "$?" "0" "3. --component settings exits 0"
assert_contains "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("\n")' "$S/.claude/settings.json")" "bash $S/scripts/model-family-line.sh 2>/dev/null || true" "3. the hook is wired at SessionStart"
W2="$ROOT/ws2"; mkdir -p "$W2/.claude"
printf '{ "hooks": { "SessionStart": [ { "matcher": "*", "hooks": [ { "type": "command", "command": "bash %s/scripts/session-snapshot.sh 2>/dev/null || true", "timeout": 15 } ] } ] } }\n' "$W2" > "$W2/.claude/settings.json"
bash "$HUB/scaffold.sh" --workspace-dir "$W2" --templates "$HUB/templates" --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$W2.wt" --component settings-merge >"$ROOT/scaf2.log" 2>&1
assert_eq "$?" "0" "3. settings-merge exits 0"
assert_contains "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("\n")' "$W2/.claude/settings.json")" "model-family-line.sh" "3. settings-merge wires the hook into an existing file"
if [ -f "$S/scripts/govern/lib/common.sh" ] || scaf govern; then
  mkdir -p "$S/scripts/lib/model-profiles"; cp "$HUB/templates/lib/model-profiles/"*.conf "$S/scripts/lib/model-profiles/"
  assert_contains "$(env -u GOVERN_WS_ROOT SHIPLOOP_MODEL_PROFILE=glm bash "$S/scripts/model-family-line.sh")" "Model family: glm." "3. the installed hook prints the family line under the glm profile"
  assert_eq "$(env -u GOVERN_WS_ROOT -u SHIPLOOP_MODEL_PROFILE bash "$S/scripts/model-family-line.sh")" "" "3. ...and nothing without a profile"
fi
assert_done
