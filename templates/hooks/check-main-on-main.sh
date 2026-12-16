#!/usr/bin/env bash
# SessionStart hook: verify the MAIN checkout (root meta-repo + every sub-repo) is
# on its own default branch. Generic — repo list comes from scripts/lib/workspace.sh.
#
# Workspace invariant: the main checkout is for reading, planning, and main-branch
# ops only. ALL branch work happens in worktrees (`<pm> run worktree:new -- <slug>`).
# Meta-repo / workspace-coordination files (CLAUDE.md, tickets.md, learnings.md,
# scripts/) commit directly to main here — never branched or PR'd.
#
# Warns (non-blocking, exit 0 always) if any repo in the main checkout has drifted
# off its default branch. Safe to run from inside a worktree: it resolves the
# primary (main) checkout via the shared git-common-dir, so it always verifies the
# main checkout, not the worktree it was invoked from.
set -uo pipefail

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
# shellcheck source=../lib/workspace-lib.sh
# Workspace config plus its helpers (workspace-lib.sh, beside the mechanism files); a hub checkout
# with no workspace around it reads the template config.
if [ -f "$HOOK_WS/scripts/lib/workspace.sh" ]; then
  source "$SELF_ROOT/scripts/lib/workspace-lib.sh" "$HOOK_WS" 2>/dev/null \
    || source "$SELF_ROOT/lib/workspace-lib.sh" "$HOOK_WS" 2>/dev/null \
    || source "$HOOK_WS/scripts/lib/workspace.sh" 2>/dev/null || true
else
  source "$SELF_ROOT/lib/workspace.sh" 2>/dev/null || true
fi

# Resolve the MAIN checkout even when invoked from a worktree. git-common-dir
# points at the primary worktree's .git (relative from the main checkout root,
# absolute from a linked worktree).
COMMON=$(git -C "$HOOK_WS" rev-parse --git-common-dir 2>/dev/null) || exit 0
case "$COMMON" in
  /*) ;;                          # already absolute
  *) COMMON="$HOOK_WS/$COMMON" ;;
esac
MAIN_CHECKOUT=$(cd "$(dirname "$COMMON")" && pwd 2>/dev/null) || exit 0

# Resolve a repo's actual default branch, no network calls (SessionStart must
# stay fast): the cached remote symref if one exists, else whichever of
# origin/main / origin/master is present, else "main" as a last resort.
default_branch() {
  local dir="$1" ref
  ref=$(git -C "$dir" symbolic-ref --short -q refs/remotes/origin/HEAD 2>/dev/null)
  if [ -n "$ref" ]; then
    echo "${ref#origin/}"
    return 0
  fi
  if git -C "$dir" show-ref --verify --quiet refs/remotes/origin/main 2>/dev/null; then
    echo "main"
    return 0
  fi
  if git -C "$dir" show-ref --verify --quiet refs/remotes/origin/master 2>/dev/null; then
    echo "master"
    return 0
  fi
  echo "main"
  return 0
}

OFF=()
check() {
  local label="$1" dir="$2"
  [ -d "$dir/.git" ] || [ -f "$dir/.git" ] || return 0
  local br
  br=$(git -C "$dir" branch --show-current 2>/dev/null)
  # Detached HEAD (empty) is fine for sub-repo content; only flag a named
  # branch that isn't this repo's own default, which is the drift we care about.
  [ -n "$br" ] || return 0
  local def
  def=$(default_branch "$dir")
  if [ "$br" != "$def" ]; then
    OFF+=("$label → $br (want $def)")
  fi
  return 0
}

check "(root)" "$MAIN_CHECKOUT"
for r in "${REPOS[@]:-}"; do check "$r" "$MAIN_CHECKOUT/$r"; done

if [ "${#OFF[@]}" -gt 0 ]; then
  echo "⚠ off default branch ($MAIN_CHECKOUT):"
  for o in "${OFF[@]}"; do echo "    $o"; done
  echo "  Restore: ${ROOT_PM:-npm} run switch -- <branch shown above>"
fi

# Pending-sync markers (governor/.pending-sync/<repo>, one line: `<origin sha> <ISO time> <reason>`):
# a checkout that was deliberately not fast-forwarded (a live product run, or a failed fast-forward).
# A marker whose recorded sha the checkout's HEAD already contains is stale and is deleted silently;
# the rest each print one non-blocking line. Local git only, no network.
# A marker the checkout can be caught up for (no run live, clean, on its default branch) is drained
# first, so only what could not be drained prints below.
if [ -f "$SELF_ROOT/scripts/lib/run-probe.sh" ]; then
  # shellcheck source=../lib/run-probe.sh
  source "$SELF_ROOT/scripts/lib/run-probe.sh" 2>/dev/null || true
elif [ -f "$SELF_ROOT/lib/run-probe.sh" ]; then
  source "$SELF_ROOT/lib/run-probe.sh" 2>/dev/null || true
fi
if declare -F wsp_pending_sync_drain >/dev/null 2>&1; then wsp_pending_sync_drain || true; fi
PENDING_DIR="$MAIN_CHECKOUT/governor/.pending-sync"
if [ -d "$PENDING_DIR" ]; then
  for m in "$PENDING_DIR"/*; do
    [ -f "$m" ] || continue
    repo=$(basename "$m")
    read -r psha ptime preason < "$m" || true
    if [ -n "${psha:-}" ] && [ "$psha" != "-" ] \
       && git -C "$MAIN_CHECKOUT/$repo" merge-base --is-ancestor "$psha" HEAD 2>/dev/null; then
      rm -f "$m"
      continue
    fi
    echo "$repo: local main is behind origin (${preason:-unknown} since ${ptime:-unknown}); run ${ROOT_PM:-npm} run sync once no run is live"
  done
fi

# The workspace's overrides of plugin files (.shiploop/overrides/): one that has become identical to
# the plugin's file is removed, and one that shadows a newer upstream version or has not been pushed
# upstream is named. Silent when the workspace has none.
for _hr in "$SELF_ROOT/lib/hub-resolve.sh" "$SELF_ROOT/scripts/lib/hub-resolve.sh"; do
  if [ -f "$_hr" ]; then source "$_hr" 2>/dev/null || true; break; fi
done
if declare -F shiploop_overrides_report >/dev/null 2>&1; then shiploop_overrides_report "$MAIN_CHECKOUT" 2>/dev/null || true; fi
exit 0
