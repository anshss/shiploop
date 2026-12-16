#!/usr/bin/env bash
# gen-retry-agents.sh: write the retry agent definitions from their bases.
#
# A retry agent is its base agent on the family's top model, so its file is the base with only the
# frontmatter's name, description and model replaced: worker-retry.md from worker.md and
# investigator-retry.md from investigator.md. Hub-only maintenance tool. Edit the base, then run this
# and commit both files; --check prints a diff and exits 1 when either retry file is not what the
# generator would write (test-retry-agents-generated.sh runs it).
#
# Usage:  bash tools/gen-retry-agents.sh [--check]
set -euo pipefail
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENTS="$HUB/templates/.claude/agents"

render() { # <base-file> <retry-name> <description>
  awk -v name="$2" -v desc="$3" '
    NR == 1 && $0 == "---" { fm = 1; print; next }
    fm == 1 && $0 == "---" { fm = 2; print; next }
    fm == 1 && /^name:/ { print "name: " name; next }
    fm == 1 && /^description:/ { print "description: " desc; next }
    fm == 1 && /^model:/ { print "model: opus"; next }
    { print }
  ' "$1"
}

WORKER_DESC='Retry ONE ticket that a `worker` already attempted and that failed or parked, after its report was read and the proposal corrected: the same job on the family'"'"'s top model. Never a first attempt; a first attempt is always `worker`.'
INVESTIGATOR_DESC='Retry ONE investigation that an `investigator` already ran and that came back short or inconclusive, after its answer was read and the question sharpened: the same job on the family'"'"'s top model. Never a first attempt; a first attempt is always `investigator`.'

check=0; [[ "${1:-}" == "--check" ]] && check=1
rc=0
for pair in "worker|$WORKER_DESC" "investigator|$INVESTIGATOR_DESC"; do
  base="${pair%%|*}"; desc="${pair#*|}"
  src="$AGENTS/$base.md"; dst="$AGENTS/$base-retry.md"
  [[ -f "$src" ]] || { echo "gen-retry-agents: $src not found" >&2; exit 1; }
  if [[ "$check" == 1 ]]; then
    [[ -f "$dst" ]] || { echo "gen-retry-agents: $dst is missing; run bash tools/gen-retry-agents.sh" >&2; rc=1; continue; }
    if ! diff <(render "$src" "$base-retry" "$desc") "$dst" >&2; then
      echo "gen-retry-agents: $base-retry.md has drifted from $base.md; run bash tools/gen-retry-agents.sh" >&2
      rc=1
    fi
  else
    render "$src" "$base-retry" "$desc" > "$dst"
  fi
done
exit "$rc"
