#!/usr/bin/env bash
# worker-retry.md is generated from worker.md (tools/gen-worker-retry.sh): its body is worker.md's,
# byte for byte, and only name, description and model differ. A hand edit to either file, or a
# worker.md change without regenerating, fails here. HUB-CONTEXT test: needs tools/ and templates/.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/tools/gen-worker-retry.sh" ] && [ -d "$HUB/templates/.claude/agents" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

rc=0; out="$(bash "$HUB/tools/gen-worker-retry.sh" --check 2>&1)" || rc=$?
assert_eq "$rc" "0" "worker-retry.md matches what the generator writes from worker.md"
assert_eq "$out" "" "...with no diff output"

# Negative control: a drifted copy is caught.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/tools" "$T/templates/.claude/agents"
cp "$HUB/tools/gen-worker-retry.sh" "$T/tools/"
cp "$HUB/templates/.claude/agents/worker.md" "$T/templates/.claude/agents/"
{ cat "$HUB/templates/.claude/agents/worker-retry.md"; echo "drift"; } > "$T/templates/.claude/agents/worker-retry.md"
rc=0; bash "$T/tools/gen-worker-retry.sh" --check >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "1" "a hand-edited worker-retry.md fails the check"
assert_done
