#!/usr/bin/env bash
# Reclaim disk from worktrees nothing needs any more.
#
# Usage:  <pm> run worktree:reap [-- --yes] [--strip]
#
# WHY THIS EXISTS
# ---------------
# Worktrees accumulate from two directions and neither is a bug in worktree:rm:
#
#   1. A worker PRESERVES its worktree for parked/failed tickets on purpose, you
#      want the evidence when you come back to it. Nothing ever ages those out.
#   2. Worktrees created BY HAND (`<pm> run worktree:new -- <slug>` from a session) have
#      no cleanup path at all. resolve-ticket.sh only ever removes the one it just landed.
#
# Measured on one workspace: 26 GB across 12 worktrees, most of it node_modules that
# would be reinstalled from a lockfile in minutes anyway.
#
# SAFETY IS THE WHOLE DESIGN
# --------------------------
# "The branch is merged" is NOT sufficient, and this was learned by measurement, not
# assumed: of four worktrees with zero commits off origin/main, one had a LIVE session
# working in it (9 processes) and another had uncommitted files. Deleting on the merge
# check alone would have destroyed both.
#
# A worktree is reaped only when EVERY check says yes, and any check that cannot be
# ANSWERED blocks the reap — could-not-look is never treated as a clean bill of health.
# The checks span every sub-repo AND the meta worktree root, which is itself a git
# worktree; scanning only the sub-repo name list silently misses unpushed meta commits.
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
# Liveness, the worktree's tickets and whether they resolved come from lib/facts.sh, which is
# required: without it the process scan sees nothing. The squash-merge downgrade lives in landed.sh
# (ship.sh's per-repo skip runs the same tree compare); without it the downgrade never fires, which
# only ever KEEPS a worktree, never deletes one. The facts root is pinned to this checkout so an
# inherited GOVERN_WS_ROOT cannot redirect which queue the check reads.
if [ ! -f "$MECH/govern/lib/facts.sh" ]; then
  echo "worktree reap: $MECH/govern/lib/facts.sh is missing; refusing to go on with an empty process scan (re-run the shiploop update)." >&2
  exit 1
fi
# shellcheck source=../govern/lib/facts.sh
. "$MECH/govern/lib/facts.sh"
GOVERN_FACTS_WS_ROOT="$ROOT"
if [ -f "$MECH/govern/lib/landed.sh" ]; then
  # shellcheck source=../govern/lib/landed.sh
  . "$MECH/govern/lib/landed.sh"
fi

APPLY=0; STRIP=0
for a in "$@"; do
  case "$a" in
    --yes|-y) APPLY=1 ;;
    --strip)  STRIP=1 ;;
    --) ;;
    -h|--help)
      cat <<USAGE
usage: $ROOT_PM run worktree:reap [-- --yes] [--strip]

  (default)  dry run — report what WOULD be reaped, change nothing
  --yes      actually remove the worktrees reported as reapable
  --strip    for KEPT worktrees that are idle+clean but still hold unmerged commits,
             delete node_modules/.next/dist/target/build. Reclaims most of the bytes,
             keeps the work: a folder holding tracked files is skipped, and so is a
             worktree a process has entered since the check. Needs --yes.

A worktree is reapable only when ALL of:
  · no live process has its cwd inside it
  · no repo has uncommitted changes
  · no repo has commits absent from origin/main; EXCEPT the squash-merge shape: every
    ticket the worktree's dispatch record names is resolved on origin/main AND that repo's
    committed tree is byte-identical to origin/main, or the record's PR for that repo merged
    carrying exactly the repo's HEAD; either proves a squash-merge severed the ancestry link
    rather than leaving real unlanded work
  · the local branch named after it, which removal deletes, holds no commit that is neither
    pushed nor landed
Anything unanswerable (missing checkout, failed fetch) blocks the reap.
USAGE
      exit 0 ;;
    *) echo "unknown flag: $a (try --help)" >&2; exit 2 ;;
  esac
done

[ -d "$WORKTREE_BASE" ] || { echo "no worktree base at $WORKTREE_BASE — nothing to do"; exit 0; }

# Refresh origin/main ONCE per repo, in the main checkout. A git worktree shares its
# repo's object store and refs with the checkout it was made from, so this updates
# origin/main for every worktree of that repo at once. Fetching per worktree-repo pair
# instead means (repos x worktrees) sequential fetches — minutes of silence on a
# workspace of any size. Repos that fail to fetch are recorded and BLOCK the reap of any
# worktree using them, rather than being silently judged against a stale ref.
declare -a FETCH_FAILED=()
echo "refreshing origin/main (${#REPOS[@]} repos) ..."
for r in "${REPOS[@]}"; do
  if [ -e "$ROOT/$r/.git" ]; then
    git -C "$ROOT/$r" fetch -q origin 2>/dev/null || FETCH_FAILED+=("$r")
  fi
done
# The meta checkout's origin/main is where a ticket's resolution is read. Best-effort: a stale ref
# can only read a ticket as still open (keep), never resolve one it has not seen.
git -C "$ROOT" fetch -q origin main 2>/dev/null || true
[ "${#FETCH_FAILED[@]}" -gt 0 ] && echo "  WARNING: fetch failed for: ${FETCH_FAILED[*]} — worktrees using them will be KEPT, not judged on a stale ref"
echo

# rc 0 when build folder <dir> may be deleted: git can say what it tracks there, tracks nothing in
# it, and it holds no checkout of its own (a sub-repo may itself be named `build`).
strip_ok() { # <dir>
  local tracked
  tracked="$(git -C "$(dirname "$1")" ls-files -- "$(basename "$1")" 2>/dev/null)" || return 1
  [ -z "$tracked" ] || return 1
  [ -z "$(find "$1" -name .git -prune -print 2>/dev/null)" ]
}

human() { du -sh "$1" 2>/dev/null | awk '{print $1}'; }

# rc 0 when the commits <dir> holds beyond origin/main provably landed (see the loop below).
wt_repo_landed() { # <dir> <repo> <tickets...as one string>
  local d="$1" r="$2" t all=1
  [ -n "$3" ] || return 1
  for t in $3; do
    if declare -F govern::record_pr_landed >/dev/null 2>&1 && govern::record_pr_landed "$d" "$r" "$t"; then
      return 0
    fi
    declare -F govern::branch_is_landed >/dev/null 2>&1 && govern::branch_is_landed "$d" main "$t" || all=0
  done
  [ "$all" -eq 1 ]
}

reapable=(); kept=()

for wt in "$WORKTREE_BASE"/*/; do
  [ -d "$wt" ] || continue
  wt="${wt%/}"
  slug="$(basename "$wt")"
  printf '\033[2K  checking %s ...\r' "$slug" >&2
  size="$(human "$wt")"
  blockers=""

  # 1. LIVE — any process whose cwd is inside. Checked FIRST and reported even in a dry
  #    run, because a busy worktree is the one case where a human would otherwise reach
  #    for --yes without looking.
  livepids=""
  if declare -F govern::worktree_busy >/dev/null 2>&1; then
    livepids="$(govern::worktree_busy "$wt" | awk '{print $1}' | tr '\n' ' ')"
  fi
  [ -n "$livepids" ] && blockers="$blockers live-session(pids: ${livepids% })"

  # Squash awareness: a squash-merge severs SHA ancestry forever; the commit `worktree:new`
  # branched off is never an ancestor of the squashed merge commit origin/main gains, even though
  # its CONTENT landed byte-for-byte. Without this, a resolved ticket's worktree keeps showing
  # "unmerged" against every sub-repo it touched, for as long as the worktree exists. The tickets
  # come from the worktree's dispatch record (never from its name); the per-repo loop below only
  # downgrades an "unmerged" blocker on a fact that proves the commits landed.
  wt_tickets=""
  if declare -F govern::worktree_tickets >/dev/null 2>&1; then
    wt_tickets="$(govern::worktree_tickets "$slug" | tr '\n' ' ')"
  fi

  # 2/3. Per repo: uncommitted work, and commits not on origin/main. The list is REPOS
  #      *plus the meta worktree root itself* — sizing this loop by the sub-repo name
  #      list alone lets an unpushed meta commit read as clean, and nothing fails.
  for r in "${REPOS[@]}" .; do
    d="$wt/$r"
    [ "$r" = "." ] && d="$wt"
    label="$r"; [ "$r" = "." ] && label="meta"
    # Removal deletes the branch in the main checkout, whether or not this repo's folder is here.
    if n="$(govern::worktree_branch_unsaved "$ROOT/$r" "$label" "$slug" "$d")"; then
      blockers="$blockers unsaved-branch($label:$n)"
    fi
    [ -e "$d/.git" ] || continue
    if ! git -C "$d" rev-parse --git-dir >/dev/null 2>&1; then
      blockers="$blockers unreadable-git($label)"; continue
    fi
    if [ -n "$(git -C "$d" status --porcelain 2>/dev/null)" ]; then
      n="$(git -C "$d" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
      blockers="$blockers uncommitted($label:$n)"
    fi
    # origin/main was refreshed once per repo above. If that fetch failed we cannot judge
    # this repo's ancestry against a trustworthy ref, so it blocks — a stale ref can
    # report an unmerged branch as merged after a force-push.
    case " ${FETCH_FAILED[*]:-} " in
      *" $r "*) blockers="$blockers fetch-failed($label)"; continue ;;
    esac
    if ! git -C "$d" rev-parse --verify -q origin/main >/dev/null 2>&1; then
      blockers="$blockers no-origin-main($label)"; continue
    fi
    ahead="$(git -C "$d" rev-list --count origin/main..HEAD 2>/dev/null)"
    if [ -z "$ahead" ]; then
      blockers="$blockers ancestry-unknown($label)"
    elif [ "$ahead" -gt 0 ]; then
      # Landed when every recorded ticket is resolved and this repo's tree matches origin/main
      # (landed.sh), or when the record's PR for this repo merged carrying exactly this HEAD.
      if wt_repo_landed "$d" "$r" "$wt_tickets"; then
        : # a squash-merge ancestry artifact, not real unlanded work
      else
        blockers="$blockers unmerged($label:$ahead)"
      fi
    fi
  done

  if [ -z "$blockers" ]; then
    reapable+=("$slug|$size")
  else
    kept+=("$slug|$size|${blockers# }")
  fi
done

printf '\033[2K' >&2
echo "worktree base: $WORKTREE_BASE"
echo

if [ "${#kept[@]}" -gt 0 ]; then
  echo "KEEPING (${#kept[@]}):"
  for k in "${kept[@]}"; do
    IFS='|' read -r s sz b <<< "$k"
    printf '  %-24s %6s  %s\n' "$s" "$sz" "$b"
  done
  echo
fi

if [ "${#reapable[@]}" -eq 0 ]; then
  echo "REAPABLE (0): nothing to reclaim."
  # --strip works on the KEPT worktrees, so it still has a job here.
  { [ "$STRIP" -eq 1 ] && [ "${#kept[@]}" -gt 0 ]; } || exit 0
else
  echo "REAPABLE (${#reapable[@]}):"
  for k in "${reapable[@]}"; do
    IFS='|' read -r s sz <<< "$k"
    printf '  %-24s %6s\n' "$s" "$sz"
  done
fi
echo

if [ "$APPLY" -ne 1 ]; then
  echo "dry run: nothing removed. Re-run with:  $ROOT_PM run worktree:reap -- --yes$([ "$STRIP" -eq 0 ] || echo ' --strip')"
  exit 0
fi

rc=0
for k in ${reapable[@]+"${reapable[@]}"}; do
  IFS='|' read -r s sz <<< "$k"
  echo "→ removing $s ($sz)"
  rmlog="$(mktemp)"
  if bash "$MECH/worktree/rm.sh" "$s" >"$rmlog" 2>&1; then
    rm -f "$rmlog"
  else
    # Never swallow the reason: rm.sh carries its own refusals (unpushed commits, dirty
    # tree) and printing only "FAILED" makes a correct refusal look like a bug.
    echo "  FAILED to remove $s — left in place. rm.sh said:" >&2
    sed 's/^/    /' "$rmlog" | tail -10 >&2
    rm -f "$rmlog"
    rc=1
  fi
done

if [ "$STRIP" -eq 1 ] && [ "${#kept[@]}" -gt 0 ]; then
  echo
  for k in "${kept[@]}"; do
    IFS='|' read -r s sz b <<< "$k"
    # Only strip what is idle and clean — build output is regenerable, but a live
    # session's dependency tree is not something to pull out from under it.
    case "$b" in *live-session*|*uncommitted*) continue ;; esac
    echo "→ stripping build output from $s (was $sz)"
    folders=()
    while IFS= read -r -d '' f; do
      folders+=("$f")
    done < <(find "$WORKTREE_BASE/$s" -mindepth 1 -type d \
      \( -name node_modules -o -name .next -o -name dist -o -name target -o -name build \) \
      -prune -print0 2>/dev/null)
    for f in ${folders[@]+"${folders[@]}"}; do
      if ! strip_ok "$f"; then
        echo "  skipped ${f#"$WORKTREE_BASE/$s/"}: holds tracked files, or git cannot say"
        continue
      fi
      # The first check is minutes old by now on a large base; a worker may have moved in since.
      if livepids="$(govern::worktree_busy "$WORKTREE_BASE/$s")"; then
        echo "  stopped: a process is now running inside (pids: $(awk '{printf "%s%s", sep, $1; sep=" "}' <<<"$livepids"))"
        break
      fi
      rm -rf "$f" 2>/dev/null || true
    done
    echo "  now $(human "$WORKTREE_BASE/$s")"
  done
fi

echo
echo "done. worktree base now $(human "$WORKTREE_BASE")"
exit "$rc"
