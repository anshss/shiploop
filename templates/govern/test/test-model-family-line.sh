#!/usr/bin/env bash
# The SessionStart hook that names the session's model family (hooks/model-family-line.sh):
#   1. under SHIPLOOP_MODEL_PROFILE=glm it prints three lines: the family and its PICKER models
#      highest first, ending with the spawn-by-type instruction; each priced model's cost relative
#      to the top model with the date the prices were read (one ratio when the input, cached-input
#      and output ratios agree within 10%, all three when they do not, none for an unpriced model);
#      then the operator's /model hint. A profile with no prices prints two lines; the shipped
#      claude profile is priced too;
#   2. with no profile, an unreadable profile or a name that is no plain name it prints nothing;
#   3. the plugin wires the hook at SessionStart and serves the investigator-retry agent; a
#      scaffolded workspace copies neither and registers no hook, and the served hook prints the
#      family line there.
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
cp "$HUB/templates/govern/lib/lock.sh" "$HUB/templates/govern/lib/facts.sh" "$HUB/templates/govern/lib/tickets.sh" "$W/scripts/govern/lib/"  # common.sh sources them
for lib in flows pregate landed valjob valpending plan; do [ -f "$HUB/templates/govern/lib/$lib.sh" ] && cp "$HUB/templates/govern/lib/$lib.sh" "$W/scripts/govern/lib/"; done
cp "$HUB/templates/lib/model-profiles/"*.conf "$W/scripts/lib/model-profiles/"
run() { env -u GOVERN_MODEL_PROFILE_DIR "$@" bash "$W/scripts/model-family-line.sh"; }

out="$(run SHIPLOOP_MODEL_PROFILE=glm)"
assert_eq "$(printf '%s\n' "$out" | sed -n '1p')" \
  'Model family: glm. Models, highest first: glm-5.4[1m], glm-5.3[1m], glm-5.3-flash[1m]. Spawn by type; never pass `model`; to choose a model, name one of these.' \
  "1. the first line names the family and its PICKER models, highest first"
assert_eq "$(printf '%s\n' "$out" | sed -n '2p')" \
  'Cost relative to glm-5.4 (vendor list prices read 2026-12-15): glm-5.4 1x · glm-5.3 1x · glm-5.3-flash 0.11x.' \
  "1. the second line gives each model's cost relative to the top model, with the date read"
assert_contains "$(printf '%s\n' "$out" | sed -n '3p')" 'Switch models with `/model` and press `s` (this session only).' "1. the second line tells the operator how to switch"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "3" "1. exactly three lines"
# A priced profile whose ratios disagree prints all three; a model with no price prints no ratio.
PD="$ROOT/profiles"; mkdir -p "$PD"
cat > "$PD/mix.conf" <<'CONF'
FAMILY=mix
PICKER="m-top[1m]|m-skew|m-bare"
PRICES_READ="2026-01-02"
PRICE_m_top="10/2/40"
PRICE_m_skew="5/2/4"
CONF
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=mix GOVERN_MODEL_PROFILE_DIR="$PD" | sed -n '2p')" \
  'Cost relative to m-top (vendor list prices read 2026-01-02): m-top 1x · m-skew in 0.5x, cached 1x, out 0.1x.' \
  "1. disagreeing ratios print all three; an unpriced model prints none"
cat > "$PD/bare.conf" <<'CONF'
FAMILY=bare
PICKER="b-top|b-low"
CONF
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=bare GOVERN_MODEL_PROFILE_DIR="$PD" | wc -l | tr -d ' ')" "2" "1. a profile with no prices prints no cost line"
cl="$(run SHIPLOOP_MODEL_PROFILE=claude)"
assert_contains "$(printf '%s\n' "$cl" | sed -n '2p')" "Cost relative to claude-opus-5-5 (vendor list prices read $(grep -m1 '^PRICES_READ=' "$HUB/templates/lib/model-profiles/claude.conf" | tr -d '"' | cut -d= -f2)):" "1. the claude profile prints a cost line with the date read"
assert_contains "$(printf '%s\n' "$cl" | sed -n '2p')" "claude-sonnet-5-5 0.5x" "1. the claude cost line names sonnet"
assert_contains "$(printf '%s\n' "$cl" | sed -n '2p')" "claude-haiku-5-5 " "1. the claude cost line names haiku"
assert_contains "$(run SHIPLOOP_MODEL_PROFILE=claude)" "Models, highest first: claude-opus-5-5, claude-sonnet-5-5, claude-haiku-5-5." "1. the claude family prints its own models"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=)" "" "2. no profile: nothing is printed"
assert_eq "$(env -u SHIPLOOP_MODEL_PROFILE bash "$W/scripts/model-family-line.sh")" "" "2. profile variable unset: nothing is printed"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=nosuch)" "" "2. a profile with no file: nothing is printed"
assert_eq "$(run SHIPLOOP_MODEL_PROFILE=../etc)" "" "2. a name that is not a plain name: nothing is printed"

# ── 3. the scaffold ──
S="$ROOT/ws"; mkdir -p "$S"
scaf() { bash "$HUB/scaffold.sh" --workspace-dir "$S" --templates "$HUB/templates" --pm npm --org testorg \
  --repos "alpha::echo alpha" --merge-allowlist "" --worktree-base "$S.wt" --component "$1" --yes >"$ROOT/scaf.log" 2>&1; }
assert_contains "$(jq -r '[.hooks.SessionStart[].hooks[].command] | join("\n")' "$HUB/hooks/hooks.json")" "--hook hooks/model-family-line.sh 2>/dev/null || true" "3. the plugin wires the hook at SessionStart"
assert_contains "$(jq -r '.agents | join(",")' "$HUB/.claude-plugin/plugin.json")" "investigator-retry.md" "3. the plugin serves the investigator-retry agent"
scaf all; assert_eq "$?" "0" "3. a full scaffold exits 0"
[ ! -e "$S/scripts/model-family-line.sh" ] && [ ! -e "$S/.claude/agents/investigator-retry.md" ] && printf 'ok   - 3. the scaffold copies neither the hook nor the agent\n' || { echo "FAIL - 3. the scaffold copies neither the hook nor the agent"; ASSERT_FAILS=$((ASSERT_FAILS+1)); }
assert_eq "$(jq -r '.hooks // {} | length' "$S/.claude/settings.json")" "0" "3. the scaffolded settings.json registers no hook"
MF="$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("model-family-line"))][0]' "$HUB/hooks/hooks.json")"
assert_contains "$(cd "$S" && env -u GOVERN_WS_ROOT -u SHIPLOOP_PLUGIN_ROOT CLAUDE_PLUGIN_ROOT="$HUB" SHIPLOOP_MODEL_PROFILE=glm bash -c "$MF" </dev/null)" "Model family: glm." "3. the served hook prints the family line under the glm profile"
assert_eq "$(cd "$S" && env -u GOVERN_WS_ROOT -u SHIPLOOP_PLUGIN_ROOT -u SHIPLOOP_MODEL_PROFILE CLAUDE_PLUGIN_ROOT="$HUB" bash -c "$MF" </dev/null)" "" "3. ...and nothing without a profile"
assert_done
