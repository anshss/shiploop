#!/usr/bin/env bash
# Merge a PR IF its repo is auto-mergeable AND CI is green (or VERIFIED checkless). Usage:
# merge-pr.sh <repo> <pr> [<ticket>] [--check]. With a ticket, its dispatch record (worktree/lib/registry.sh)
# supplies the expected base and the worker's branch head. With --check (always the last argument) it
# runs every gate below and merges nothing: 0 means the PR may merge or is already merged, and every
# refusal keeps its code. Exit codes:
#   0 — merged (or already MERGED: an idempotent re-run books as success, logged;
#       or, under GOVERN_ECHO=1, would-merge printed).
#   2: refused, human-merge repo (not on the allowlist; a different account merges).
#   3 — refused: CI is red/pending (not mergeable).
#   4 — refused: CI state UNVERIFIABLE ('error' from await-ci — gh could not confirm CI).
#       Distinct from 3 so the caller can classify it as PARK-worthy (ci-state-unverifiable)
#       rather than a plain failing-check. FAIL-CLOSED: an unverifiable state never merges.
#   5 — refused: PR fails the auto-merge safety guard (external author, fork PR, with
#       GOVERN_MERGE_BRANCH_GUARD=1 a head branch outside GOVERN_MERGE_BRANCH_RE, or a gh lookup
#       error). FAIL-CLOSED: the governor's auto-merge lane MUST NEVER land a PR it didn't itself
#       open. A human can still merge via gh/web — the guard is scoped to THIS auto-merge path only.
#   6 — refused: GOVERN_AUTONOMY is observe/pr-only (trust ladder) — the governor opens PRs but
#       does not auto-merge in this mode. NOT a failure: the PR is left open for a human by design.
#   7: refused, stale PR head. The PR's head commit is not the head of the dispatch record's branch
#       in the worker's worktree: the worker committed after it last pushed, so merging would land
#       the PR without that work. Re-ship from the worktree, then re-run.
#   8: refused, wrong base. The PR targets a branch other than the dispatch record's base (or, when
#       the record names none, the sub-repo's default branch); merging would land it elsewhere.
#   9: refused, CI was refused for an account reason (await-ci 'refused': the failing jobs ran zero
#       steps and left no log, e.g. billing or a spending limit). Not a code failure.
# Exit 4 also covers a base or head that cannot be read back from GitHub: unverifiable never merges.
# GOVERN_ECHO=1 prints instead of running. GOVERN_SKIP_CI=1 skips the green check — pass it
# from a caller (resolve-ticket.sh) that JUST confirmed green with --check, to avoid a second CI poll.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$DIR/lib/common.sh"

REPO="${1:?repo required}"; PR="${2:?pr number required}"; TICKET="${3:-}"
CHECK=0
if [[ "${!#}" == "--check" ]]; then
  CHECK=1
  [[ "$TICKET" != "--check" ]] || TICKET=""
fi

# Already MERGED: success, whoever merged it and whatever this repo's merge mode. A resolve re-run must
# book the resolution, not die at `gh pr merge` or report a merged PR as left open. A failed lookup
# reads as "not known merged", and every gate below stays fail-closed.
_state="$(govern::pr_state "$REPO" "$PR" 2>/dev/null || true)"
if [[ "$_state" == "MERGED" ]]; then
  govern::log "$REPO#$PR is already merged: nothing to merge (idempotent re-run)."
  exit 0
fi

# Trust-ladder gate (GOVERN_AUTONOMY): the first gate on an unmerged PR, fail-closed. Only `auto` (or an
# absent/empty knob, for a workspace.sh predating the ladder — backward compat) lets the governor
# merge. observe/pr-only open PRs but NEVER merge; a human flips GOVERN_AUTONOMY=auto in
# scripts/lib/workspace.sh as trust builds. Exit 6 = refused-by-autonomy (distinct from the CI/guard
# refusals below) so a caller can classify it as "left open by design", not a failure.
if ! govern::automerge_enabled; then
  govern::log "not merging $REPO#$PR — GOVERN_AUTONOMY=$(govern::autonomy): the governor opens PRs but does not auto-merge in this mode. Flip GOVERN_AUTONOMY=auto in scripts/lib/workspace.sh to enable auto-merge."
  exit 6
fi

if ! govern::is_merge_repo "$REPO"; then
  govern::log "refusing to merge $REPO#$PR: human-merge repo, PR-only (other account merges)."
  exit 2
fi

if [[ "${GOVERN_SKIP_CI:-0}" != "1" ]]; then
  # Capture await-ci's token WITHOUT letting its non-zero 'error' exit abort us under set -e;
  # a crash with no token also degrades to 'error' (fail closed — never assume mergeable).
  state="$("$DIR/await-ci.sh" "$REPO" "$PR" 2>/dev/null || true)"
  [[ -n "$state" ]] || state="error"
  # "none" = VERIFIED checkless (CI runs post-merge, e.g. a deploy pipeline) → mergeable
  # (operator decision). Only green or verified-none merge; everything else blocks.
  if [[ "$state" != "green" && "$state" != "none" ]]; then
    govern::log "not merging $REPO#$PR — CI is '$state' (not green/verified-none)."
    [[ "$state" == "error" ]] && exit 4   # UNVERIFIABLE → caller parks (ci-state-unverifiable)
    [[ "$state" == "refused" ]] && exit 9 # account-side refusal → caller parks naming it
    exit 3
  fi
fi

# External-PR safety guard: two always-on fail-closed checks (own author, no forks) plus an opt-in
# third (GOVERN_MERGE_BRANCH_GUARD=1: governor-owned head branch) that fire BEFORE the `gh pr merge`. Runs in echo mode too so a dry-run smoke test still
# exercises the invariant. A block prints the reason token (external-author | fork-pr | bad-branch |
# lookup-failed) so the caller (resolve-ticket.sh) can escalate with a specific cause; exit code 5 is
# the machine signal.
if ! _guard_reason="$(govern::pr_automerge_allowed "$REPO" "$PR")"; then
  govern::log "refusing auto-merge of $REPO#$PR — external-pr-blocked ($_guard_reason). The governor's auto-merge lane only lands PRs it itself opened (own gh login, non-fork). A human can still merge this PR via gh/web; the governor will not."
  exit 5
fi
unset _guard_reason

# The last two gates, right before the merge so they read the PR as it is now: its base and its
# head. The ticket's dispatch record, when there is one, gives the base its worktree was cut from and
# the worker's own checkout of this repo, whose branch head is what the PR must carry.
_rec=""
[[ -n "$TICKET" ]] && _rec="$(govern::ticket_record "$TICKET" 2>/dev/null || true)"

# Base: the record's base, else the sub-repo's default branch. A PR reused from an earlier push can
# target any branch, and merging it there lands the work somewhere no one deploys from.
_want_base=""
[[ -n "$_rec" ]] && _want_base="$(jq -r '.base // ""' <<<"$_rec" 2>/dev/null || true)"
[[ -n "$_want_base" ]] || _want_base="$(govern::subrepo_default_branch "$(govern::repo_localdir "$REPO")")"
set +e; _got_base="$(govern::pr_base_is "$REPO" "$PR" "$_want_base")"; _brc=$?; set -e
case "$_brc" in
  0) : ;;
  1) govern::log "refusing to merge $REPO#$PR: wrong-base: it targets '$_got_base', expected '$_want_base'."
     exit 8 ;;
  *) govern::log "not merging $REPO#$PR: its base branch could not be read from GitHub (PR state UNVERIFIABLE)."
     exit 4 ;;
esac

# Head: the head of the record's branch in the worker's checkout of this repo. No record, or no such
# checkout (a resolve re-run after teardown), leaves nothing to compare against, and says so.
_want_head=""
if [[ -n "$_rec" ]]; then
  _wt_path="$(jq -r '.path // ""' <<<"$_rec" 2>/dev/null || true)"
  _wt_branch="$(jq -r '.branch // ""' <<<"$_rec" 2>/dev/null || true)"
  if [[ -n "$_wt_path" && -n "$_wt_branch" && -e "$_wt_path/$REPO/.git" ]]; then
    _want_head="$(git -C "$_wt_path/$REPO" rev-parse -q --verify "refs/heads/$_wt_branch" 2>/dev/null || true)"
  fi
fi
if [[ -n "$_want_head" ]]; then
  set +e; _got_head="$(govern::pr_head_is "$REPO" "$PR" "$_want_head")"; _hrc=$?; set -e
  case "$_hrc" in
    0) : ;;
    1) govern::log "refusing to merge $REPO#$PR: stale-pr-head: the PR head is ${_got_head:0:12} but the worker's branch '$_wt_branch' in $_wt_path/$REPO is at ${_want_head:0:12}. Re-ship from that worktree (govern:ship), then re-run."
       exit 7 ;;
    *) govern::log "not merging $REPO#$PR: its head commit could not be read from GitHub (PR state UNVERIFIABLE)."
       exit 4 ;;
  esac
elif [[ -n "$TICKET" ]]; then
  govern::log "$REPO#$PR: no worker checkout of $REPO on record for #$TICKET; the PR head is not compared against a worktree."
fi

if [[ "$CHECK" == "1" ]]; then
  govern::log "$REPO#$PR passed every merge gate (check only, not merged)."
  exit 0
fi

# --subject is REQUIRED here, not cosmetic: GitHub's squash-merge of a SINGLE-COMMIT PR defaults
# the merge commit's message to that COMMIT's own subject, not the PR title. The PR-hygiene scrub
# (govern::scrub_pr_ticket_ref, lib/common.sh) can only PATCH the PR's title/body, never the branch
# commit, so a worker whose commit subject still carried the local ticket id leaked it into the
# public repo's history on exactly the single-commit PRs this governor always produces. Building
# the squash subject from the PR title forces the merge message to match what was scrubbed,
# regardless of what the worker put in its commit subject. Best-effort: a lookup failure degrades
# to the pre-fix default (GitHub's own subject choice) rather than blocking the merge, since this
# is a hygiene improvement, never a correctness gate on the merge itself.
#
# --body "" for the same reason: with no body given, GitHub writes every branch commit message into
# the squash commit's body, so a work-in-progress subject naming a local ticket lands in the public
# history even when the subject is clean. An explicit empty body keeps every branch commit message
# out of the merge commit; the PR itself keeps the description. gh sends a body it was handed even
# when that body is empty (its --body flag counts as set once given).
_subject="$(gh pr view "$PR" --repo "$(govern::repo_slug "$REPO")" --json title -q '.title' 2>/dev/null || true)"
cmd=(gh pr merge "$PR" --repo "$(govern::repo_slug "$REPO")" --squash --delete-branch --body "")
if [[ -n "$_subject" ]]; then
  cmd+=(--subject "$_subject")
else
  govern::log "WARN could not read $REPO#$PR's title for an explicit merge subject — squash may inherit the branch commit's subject verbatim"
fi
if [[ "${GOVERN_ECHO:-0}" == "1" ]]; then
  printf 'WOULD RUN: %s\n' "${cmd[*]}"
else
  govern::log "merging $REPO#$PR (squash)"
  "${cmd[@]}"
  # Also delete the LOCAL ticket-<N> branch in the repo's checkout. `gh pr merge --repo X
  # --delete-branch` reliably removes only the remote head when run from outside a clone of X, so
  # a local ticket-<N> branch can survive in the sub-repo (or the meta checkout for harness PRs)
  # and make a later re-run check out the merged branch instead of branching fresh off origin/main.
  #
  # At merge time the worker's worktree almost always still has ticket-<N> CHECKED OUT, so a bare
  # `branch -D` would be a structurally-guaranteed no-op — git refuses to delete a branch that's
  # checked out in a worktree. Cleanup of that case is tied to worktree TEARDOWN (worktree:rm
  # removes the worktree first, THEN deletes the branch). We only `branch -D` here when the branch
  # is NOT checked out in any worktree — i.e. a genuinely-lingering local branch, which is exactly
  # the case where `branch -D` can actually succeed.
  head="$(gh pr view "$PR" --repo "$(govern::repo_slug "$REPO")" --json headRefName -q '.headRefName' 2>/dev/null || true)"
  if [[ -n "$head" ]]; then
    localdir="$(govern::repo_localdir "$REPO")"
    if [[ -d "$localdir/.git" || -f "$localdir/.git" ]] && git -C "$localdir" rev-parse --verify "$head" >/dev/null 2>&1; then
      _wt_list="$(git -C "$localdir" worktree list --porcelain 2>/dev/null)"
      if grep -q "^branch refs/heads/${head}$" <<< "$_wt_list"; then
        : # checked out in a worktree → worktree:rm deletes it on teardown; skip silently (no noise)
      else
        git -C "$localdir" branch -D "$head" >/dev/null 2>&1 \
          && govern::log "deleted lingering local branch $head in $localdir" \
          || govern::log "could not delete local branch $head in $localdir — harmless"
      fi
    fi
  fi
fi
