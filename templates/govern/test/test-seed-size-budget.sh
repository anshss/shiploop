#!/usr/bin/env bash
# Guard: scaffold seeds CLAUDE.md and CLAUDE-APPENDIX.md in full, and lesson-route refuses a lesson that
# would push either past SHIPLOOP_CLAUDEMD_MAX_CHARS (default 14000). A seed that ships near the budget
# leaves a new workspace no room for its own lessons, so each seed must stay under the default budget
# minus a fixed headroom. Hub-context test.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -d "$HUB/templates/seed" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

BUDGET=14000
HEADROOM=2000
LIMIT=$((BUDGET - HEADROOM))

for seed in CLAUDE.md CLAUDE-APPENDIX.md; do
  size="$(wc -c < "$HUB/templates/seed/$seed" | tr -d '[:space:]')"
  if [ "$size" -le "$LIMIT" ]; then ok=yes; else ok=no; fi
  assert_eq "$ok" "yes" "seed $seed is $size bytes, limit $LIMIT (budget $BUDGET minus $HEADROOM headroom)"
done

assert_done
