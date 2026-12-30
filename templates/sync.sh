#!/usr/bin/env bash
# Multi-session sync — bring every sub-repo's local main up to date with origin
# without disturbing the working state, prune dead branches, and repair the
# duplicate branch.*.merge config bug (a `git push -u origin main` run from a
# feature branch corrupts the upstream config → a later pull fails with
# "Cannot fast-forward to multiple branches").
#
# What it does, per sub-repo:
#   1. fetch --prune origin
#   2. update local main to origin/main (no checkout if you're on a feature
#      branch — uses `git fetch origin main:main`)
#   3. detect + auto-repair duplicate `branch.<X>.merge` entries
#   4. delete local feature branches whose upstream is gone AND that are already
#      merged into origin/main
#   5. print a one-line summary
#
# Skips any sub-repo that has uncommitted/unstaged changes (won't touch your
# dirty working tree) — prints "DIRTY — skipped" so you know to commit/stash.
#
# Run at start of a session, before branching new work. Generic — repo list from
# scripts/lib/workspace.sh.
set -uo pipefail

# MECH: the tree this script sits in (scripts/ in a workspace copy, templates/ when the plugin
# serves it); its sibling mechanism files live there. ROOT: the workspace, which is MECH's parent
# for a workspace copy and GOVERN_WS_ROOT when the runner (lib/hub-resolve.sh) serves it, which it
# marks by exporting SHIPLOOP_PLUGIN_ROOT.
MECH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$MECH/.." && pwd)"
[ -f "$ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ROOT="${GOVERN_WS_ROOT:-$ROOT}"

# ── workspace config ──
# shellcheck source=/dev/null
if [ -f "$MECH/lib/workspace-lib.sh" ]; then source "$MECH/lib/workspace-lib.sh" "$ROOT"; else source "$ROOT/scripts/lib/workspace.sh"; fi
# Probe helpers (wsp_run_live and the pending-sync markers) are a mechanism lib the update
# installs and refreshes, not part of workspace.sh. A missing lib degrades to the documented
# fail-safe in run_live/pending_mark/pending_clear below: a declared probe counts as LIVE.
# shellcheck source=/dev/null
[ -f "$MECH/lib/run-probe.sh" ] && source "$MECH/lib/run-probe.sh" || true

ANSI_RESET=$'\033[0m'
ANSI_GREEN=$'\033[32m'
ANSI_YELLOW=$'\033[33m'
ANSI_RED=$'\033[31m'
ANSI_DIM=$'\033[2m'

[ -t 1 ] || { ANSI_RESET=""; ANSI_GREEN=""; ANSI_YELLOW=""; ANSI_RED=""; ANSI_DIM=""; }

ok()   { printf "  %s✓%s %s\n" "$ANSI_GREEN"  "$ANSI_RESET" "$1"; }
warn() { printf "  %s⚠%s %s\n" "$ANSI_YELLOW" "$ANSI_RESET" "$1"; }
fail() { printf "  %s✗%s %s\n" "$ANSI_RED"    "$ANSI_RESET" "$1"; }
dim()  { printf "  %s%s%s\n"   "$ANSI_DIM"    "$1" "$ANSI_RESET"; }

# Repair duplicate branch.<name>.merge entries.
# Cause: an earlier `git push -u origin main` was run from a feature branch and
# corrupted the upstream config. Symptom: `fatal: Cannot fast-forward to multiple
# branches.` on pull.
repair_duplicate_upstream() {
  local local_branches
  local_branches=$(git for-each-ref --format='%(refname:short)' refs/heads/)
  for b in $local_branches; do
    local count
    count=$(git config --get-all "branch.$b.merge" 2>/dev/null | wc -l | tr -d ' ')
    if [ "$count" -gt 1 ]; then
      local intended
      intended="refs/heads/$b"
      git config --unset-all "branch.$b.merge" 2>/dev/null || true
      git config "branch.$b.merge" "$intended"
      warn "repaired duplicate branch.$b.merge → $intended"
    fi
  done
}

# 0 when GOVERN_RUN_PROBE reports a live product run in <dir>. No probe declared = never live. A
# declared probe with no wsp_run_live to call (scripts/lib/run-probe.sh somehow absent) counts as
# live (never move code under a run because the probe machinery is missing).
run_live() { # <repo> <dir>
  [ -n "${GOVERN_RUN_PROBE:-}" ] || return 1
  if declare -F wsp_run_live >/dev/null 2>&1; then wsp_run_live "$@"; return $?; fi
  return 0
}

# Record or clear the pending-sync marker (no-ops when scripts/lib/run-probe.sh is somehow absent).
pending_mark()  { declare -F wsp_pending_sync_mark  >/dev/null 2>&1 && wsp_pending_sync_mark "$@"; return 0; }
pending_clear() { declare -F wsp_pending_sync_clear >/dev/null 2>&1 && wsp_pending_sync_clear "$@"; return 0; }

# Set by a fetch that failed: the other repos still sync, then the run exits 1.
FETCH_FAILED=0

sync_repo() {
  local sub="$1"
  local dir="$ROOT/$sub"
  printf "\n%s── %s ──%s\n" "$ANSI_DIM" "$sub" "$ANSI_RESET"

  if [ ! -d "$dir/.git" ]; then
    warn "$sub/ not a git repo — skipped"
    return
  fi

  cd "$dir" || { fail "cd $dir failed"; return; }

  if ! git remote get-url origin >/dev/null 2>&1; then
    dim "no origin remote: nothing to sync, skipped"
    return
  fi

  # 1. dirty check — never touch dirty trees
  local dirty
  dirty=$(git status --porcelain | wc -l | tr -d ' ')
  if [ "$dirty" -gt 0 ]; then
    warn "DIRTY ($dirty files modified/untracked) — skipped. Commit or stash first."
    return
  fi

  # 2. repair config first so subsequent steps don't trip
  repair_duplicate_upstream

  # 3. fetch + prune
  git fetch --prune origin >/dev/null 2>&1 || { fail "fetch failed"; FETCH_FAILED=1; return; }
  ok "fetched + pruned"

  local current
  current=$(git branch --show-current)

  # 3a. GOVERN_SYNC_PUSH_AHEAD=1 (default off): commits on local main that origin lacks reach no
  # one until pushed, and this script otherwise only pulls. Ahead and not behind is a clean
  # fast-forward for origin, so push it. Ahead AND behind cannot be pushed without a reconcile, so
  # print both counts and the command to inspect them, and push nothing. Runs before the live-run
  # check below on purpose: a push moves origin, never this checkout's files.
  if [ "${GOVERN_SYNC_PUSH_AHEAD:-0}" = "1" ] && git rev-parse --verify -q refs/heads/main >/dev/null 2>&1 \
     && git rev-parse --verify -q refs/remotes/origin/main >/dev/null 2>&1; then
    local ahead behind
    ahead=$(git rev-list --count origin/main..main 2>/dev/null || echo 0)
    behind=$(git rev-list --count main..origin/main 2>/dev/null || echo 0)
    if [ "$ahead" -gt 0 ] && [ "$behind" -eq 0 ]; then
      if git push origin main >/dev/null 2>&1; then
        ok "pushed $ahead local main commit(s) to origin"
      else
        fail "local main is ahead by $ahead and the push FAILED: git -C $sub push origin main"
      fi
    elif [ "$ahead" -gt 0 ] && [ "$behind" -gt 0 ]; then
      warn "local main is ahead by $ahead and behind by $behind: not pushed. Inspect with: git -C $sub log --oneline --left-right main...origin/main"
    fi
  fi

  # 3b. a live product run in this checkout must not have its code moved under it: skip both HEAD
  # moves below and leave a marker the SessionStart hook reports until a later sync catches up.
  if run_live "$sub" "$dir"; then
    warn "LIVE RUN reported by the run probe: skipped, run sync again when it ends"
    pending_mark "$sub" "$dir" main live-run
    return
  fi

  # 4. update local main from origin/main without checkout if on a feature branch
  if [ "$current" = "main" ]; then
    if git pull --ff-only >/dev/null 2>&1; then
      local count
      count=$(git rev-list --count HEAD@{1}..HEAD 2>/dev/null || echo 0)
      if [ "$count" -gt 0 ]; then
        ok "main fast-forwarded $count commits"
      else
        ok "main already up-to-date"
      fi
      pending_clear "$sub"
    else
      warn "could not ff main from origin (diverged?) — inspect manually"
    fi
  else
    # On feature branch — update local main in place
    if git fetch origin main:main >/dev/null 2>&1; then
      ok "local main updated (you're on $current)"
      pending_clear "$sub"
    else
      dim "could not update main from here (likely no upstream change, OR local main diverged)"
    fi
  fi

  # 5. delete branches whose upstream is gone (merged + remote-deleted)
  local merged_branches
  merged_branches=$(git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads/ \
    | awk '$2 == "[gone]" { print $1 }')

  for b in $merged_branches; do
    if [ "$b" = "$current" ]; then
      dim "skipping current branch $b (upstream gone)"
      continue
    fi
    # Check if it's merged into origin/main
    if git merge-base --is-ancestor "$b" origin/main 2>/dev/null; then
      local refusal
      if refusal="$(git branch -D "$b" 2>&1)"; then
        ok "deleted merged branch $b"
      else
        warn "could not delete merged branch $b: $refusal"
      fi
    else
      dim "$b has [gone] upstream but isn't merged into origin/main — leaving alone"
    fi
  done

  # 6. final state
  local pr_branches
  pr_branches=$(git for-each-ref --format='%(refname:short)' refs/heads/ | grep -v '^main$' || true)
  if [ -n "$pr_branches" ]; then
    local count
    count=$(echo "$pr_branches" | wc -l | tr -d ' ')
    dim "still on $count non-main branch(es): $(echo "$pr_branches" | tr '\n' ' ')"
  fi
}

# A dirty root is never pulled, rebased or switched (it can hold uncommitted coordination edits),
# but commits already made on its main still need to reach origin. A push touches no working-tree
# file, so when the root is on main with an origin, ahead and not behind is pushed. Behind or
# diverged prints both counts and the inspect command and pushes nothing. Silent when there is no
# origin, the root is not on main, or GOVERN_NO_PUSH=1; a failed fetch warns and moves nothing.
push_dirty_root() {
  [ "${GOVERN_NO_PUSH:-0}" != "1" ] || return 0
  git remote get-url origin >/dev/null 2>&1 || return 0
  [ "$(git branch --show-current)" = "main" ] || return 0
  if ! git fetch --quiet origin main >/dev/null 2>&1; then
    warn "root fetch failed: not pushing"
    FETCH_FAILED=1
    return 0
  fi
  local behind ahead
  read -r behind ahead < <(git rev-list --left-right --count origin/main...main 2>/dev/null || echo "0	0")
  behind="${behind:-0}"; ahead="${ahead:-0}"
  if [ "$ahead" -gt 0 ] && [ "$behind" -eq 0 ]; then
    if git push origin main >/dev/null 2>&1; then
      ok "pushed $ahead root main commit(s) to origin (tree left as is)"
    else
      fail "root main is ahead by $ahead and the push FAILED: git push origin main"
    fi
  elif [ "$behind" -gt 0 ]; then
    warn "root main is ahead by $ahead and behind by $behind: not pushed. Inspect with: git log --oneline --left-right main...origin/main"
  fi
  return 0
}

# Also sync the workspace root (it's a git repo too).
sync_root() {
  printf "\n%s── %s ──%s\n" "$ANSI_DIM" "root (meta-repo)" "$ANSI_RESET"
  cd "$ROOT" || return
  if [ ! -d ".git" ]; then
    dim "workspace root not a git repo — skipped"
    return
  fi
  local dirty
  dirty=$(git status --porcelain | wc -l | tr -d ' ')
  if [ "$dirty" -gt 0 ]; then
    warn "DIRTY ($dirty files) — skipped"
    push_dirty_root
    return
  fi
  repair_duplicate_upstream

  # preflight-main.sh and the pull below both carry on quietly when origin cannot be reached.
  if git remote get-url origin >/dev/null 2>&1 && ! git fetch --prune origin >/dev/null 2>&1; then
    fail "root fetch failed"
    FETCH_FAILED=1
    return
  fi

  # The governor's own run-start reconcile, now reachable outside the dispatch path:
  # fetch + ff/push/rebase+push, and self-heals known governor runtime artifacts a
  # crashed run left dirty. Reuses
  # preflight-main.sh rather than re-implementing its reconcile ladder here (the plain `git pull
  # --ff-only` below is the fallback for a workspace scaffolded before preflight-main.sh existed, or
  # with GOVERN_SYNC_PREFLIGHT_MAIN=0). Exit 2 is the ONE case that must NOT be swallowed: main
  # genuinely diverged and auto-reconcile failed, which is a real halt (the harness lane would
  # otherwise cut PRs off a stale base): everything else stays exactly as fail-open as before.
  if [ "${GOVERN_SYNC_PREFLIGHT_MAIN:-1}" != "0" ] && [ -f "$MECH/govern/preflight-main.sh" ]; then
    local pf_out pf_rc
    pf_out="$(bash "$MECH/govern/preflight-main.sh" "$ROOT" 2>&1)"; pf_rc=$?
    if [ "$pf_rc" -eq 2 ]; then
      fail "main DIVERGED from origin/main and auto-reconcile FAILED: sync is halting, not building on a stale base"
      printf '%s\n' "$pf_out" | sed 's/^/    /'
      SYNC_HALT=1
    elif [ "$pf_rc" -eq 0 ]; then
      ok "root main reconciled with origin/main"
    else
      dim "preflight-main.sh exited $pf_rc, leaving root main as-is"
    fi
    return
  fi

  if git pull --ff-only >/dev/null 2>&1; then
    ok "root main up to date"
  else
    dim "no remote tracking or already up to date"
  fi
}

SYNC_HALT=0
sync_root
for sub in ${REPOS[@]+"${REPOS[@]}"}; do
  sync_repo "$sub"
done

printf "\n%s── done ──%s\n" "$ANSI_DIM" "$ANSI_RESET"
printf "  Run %s%s run doctor%s to check the workspace is healthy.\n" "$ANSI_GREEN" "$ROOT_PM" "$ANSI_RESET"

if [ "${SYNC_HALT:-0}" = "1" ]; then
  fail "sync halted: reconcile root main manually (see above), then re-run"
  exit 2
fi
if [ "$FETCH_FAILED" = "1" ]; then
  fail "sync incomplete: a fetch failed (see above)"
  exit 1
fi
exit 0
