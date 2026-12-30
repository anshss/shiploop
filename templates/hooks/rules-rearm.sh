#!/usr/bin/env bash
# SessionStart(compact) hook: let the rules arrive again after a compaction.
#
# rules-on-touch.sh and claudemd-on-touch.sh deliver each rule once per agent and stamp it. A
# compaction replaces the session's context, and the delivered text goes with it, while the stamps
# would keep both hooks silent for the rest of the session. This removes the session's own stamps
# (agent `main`), so the next touch delivers again. A subagent's stamps stay: its context was not the
# one compacted.
#
# No component switch: claudemd-on-touch.sh runs in every install, also where rules-on-touch.sh is
# off. Prints nothing; always exits 0.
set -u

payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# lib/session-state.sh sits beside hooks/ in the plugin, in the lib/ next to this file in a
# workspace's scripts/.
_rr_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/session-state.sh
. "$_rr_dir/../lib/session-state.sh" 2>/dev/null || . "$_rr_dir/lib/session-state.sh" 2>/dev/null || exit 0

session_id="$(printf '%s' "$payload" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if d.get("source") == "compact":
    print(d.get("session_id") or "nosession")
' 2>/dev/null)"
[ -n "$session_id" ] || exit 0
session_id="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9._-' '_')"

for dir in "${GOVERN_CMD_STATE_DIR:-}" "${GOVERN_RULES_STATE_DIR:-}" "$(session_state_dir "$session_id")"; do
  [ -n "$dir" ] || continue
  rm -f "$dir/shiploop-rules-on-touch-$session_id@main@"* \
        "$dir/shiploop-claudemd-on-touch-$session_id@main@"* 2>/dev/null || true
done
exit 0
