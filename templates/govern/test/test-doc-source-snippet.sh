#!/usr/bin/env bash
# The CONFIGURATION.md snippet a workspace script uses to source a plugin library works in a
# workspace whose workspace.sh carries none of the helper functions: the library sees the
# workspace as its root and the workspace-lib helpers are loaded. The snippet is read out of the
# doc, so the doc and this test cannot drift.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
DOC="$HUB/CONFIGURATION.md"
[[ -f "$DOC" && -f "$HUB/templates/lib/hub-resolve.sh" ]] || { echo "SKIP: not a hub checkout"; exit 77; }

SNIP="$(awk '/To source a plugin library:/ { f = 1; next } f && /^```bash/ { g = 1; next } g && /^```/ { exit } g { print }' "$DOC")"
assert_contains "$SNIP" "shiploop_resolve" "1. the documented snippet was found in CONFIGURATION.md"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts/lib" "$T/queue"
cp "$HUB/templates/lib/hub-resolve.sh" "$T/scripts/lib/hub-resolve.sh"
printf '#!/usr/bin/env bash\nMETA_NAME=snip\nROOT_PM=npm\nREPOS=(alpha)\n' > "$T/scripts/lib/workspace.sh"
printf '#!/usr/bin/env bash\nROOT="%s"\n%s\nprintf "ws=%%s\\n" "$WS_ROOT"\ndeclare -F wsp_is_merge_repo >/dev/null && echo helper=defined\n' "$T" "$SNIP" > "$T/use.sh"
out="$(env -u GOVERN_WS_ROOT SHIPLOOP_PLUGIN_ROOT="$HUB" bash "$T/use.sh" 2>&1)"
assert_contains "$out" "ws=$T" "2. the library's WS_ROOT is the workspace"
assert_contains "$out" "helper=defined" "3. wsp_is_merge_repo is defined"
assert_not_contains "$out" "No such file" "4. nothing is missing"
assert_not_contains "$out" "command not found" "5. no helper is missing"

assert_done
