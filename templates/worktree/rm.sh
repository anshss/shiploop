#!/usr/bin/env bash
# Remove a worktree: clean up its deploys, then git-worktree-remove each sub-repo
# and the meta-worktree, then free the registry slot.
#
# Usage:  <pm> run worktree:rm -- <name> [--force] [--keep-branch] [--force-clean-fail]
#                 [--force-unclean]
#         <pm> run worktree:rm -- --landed <name> [--keep-branch]
#         <pm> run worktree:rm -- --sweep [--force]
#
# --force             skip the uncommitted-changes and unsaved-commits refusals: discards that work
# --landed            the ticket's work has landed: remove the worktree if nothing in it would be
#                     lost. Exit 0 removed, 1 kept with every reason on stderr. Every sub-repo and the
#                     branch are checked as in a plain removal (commits a merged PR carried count as
#                     landed). At the workspace root only uncommitted files keep it: the caller
#                     accounts for root commits, and the files shiploop itself writes there
#                     (.dispatch-packet.md, .governor-notes.md, worktree.env) are ignored. Cannot be
#                     combined with --force.
# --keep-branch       don't delete the sub-repo branches after worktree removal (so commits held only
#                     by the branch do not keep the worktree)
# --force-clean-fail  tear down even if a dev-stack process is still running in the worktree
#                     after the kill passes (accepts orphan risk; see the cwd-sweep gate
#                     below). A SEPARATE flag from --force: the governor always passes
#                     --force (to discard the merged worker branch), and that must not
#                     silently also waive the live-process gate.
# --force-unclean     tear down even when the workspace's session-cleanup hook FAILED and
#                     the strict gate is on (GOVERN_RM_CLEANUP_GATE=1; see the seam contract
#                     in wt_remove_one). A SEPARATE flag from --force-clean-fail on purpose:
#                     the two gates fail for different reasons (a live process vs a failed
#                     cleanup) and are waived separately, so one flag can never silently
#                     cover both.
# --sweep        remove every PACKET-CREATED worktree (a `.dispatch-packet.md` at its root,
#                which govern:dispatch-packet writes) that is orphaned: the packet's own creation
#                timestamp is older than GOVERN_SWEEP_MIN_AGE (default 86400s), AND every sub-repo
#                plus the meta root is clean, AND none has a commit beyond its base that did not land
#                through its ticket's merged PR, AND the branch named after it holds no commit that is
#                neither pushed nor landed, AND no process runs inside it. Anything else
#                (too young, dirty, busy, or holding commits, pushed or not) is REPORTED, never removed: a
#                worker that is genuinely still running, or that finished with real work sitting on
#                disk, must never be swept out from under it. A REGISTERED worktree with no packet
#                at all is outside --sweep's scope entirely.
#
#                --sweep also reclaims registry-UNKNOWN dirs found on disk under WORKTREE_BASE —
#                invisible to the named path above (it exits 1 on unknown names) and to
#                govern:resolve, so they would otherwise rot forever. Gated harder, since nothing
#                registered vouches for them: packetless, dir mtime older than the same
#                GOVERN_SWEEP_MIN_AGE, no live session (govern::worktree_busy), every repo and the meta
#                root clean with no commits beyond base. A packet-bearing unregistered dir is KEPT:
#                a dispatch-preserved worker tree is evidence, and only the packet's epoch is a
#                trustworthy age signal for one.
set -uo pipefail

# MECH: the tree this script sits in (scripts/ in a workspace copy, templates/ when the plugin
# serves it); its sibling mechanism files live there. ROOT: the workspace, which is MECH's parent
# for a workspace copy and GOVERN_WS_ROOT when the runner (lib/hub-resolve.sh) serves it, which it
# marks by exporting SHIPLOOP_PLUGIN_ROOT.
MECH="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$MECH/.." && pwd)"
[ -f "$ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ROOT="${GOVERN_WS_ROOT:-$ROOT}"
# shellcheck source=../lib/workspace.sh
if [ -f "$MECH/lib/workspace-lib.sh" ]; then source "$MECH/lib/workspace-lib.sh" "$ROOT"; else source "$ROOT/scripts/lib/workspace.sh"; fi
# shellcheck source=lib/registry.sh
# Same guard catch as status.sh: the library refuses to operate from inside a linked
# worktree (reason on stderr), and without `set -e` a bare `source` continues with every
# wt_* helper undefined. Here that failure is worse than an empty table: --sweep's
# registry read would silently yield NOTHING, its unregistered second pass would then
# judge every dir on disk as registry-unknown, and sweep real worktrees of the main
# checkout. Refuse loudly instead.
if ! source "$MECH/worktree/lib/registry.sh"; then
  exit 1
fi
# Liveness (govern::worktree_busy) and whether a worktree's commits landed through its ticket's
# merged PR (govern::record_pr_landed) come from lib/facts.sh, pinned to this checkout.
if [ ! -f "$MECH/govern/lib/facts.sh" ]; then
  echo "worktree rm: $MECH/govern/lib/facts.sh is missing; refusing to go on with an empty process scan (re-run the shiploop update)." >&2
  exit 1
fi
# shellcheck source=../govern/lib/facts.sh
. "$MECH/govern/lib/facts.sh"
GOVERN_FACTS_WS_ROOT="$ROOT"

NAME=""
FORCE=0
LANDED=0
KEEP_BRANCH=0
FORCE_CLEAN_FAIL=0
FORCE_UNCLEAN=0
SWEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    --landed) LANDED=1; shift ;;
    --keep-branch) KEEP_BRANCH=1; shift ;;
    --force-clean-fail) FORCE_CLEAN_FAIL=1; shift ;;
    --force-unclean) FORCE_UNCLEAN=1; shift ;;
    --sweep) SWEEP=1; shift ;;
    -h|--help)
      echo "usage: $ROOT_PM run worktree:rm -- <name> [--force] [--keep-branch] [--force-clean-fail] [--force-unclean]"
      echo "       $ROOT_PM run worktree:rm -- --landed <name> [--keep-branch]"
      echo "       $ROOT_PM run worktree:rm -- --sweep [--force]"
      exit 0
      ;;
    --) shift ;;
    -*) echo "unknown flag: $1" >&2; exit 2 ;;
    *)
      if [ -z "$NAME" ]; then NAME="$1"; else echo "extra arg: $1" >&2; exit 2; fi
      shift
      ;;
  esac
done

if [ "$LANDED" -eq 1 ] && [ "$((FORCE + SWEEP))" -gt 0 ]; then
  echo "--landed never discards work and takes one <name>: it cannot be combined with --force or --sweep" >&2
  exit 2
fi
if [ "$SWEEP" -eq 1 ]; then
  [ -z "$NAME" ] || { echo "--sweep takes no <name>" >&2; exit 2; }
else
  [ -n "$NAME" ] || { echo "usage: $ROOT_PM run worktree:rm -- <name> [--force] [--keep-branch]" >&2; exit 2; }
  [ "$NAME" = "__main__" ] && { echo "refusing to remove main checkout" >&2; exit 1; }
fi

# Commits on HEAD not reachable from the repo's remote. Prefer the branch's configured upstream;
# fall back to origin/main (the meta worktree is a DETACHED origin/main checkout with no upstream);
# then local main (a remote-less root has no origin/main to fall back to at all — a missing remote
# changes WHICH ref we compare against, never whether we check: the root is detect-never-impose, so
# it must still be checked, just against local main instead); if none of those resolve (no
# remote-tracking ref and no local main) we can't compare, so report 0 — never block on a case we
# can't measure.
unpushed_count() { # <dir>
  local dir="$1"
  if git -C "$dir" rev-parse --abbrev-ref '@{upstream}' >/dev/null 2>&1; then
    git -C "$dir" rev-list --count '@{upstream}..HEAD' 2>/dev/null || echo 0
  elif git -C "$dir" rev-parse --verify origin/main >/dev/null 2>&1; then
    git -C "$dir" rev-list --count 'origin/main..HEAD' 2>/dev/null || echo 0
  elif git -C "$dir" rev-parse --verify main >/dev/null 2>&1; then
    git -C "$dir" rev-list --count 'main..HEAD' 2>/dev/null || echo 0
  else
    echo 0
  fi
}

# rc 0 when the commits <dir> holds landed through a merged PR: a ticket whose dispatch record names
# worktree <name> holds a PR for <repo> that MERGED carrying exactly <dir>'s HEAD. A squash merge
# leaves those commits off origin/main forever (and its deleted branch takes the upstream with it),
# so git alone reads them as unpushed; GitHub's merge record is what says they landed.
wt_landed_commits() { # <dir> <repo> <name>
  local t
  declare -F govern::worktree_tickets >/dev/null 2>&1 || return 1
  for t in $(govern::worktree_tickets "$3"); do
    govern::record_pr_landed "$1" "$2" "$t" && return 0
  done
  return 1
}

# Check one worktree dir; sets the shared `had_problem` flag and prints why. A non-git dir is skipped,
# and one git cannot read is a problem, never a clean tree. `landed-root` as the third argument is the
# workspace root under --landed: files shiploop writes there are ignored, and commits are not counted.
had_problem=0
check_worktree_dir() { # <dir> <label> [landed-root]
  local dir="$1" label="$2" mode="${3:-}" n changes rc=0
  [ -d "$dir/.git" ] || [ -f "$dir/.git" ] || return 0
  if [ "$mode" = landed-root ]; then
    changes="$(git -C "$dir" status --porcelain -- . ':(exclude).dispatch-packet.md' \
      ':(exclude).governor-notes.md' ':(exclude)worktree.env' 2>/dev/null)" || rc=$?
  else
    changes="$(git -C "$dir" status --porcelain 2>/dev/null)" || rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    echo "✗ '$label': git cannot read $dir, so uncommitted changes there cannot be ruled out" >&2
    had_problem=1
  elif [ -n "$changes" ]; then
    echo "✗ '$label' has uncommitted changes in $dir:" >&2
    printf '%s\n' "$changes" | sed 's/^/      /' >&2
    had_problem=1
  fi
  [ "$mode" != landed-root ] || return 0
  n="$(unpushed_count "$dir")"
  if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
    if declare -F wt_landed_commits >/dev/null 2>&1 && wt_landed_commits "$dir" "$label" "${NAME:-}"; then
      echo "  '$label': $n commit(s) off origin, landed through a merged PR" >&2
    else
      echo "✗ '$label' has $n commit(s) not pushed to its remote in $dir" >&2
      had_problem=1
    fi
  fi
}

# Removal deletes local branch $NAME in every repo, so commits only that branch holds keep the
# worktree too. Checked in the main checkout: the branch is there even when the worktree's folder for
# that repo is not.
check_worktree_branch() { # <repo-dir> <checkout> <label>
  local n
  n="$(govern::worktree_branch_unsaved "$1" "$3" "$NAME" "$2")" || return 0
  echo "✗ '$3' branch '$NAME' has $n commit(s) neither pushed nor landed in $1 (--keep-branch keeps the branch)" >&2
  had_problem=1
}

# Kill a worktree's orphaned dev stack BEFORE removing the dir (Leak B). `git worktree remove`
# deletes the tree but leaves any dev process (orchestrator / server / Next.js) that was booted
# inside it running — a prod-pointed process then outlives its removed worktree as a zombie
# squatting the slot's port. The kill is OWNERSHIP-scoped: a process on a slot port is killed ONLY
# if its cwd is under THIS worktree, so a parallel session on a colliding slot is never
# cross-killed. Ports come from the worktree's own worktree.env (the WORKTREE_<REPO>_PORT vars
# written by new.sh: slot × SLOT_PORT_STEP offset). If worktree.env is gone we can't resolve the
# ports/owner root — skip gracefully, never an unscoped kill.
# Top-level (not nested in wt_remove_one) on purpose: test-worktree-rm-stack-kill.sh extracts this
# exact function body by name to exercise the shipped implementation directly.
kill_worktree_stack() {
  local wt_root="$1" envf="$1/worktree.env"
  [ -f "$envf" ] || { echo "  (no worktree.env — skipping stack kill; nothing to scope to)"; return 0; }
  # shellcheck disable=SC1090
  source "$envf"
  local var port pids pid pcwd killed=0
  # Iterate every WORKTREE_<REPO>_PORT the worktree.env declares (repo-agnostic — no REPOS needed, so
  # this stays self-contained when extracted for testing). WORKTREE_SLOT/OFFSET are skipped (not _PORT).
  for var in ${!WORKTREE_*}; do
    case "$var" in *_PORT) : ;; *) continue ;; esac
    port="${!var:-}"
    [ -n "$port" ] || continue
    pids=$(lsof -ti tcp:"$port" 2>/dev/null) || true
    for pid in $pids; do
      pcwd=$(lsof -a -d cwd -p "$pid" -Fn 2>/dev/null | sed -n 's/^n//p' | sed -n '1p')
      case "$pcwd" in
        "$wt_root"|"$wt_root"/*) kill -9 "$pid" 2>/dev/null && killed=$((killed + 1)) || true ;;
        *) : ;;  # a process from another checkout on this port — never ours to kill
      esac
    done
  done
  [ "$killed" -gt 0 ] && echo "  killed $killed orphaned stack process(es) owned by this worktree"
  return 0
}

# Second, CWD-scoped kill pass. The port pass above can only see a process that is
# (a) listening, on (b) a port worktree.env happens to declare; and it is skipped
# ENTIRELY when worktree.env is missing. Neither holds for the orphan shape this
# targets: a node child of a watcher process outlives its parent, and once the
# directory is removed the cwd string is the ONLY identification left. So sweep by
# cwd too, which needs no worktree.env and no port. Same ownership scoping as the
# port pass; a process is killed only when its cwd is under THIS worktree; plus a
# command allowlist, because a cwd sweep also finds the operator's own shell sitting
# in the directory. Generic dev-stack binaries only; override with STACK_KILL_NAMES.
STACK_KILL_NAMES="${STACK_KILL_NAMES:-node tsx npm npx next go air esbuild vite}"

# Every process whose cwd is under the worktree, as `<pid> <comm>` lines, is govern::worktree_busy
# (lib/facts.sh): the one liveness test resolve, reap and --sweep also use.

kill_worktree_cwd_procs() { # <wt_root> → prints nothing; reports kills on stderr
  local wt_root="$1" pid comm killed=0
  while read -r pid comm; do
    [ -n "$pid" ] || continue
    case " $STACK_KILL_NAMES " in
      *" $comm "*) kill -9 "$pid" 2>/dev/null && killed=$((killed + 1)) || true ;;
      *) : ;;   # not a dev-stack binary (a shell, an editor); never ours to kill
    esac
  done < <(govern::worktree_busy "$wt_root")
  [ "$killed" -gt 0 ] && echo "  killed $killed process(es) whose cwd is under this worktree" >&2
  return 0
}

# The survivor gate: after both kill passes, re-measure and REFUSE the removal while any
# allowlisted dev-stack process still has its cwd inside the tree. Once the directory is
# gone, cwd-based identification is all that is left and the session reaper is the only
# thing that can clean up; so confirm here, while the path still exists, that nothing
# survives. A survivor that is a dev-stack binary is a teardown FAILURE: removing the
# worktree under it produces exactly the ownerless process (still holding its port, and
# in some workspaces still pointed at prod) this gate exists to prevent.
# --force-clean-fail accepts that risk. A survivor OFF the allowlist (the operator's own
# shell) is reported but never blocks; killing it was never on the table.
wt_survivor_gate() { # <wt_root> <name>; returns 1 when allowlisted survivors remain
  local wt_root="$1" name="$2" spid scomm survivors=""
  sleep 1   # let SIGKILLed processes actually leave the table before re-measuring
  while read -r spid scomm; do
    [ -n "$spid" ] || continue
    case " $STACK_KILL_NAMES " in
      *" $scomm "*) survivors="$survivors    ✗ pid $spid ($scomm)"$'\n' ;;
      *) echo "  · pid $spid ($scomm) has its cwd in this worktree; not a dev-stack process, leaving it (cd out of the directory)" >&2 ;;
    esac
  done < <(govern::worktree_busy "$wt_root")
  if [ -n "$survivors" ]; then
    echo "✗ processes are STILL running with a cwd under $wt_root after the teardown kill:" >&2
    printf '%s' "$survivors" >&2
    if [ "$FORCE_CLEAN_FAIL" -ne 1 ]; then
      echo "  Refusing to remove the worktree; deleting the directory under a live process orphans it (it keeps its port, and may keep a prod credential/env it booted with)." >&2
      echo "  Kill them and re-run 'worktree:rm -- $name', or pass --force-clean-fail to tear down anyway (accepts orphan risk)." >&2
      return 1
    fi
    echo "  (continuing anyway per --force-clean-fail)" >&2
  fi
  return 0
}

# ── the actual removal, factored out so both the direct CLI path and --sweep call ONE
# implementation. Reads NAME/WORKTREE_PATH/FORCE/KEEP_BRANCH from the caller's scope. ────────────
wt_remove_one() {
  had_problem=0
  if [ "$FORCE" -ne 1 ]; then
    for repo in "${REPOS[@]}"; do
      [ -d "$WORKTREE_PATH/$repo" ] || continue
      check_worktree_dir "$WORKTREE_PATH/$repo" "$repo"
    done
    if [ "$LANDED" -eq 1 ]; then
      check_worktree_dir "$WORKTREE_PATH" "meta" landed-root
    else
      check_worktree_dir "$WORKTREE_PATH" "meta"
    fi
    if [ "$KEEP_BRANCH" -ne 1 ]; then
      for repo in "${REPOS[@]}"; do
        check_worktree_branch "$ROOT/$repo" "$WORKTREE_PATH/$repo" "$repo"
      done
      check_worktree_branch "$ROOT" "$WORKTREE_PATH" "meta"
    fi
    if [ "$had_problem" -ne 0 ]; then
      echo "  pass --force to discard, or commit/push them first" >&2
      return 1
    fi
  fi

  # Session-cleanup hook seam. This is where project-specific teardown lives (e.g. closing
  # billable test deploys against a cloud provider); nothing project-specific is baked in
  # here. A workspace installs scripts/lib/session-cleanup.sh (see workspace.sh) and, when
  # it exists, rm runs it (cwd = the worktree) before teardown and honors its exit:
  #   exit 0    clean. Its output is shown only when non-empty: the hook's contract is to
  #             stay SILENT when there was nothing to clean (no local stack, no
  #             orchestrator reachable), so silence means nothing happened and the failure
  #             path below is the only signal that can ever train away.
  #   non-zero  cleanup FAILED. GOVERN_RM_CLEANUP_GATE=1 (the fleet opt-in for worktrees
  #             holding billable or deployable resources) REFUSES the teardown, waivable
  #             per-run with --force-unclean. The default is best-effort: print the
  #             failure and continue.
  # A workspace with no hook skips this block entirely and behaves exactly as before.
  local hook="$ROOT/scripts/lib/session-cleanup.sh"
  if [ -x "$hook" ]; then
    local cleanup_out cleanup_rc
    cleanup_out="$( cd "$WORKTREE_PATH" && bash "$hook" 2>&1 )"; cleanup_rc=$?
    if [ "$cleanup_rc" -eq 0 ]; then
      [ -n "$cleanup_out" ] && printf '%s\n' "$cleanup_out"
    else
      printf '%s\n' "$cleanup_out"
      if [ "${GOVERN_RM_CLEANUP_GATE:-0}" = "1" ] && [ "$FORCE_UNCLEAN" -ne 1 ]; then
        echo "✗ session-cleanup failed (exit $cleanup_rc); refusing to tear down '$NAME' while its resources may still be live" >&2
        echo "  Close them and re-run, or pass --force-unclean to tear down anyway." >&2
        return 1
      fi
      if [ "$FORCE_UNCLEAN" -eq 1 ]; then
        echo "  (session-cleanup failed, exit $cleanup_rc; continuing per --force-unclean; its resources may still be live)" >&2
      else
        echo "  (session-cleanup failed, exit $cleanup_rc; continuing; its resources may still be live)" >&2
      fi
    fi
  fi

  echo "→ killing this worktree's dev stack (ownership-scoped)"
  # WT_RM_SKIP_STACK_KILL is a TEST SEAM: it skips the killing passes so the survivor
  # gate below can be exercised. Without it the gate is nearly unreachable by
  # construction (SIGKILL almost always works), and an unreachable gate is one nobody
  # has ever seen go red.
  if [ "${WT_RM_SKIP_STACK_KILL:-0}" != "1" ]; then
    kill_worktree_stack "$WORKTREE_PATH"
    kill_worktree_cwd_procs "$WORKTREE_PATH"
  else
    echo "  (WT_RM_SKIP_STACK_KILL=1; skipping the kill passes; exercising the survivor gate)" >&2
  fi
  wt_survivor_gate "$WORKTREE_PATH" "$NAME" || return 1

  # Remove each sub-repo worktree
  for repo in "${REPOS[@]}"; do
    src="$ROOT/$repo"
    dst="$WORKTREE_PATH/$repo"
    [ -d "$src/.git" ] || [ -f "$src/.git" ] || continue
    if [ -e "$dst" ]; then
      echo "→ removing $repo worktree"
      git -C "$src" worktree remove --force "$dst" 2>&1 | sed "s/^/[$repo] /" || true
    fi
    # Delete the feature branch unless --keep-branch
    if [ "$KEEP_BRANCH" -ne 1 ]; then
      if git -C "$src" rev-parse --verify "$NAME" >/dev/null 2>&1; then
        git -C "$src" branch -D "$NAME" 2>&1 | sed "s/^/[$repo] /" || true
      fi
    fi
  done

  # Remove meta-repo worktree. The meta root is detached at main (no <name>
  # branch — workspace files commit directly to main in the main checkout), so
  # there's nothing to `branch -D` here. Guard the legacy case where an older
  # worktree:new created a meta branch, so cleaning up pre-existing worktrees
  # still works.
  echo "→ removing meta-repo worktree"
  git -C "$ROOT" worktree remove --force "$WORKTREE_PATH" 2>&1 | sed 's/^/[meta] /' || true
  if [ "$KEEP_BRANCH" -ne 1 ] && git -C "$ROOT" rev-parse --verify "$NAME" >/dev/null 2>&1; then
    git -C "$ROOT" branch -D "$NAME" 2>&1 | sed 's/^/[meta] /' || true
  fi

  # The caller of --landed reads exit 0 as gone, so a directory git would not remove (a locked
  # worktree) keeps its registry entry and is reported.
  if [ "$LANDED" -eq 1 ] && [ -e "$WORKTREE_PATH" ]; then
    echo "✗ $WORKTREE_PATH is still there after 'git worktree remove' (is the worktree locked?)" >&2
    return 1
  fi

  # Free slot
  FREED_SLOT=$(wt_registry_with_lock wt_registry_remove "$NAME")
  echo "✓ Worktree '$NAME' removed; slot $FREED_SLOT freed"
  return 0
}

if [ "$SWEEP" -eq 0 ]; then
  WORKTREE_PATH=$(wt_registry_path_for "$NAME") || exit 1
  wt_remove_one
  exit $?
fi

# ── --sweep: packet-created, orphaned worktrees only ─────────────────────────────────────────────
packet_epoch() { # <packet-file> -> epoch, "" if unparseable
  grep -m1 -oE 'GOVERN:PACKET-CREATED [0-9]+' "$1" 2>/dev/null | awk '{print $2}'
}

# Commits on HEAD beyond the repo's base branch (origin's default, else origin/main, else local
# main), deliberately NOT unpushed_count: a pushed branch with an open PR still holds real work, and
# its upstream would report 0. No resolvable base reports 1, so an unmeasurable tree is kept.
beyond_base_count() { # <dir>
  local dir="$1" base
  base="$(git -C "$dir" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
  if [ -z "$base" ]; then
    if git -C "$dir" rev-parse --verify -q origin/main >/dev/null 2>&1; then base=origin/main
    elif git -C "$dir" rev-parse --verify -q main >/dev/null 2>&1; then base=main
    else echo 1; return 0
    fi
  fi
  git -C "$dir" rev-list --count "$base..HEAD" 2>/dev/null || echo 1
  return 0
}

# The age a worktree must reach before --sweep may remove it. Unset or non-digits is a day.
sweep_min_age() {
  local a="${GOVERN_SWEEP_MIN_AGE:-86400}"
  case "$a" in (""|*[!0-9]*) a=86400 ;; esac
  printf '%s' "$a"
  return 0
}

# rc 0 = qualifies for removal; rc 1 = does not (sets $SWEEP_REASON). Never touches disk.
sweep_candidate_ok() { # <path> <name>
  local path="$1" name="${2:-}" busy src
  local packet="$path/.dispatch-packet.md"
  local epoch now cap age dir label n
  epoch="$(packet_epoch "$packet")"
  if [ -z "$epoch" ]; then
    SWEEP_REASON="no parseable creation timestamp in .dispatch-packet.md"
    return 1
  fi
  cap="$(sweep_min_age)"
  now="$(date +%s)"
  age=$((now - epoch))
  if [ "$age" -lt "$cap" ]; then
    SWEEP_REASON="packet is only ${age}s old (< ${cap}s minimum age)"
    return 1
  fi
  for label in meta "${REPOS[@]}"; do
    if [ "$label" = meta ]; then dir="$path"; else dir="$path/$label"; fi
    { [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; } || continue
    if [ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]; then
      SWEEP_REASON="'$label' has uncommitted changes"
      return 1
    fi
    n="$(beyond_base_count "$dir")"
    if [ "${n:-0}" -gt 0 ] 2>/dev/null && ! wt_landed_commits "$dir" "$label" "$name"; then
      SWEEP_REASON="'$label' has $n commit(s) beyond its base"
      return 1
    fi
  done
  if [ "$KEEP_BRANCH" -ne 1 ]; then
    for label in meta "${REPOS[@]}"; do
      if [ "$label" = meta ]; then dir="$path"; src="$ROOT"; else dir="$path/$label"; src="$ROOT/$label"; fi
      if n="$(govern::worktree_branch_unsaved "$src" "$label" "$name" "$dir")"; then
        SWEEP_REASON="'$label' branch '$name' has $n commit(s) neither pushed nor landed"
        return 1
      fi
    done
  fi
  # A worktree govern:resolve kept because a process was running inside waits here until it is idle.
  busy="$(govern::worktree_busy "$path" 2>/dev/null | awk '{printf "%spid %s (%s)", sep, $1, $2; sep=", "}')"
  if [ -n "$busy" ]; then
    SWEEP_REASON="live process inside: $busy"
    return 1
  fi
  return 0
}

# rc 0 = qualifies for removal; rc 1 = does not (sets $UNREG_REASON). Never touches disk.
# For a registry-UNKNOWN dir on disk — no registry entry vouches for it, so every gate is
# its own defence. reuses beyond_base_count above and reap.sh's live-session probe.
unregistered_candidate_ok() { # <path>
  local path="$1" dir label n now mtime cap livepids
  if [ -f "$path/.dispatch-packet.md" ]; then
    UNREG_REASON="has .dispatch-packet.md (preserved-worker evidence — manual scope)"
    return 1
  fi
  if [ ! -d "$path/.git" ] && [ ! -f "$path/.git" ]; then
    UNREG_REASON="not a git worktree (no .git)"
    return 1
  fi
  # Age: a packetless dir has no creation timestamp, so the dir's mtime is the only signal.
  # It tracks the dir entry itself, so a fresh checkout reads young and a rotted dir reads
  # old; it can only UNDERestimate age (any direct-child write refreshes it), never hide
  # one. Unreadable mtime = unmeasurable = keep.
  cap="$(sweep_min_age)"
  now="$(date +%s)"
  # GNU first: on GNU `stat -f` means filesystem status and prints a multi-line block to stdout
  # while exiting 0 or non-zero, which would poison the arithmetic below. Strip non-digits and
  # treat 0 as unreadable.
  mtime="$(stat -c %Y "$path" 2>/dev/null || stat -f %m "$path" 2>/dev/null || echo 0)"
  mtime="${mtime//[!0-9]/}"
  if [ -z "$mtime" ] || [ "$mtime" -eq 0 ] || [ "$((now - mtime))" -lt "$cap" ]; then
    UNREG_REASON="unmeasurable or too young (${mtime:+$((now - mtime))s; }minimum age ${cap}s)"
    return 1
  fi
  # Live session: any process whose cwd is inside (govern::worktree_busy, the probe reap.sh runs).
  livepids="$(govern::worktree_busy "$path" 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
  if [ -n "$livepids" ]; then
    UNREG_REASON="live-session(pids: ${livepids% })"
    return 1
  fi
  for label in meta "${REPOS[@]}"; do
    if [ "$label" = meta ]; then dir="$path"; else dir="$path/$label"; fi
    { [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; } || continue
    if [ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]; then
      UNREG_REASON="'$label' has uncommitted changes"
      return 1
    fi
    n="$(beyond_base_count "$dir")"
    if [ "${n:-0}" -gt 0 ] 2>/dev/null; then
      UNREG_REASON="'$label' has $n commit(s) beyond its base"
      return 1
    fi
  done
  return 0
}

# Direct removal of a registry-UNKNOWN dir. Must NOT go through the named path (it exits 1
# on unknown names, and there is no slot entry to free): git-worktree-remove each sub-repo
# and the meta root directly. The candidate gates above already refused anything dirty,
# live, or holding commits; --force here only overrides git's own unclean-tree refusal.
unreg_remove() { # <path>
  local path="$1" repo src dst
  for repo in "${REPOS[@]}"; do
    src="$ROOT/$repo"
    dst="$path/$repo"
    { [ -d "$src/.git" ] || [ -f "$src/.git" ]; } || continue
    [ -e "$dst" ] || continue
    git -C "$src" worktree remove --force "$dst" 2>&1 | sed "s/^/[$repo] /" || true
  done
  git -C "$ROOT" worktree remove --force "$path" 2>&1 | sed 's/^/[meta] /' || true
  if [ -e "$path" ]; then
    echo "  dir still present after git worktree remove — left in place" >&2
    return 1
  fi
  return 0
}

swept=0
kept=0
while IFS=$'\t' read -r _name _path; do
  [ -n "$_name" ] && [ "$_name" != "__main__" ] || continue
  [ -e "$_path" ] || continue
  [ -f "$_path/.dispatch-packet.md" ] || continue   # not packet-created: outside --sweep's scope
  SWEEP_REASON=""
  if sweep_candidate_ok "$_path" "$_name"; then
    echo "→ sweeping orphaned worktree '$_name' ($_path)"
    NAME="$_name"; WORKTREE_PATH="$_path"
    wt_remove_one || echo "  (removal of '$_name' hit a problem — left in place)" >&2
    swept=$((swept + 1))
  else
    echo "  kept '$_name' ($_path): $SWEEP_REASON"
    kept=$((kept + 1))
  fi
done < <(wt_registry_read | jq -r '.slots[] | select(.name != "__main__") | "\(.name)\t\(.path)"' 2>/dev/null)

# ── --sweep, second pass: registry-UNKNOWN dirs on disk (directories the registry never recorded) ──────────────────────
# The loop above only ever sees REGISTERED worktrees; a directory under WORKTREE_BASE absent
# from the registry is invisible to every teardown path (the named path exits 1 on unknown
# names; govern:resolve iterates the registry) and rots on disk forever. Sweep those directly,
# through the harder-gated unregistered path. Exclusion is by name AND by path, so a registry
# entry claiming either keeps its dir out of this loop. An EMPTY read aborts the pass: it can
# only mean the registry could not be read, and an empty exclusion set would misjudge every
# dir on disk as unknown.
unreg_swept=0
unreg_kept=0
reg_names_paths="$(wt_registry_read | jq -r '.slots[] | "\(.name)\t\(.path)"' 2>/dev/null)"
if [ -d "$WORKTREE_BASE" ] && [ -n "$reg_names_paths" ]; then
  for wt in "$WORKTREE_BASE"/*/; do
    [ -d "${wt%/}" ] || continue
    wt="${wt%/}"
    if printf '%s\n' "$reg_names_paths" | awk -F'\t' -v n="$(basename "$wt")" -v p="$wt" \
        '$1 == n || $2 == p { found = 1; exit } END { exit !found }'; then
      continue
    fi
    UNREG_REASON=""
    if unregistered_candidate_ok "$wt" && unreg_remove "$wt"; then
      echo "✓ swept unregistered dir '$wt'"
      unreg_swept=$((unreg_swept + 1))
    else
      echo "  kept unregistered '$wt': ${UNREG_REASON:-removal refused}"
      unreg_kept=$((unreg_kept + 1))
    fi
  done
fi

summary="✓ sweep done: $swept removed, $kept kept"
if [ "$((unreg_swept + unreg_kept))" -gt 0 ]; then
  summary="$summary; unregistered: $unreg_swept removed, $unreg_kept kept"
fi
echo "$summary"
