#!/usr/bin/env bash
# worker-retry.md and investigator-retry.md are generated from worker.md and investigator.md
# (tools/gen-retry-agents.sh): the body is the base's byte for byte, and only name, description and
# model differ. A hand edit to either side, or a base change without regenerating, fails here.
# HUB-CONTEXT test: needs tools/ and templates/.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/tools/gen-retry-agents.sh" ] && [ -d "$HUB/templates/.claude/agents" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

rc=0; out="$(bash "$HUB/tools/gen-retry-agents.sh" --check 2>&1)" || rc=$?
assert_eq "$rc" "0" "both retry agents match what the generator writes from their bases"
assert_eq "$out" "" "...with no diff output"

# Negative control: drift in either retry file, or a base edited without regenerating, is caught.
for base in worker investigator; do
  for side in retry base; do
    T="$(mktemp -d)"
    mkdir -p "$T/tools" "$T/templates/.claude/agents"
    cp "$HUB/tools/gen-retry-agents.sh" "$T/tools/"
    cp "$HUB"/templates/.claude/agents/{worker,worker-retry,investigator,investigator-retry}.md "$T/templates/.claude/agents/"
    if [ "$side" = retry ]; then echo drift >> "$T/templates/.claude/agents/$base-retry.md"
    else echo drift >> "$T/templates/.claude/agents/$base.md"; fi
    rc=0; bash "$T/tools/gen-retry-agents.sh" --check >/dev/null 2>&1 || rc=$?
    assert_eq "$rc" "1" "drift in $base ($side side) fails the check"
    rm -rf "$T"
  done
done
assert_done
