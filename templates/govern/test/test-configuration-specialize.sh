#!/usr/bin/env bash
# CONFIGURATION.md's "Specialize" section, the one list of the seams a workspace extends shiploop
# through:
#   1. it exists exactly once and stays under 120 lines (read on demand, never injected);
#   2. it names each seam's keyword exactly once, so no seam is listed twice or silently dropped;
#   3. it defines the three words (kit, adapter, workspace-owned) and no bundle noun;
#   4. every templates/ path it points at exists in the hub.
# Asserts on the hub's CONFIGURATION.md, so it runs only from a hub checkout
# (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
CONF="$HUB/CONFIGURATION.md"
[ -f "$HUB/scaffold.sh" ] && [ -f "$CONF" ] || { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

SEC="$(mktemp)"; trap 'rm -f "$SEC"' EXIT
awk '/^## Specialize$/ { f = 1; print; next } f && /^## / { exit } f' "$CONF" > "$SEC"

# ── 1. once, bounded ──
assert_eq "$(grep -c '^## Specialize$' "$CONF")" "1" "1. the section exists exactly once"
lines="$(wc -l < "$SEC" | tr -d ' ')"
assert_eq "$([ "$lines" -gt 10 ] && [ "$lines" -lt 120 ] && echo ok || echo "$lines lines")" "ok" "1. it is under 120 lines"

# ── 2. each seam keyword exactly once ──
for kw in 'scripts/lib/workspace.sh' 'wsp_repo_slug' 'wsp_repo_localdir' 'wsp_repo_port' 'wsp_repo_cmd' \
          'wsp_is_merge_repo' 'wsp_is_local_first_repo' 'scripts/hooks/<name>.sh' 'wsp_pre_dispatch_gate' \
          'govern::session_marker' 'govern::hook_payload_once' 'rules-on-touch.local.sh' \
          'GOVERN_HARNESS_AGENT_TYPES' '.claude/commands' '.claude/skills' 'GOVERN_RUN_PROBE' \
          'wsp_post_merge_cmd' 'Harness as a product sub-repo'; do
  assert_eq "$(grep -oF -- "$kw" "$SEC" | wc -l | tr -d ' ')" "1" "2. names '$kw' once"
done

# ── 3. the vocabulary ──
assert_contains "$(cat "$SEC")" "A **kit** is" "3. defines kit"
assert_contains "$(cat "$SEC")" "An **adapter** is" "3. defines adapter"
assert_contains "$(cat "$SEC")" "**workspace-owned**" "3. defines workspace-owned"
assert_contains "$(cat "$SEC")" "promoting it into the hub is not a goal" "3. says promotion is not a goal"
assert_eq "$(grep -ciwE 'packs?|bundles?' "$SEC")" "0" "3. no bundle noun"

# ── 4. every pointer resolves ──
missing=""
while IFS= read -r p; do
  [ -e "$HUB/$p" ] || missing="$missing $p"
done < <(grep -oE '`(templates/[A-Za-z0-9_./-]+|scaffold\.sh)`' "$SEC" | tr -d '`' | sort -u)
assert_eq "${missing:-none}" "none" "4. every templates/ path the section names exists"

assert_done
