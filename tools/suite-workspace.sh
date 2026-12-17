#!/usr/bin/env bash
# suite-workspace.sh: lay a scaffolded workspace out the way the govern test suite expects.
#
# Hub-only test tooling, never a workspace install. A workspace holds no mechanism files (the plugin
# serves them), but every test in templates/govern/test/ reaches the script under test as
# `$DIR/../<x>.sh` and its siblings by their installed paths, and some read the shipped agents and
# governor prompts from the workspace. This copies the plugin's mechanism tree into those paths
# (scripts/, .githooks/, .claude/agents/, governor/), then the suite into scripts/govern/test/, so
# tools/run-suite.sh runs it exactly as CI's scaffold-and-test job does.
#
# Usage:  bash tools/suite-workspace.sh <scaffolded-workspace>
set -euo pipefail

HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$HUB/templates"
WS="${1:?usage: suite-workspace.sh <scaffolded-workspace>}"
[ -f "$WS/scripts/lib/workspace.sh" ] || { echo "suite-workspace: $WS is not a scaffolded workspace" >&2; exit 1; }

mkdir -p "$WS/scripts/lib/model-profiles" "$WS/scripts/worktree/lib" "$WS/scripts/govern/lib" \
         "$WS/scripts/govern/test" "$WS/.githooks" "$WS/.claude/agents" "$WS/governor"

for s in doctor dev sync; do cp "$T/$s.sh" "$WS/scripts/$s.sh"; done
for f in "$T"/hooks/*.sh; do
  case "${f##*/}" in test-*) continue ;; esac
  cp "$f" "$WS/scripts/${f##*/}"
done
for s in session-state hub-resolve workspace-lib profile abilities preflight githooks run-probe; do
  cp "$T/lib/$s.sh" "$WS/scripts/lib/$s.sh"
done
cp "$T"/lib/model-profiles/*.conf "$WS/scripts/lib/model-profiles/"
for s in new rm reap status session-end-cleanup; do cp "$T/worktree/$s.sh" "$WS/scripts/worktree/$s.sh"; done
for s in registry base-ref; do cp "$T/worktree/lib/$s.sh" "$WS/scripts/worktree/lib/$s.sh"; done
cp "$T"/govern/*.sh "$WS/scripts/govern/"
for f in "$T"/govern/lib/*.sh "$T"/govern/lib/*.mjs; do [ -f "$f" ] && cp "$f" "$WS/scripts/govern/lib/"; done
cp "$T"/githooks/* "$WS/.githooks/"
cp "$T"/.claude/agents/*.md "$WS/.claude/agents/"
for m in README.md sync-porter-prompt.md; do cp "$T/governor/$m" "$WS/governor/$m"; done
cp "$T"/govern/test/*.sh "$WS/scripts/govern/test/"

chmod +x "$WS"/scripts/*.sh "$WS"/scripts/worktree/*.sh "$WS"/scripts/govern/*.sh \
         "$WS"/scripts/govern/test/*.sh "$WS"/.githooks/*
echo "suite-workspace: laid out the mechanism tree and the suite in $WS"
