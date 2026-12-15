#!/usr/bin/env bash
# gen-worker-retry.sh: write templates/.claude/agents/worker-retry.md from worker.md.
#
# The retry agent is the same worker on the family's top model, so its file is worker.md with only
# the frontmatter's name, description and model replaced. Hub-only maintenance tool. Edit worker.md,
# then run this and commit both files; --check prints a diff and exits 1 when worker-retry.md is not
# what the generator would write (test-worker-retry-generated.sh runs it).
#
# Usage:  bash tools/gen-worker-retry.sh [--check]
set -euo pipefail
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$HUB/templates/.claude/agents/worker.md"
DST="$HUB/templates/.claude/agents/worker-retry.md"
[[ -f "$SRC" ]] || { echo "gen-worker-retry: $SRC not found" >&2; exit 1; }

RETRY_DESCRIPTION='Retry ONE ticket that a `worker` already attempted and that failed or parked, after its report was read and the proposal corrected: the same job on the family'"'"'s top model. Never a first attempt; a first attempt is always `worker`.'

render() {
  awk -v desc="$RETRY_DESCRIPTION" '
    NR == 1 && $0 == "---" { fm = 1; print; next }
    fm == 1 && $0 == "---" { fm = 2; print; next }
    fm == 1 && /^name:/ { print "name: worker-retry"; next }
    fm == 1 && /^description:/ { print "description: " desc; next }
    fm == 1 && /^model:/ { print "model: opus"; next }
    { print }
  ' "$SRC"
}

if [[ "${1:-}" == "--check" ]]; then
  [[ -f "$DST" ]] || { echo "gen-worker-retry: $DST is missing; run bash tools/gen-worker-retry.sh" >&2; exit 1; }
  if ! diff <(render) "$DST" >&2; then
    echo "gen-worker-retry: worker-retry.md has drifted from worker.md; run bash tools/gen-worker-retry.sh" >&2
    exit 1
  fi
  exit 0
fi
render > "$DST"
