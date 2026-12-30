#!/usr/bin/env bash
# post-merge-check.sh: is the tree a merge would PRODUCE still good? resolve-ticket.sh asks this for
# each PR right before it merges it.
#
# Green on its own branch is not green once merged: each PR's CI ran on that PR's own base, so a
# squash-merge can resolve a stacked conflict to the stale side and drop the other PR's lines, and two
# PRs can each be green and break together. No CI run saw that tree. This script builds it, freshly
# fetched origin/main with the PR's head merged in, in a throwaway detached worktree, and runs the
# configured check command there while the PR is still open: a failure means main never sees it.
#
# Usage:  post-merge-check.sh <repo> <pr>
#
# Configuration ("post-merge" in the names is the tree being checked, not when the check runs):
#   GOVERN_POST_MERGE_GATE   1 (default) = gate on; 0 = always pass. Kill switch.
#   GOVERN_POST_MERGE_CMD    the check command, run with cwd = the throwaway checkout of the merged
#                            tree. Empty (default) = nothing to run, so the gate passes with a note.
#                            A fresh checkout has no node_modules: prefer a dependency-free command, or
#                            one that installs or points at its own. HEAD there is origin/main; the
#                            PR's changes are in the index and the files.
#   GOVERN_POST_MERGE_SELECT a selector script's path inside the repo; empty (default) = always the
#                            full check. When the merged tree has that file it runs as
#                            `<selector> --changed <file>` (a .js, .cjs or .mjs file through node,
#                            anything else directly, so it must be executable). <file> lists the paths
#                            the merge changes on origin/main, one per line; the selector prints the
#                            tests to run, one per line. A missing or failing selector means the full
#                            check: failing toward MORE tests is the safe direction.
#   GOVERN_LABS_FILE         export-only: the file holding the selector's output, handed to the check
#                            command. Unset = run everything; set to an empty file = the selector
#                            picked nothing. A command that never reads it is unaffected.
#   GOVERN_ECHO=1            print what would run, touch nothing, exit 0 (dry-run convention).
#   GOVERN_POST_MERGE_CACHE  1 (default) = reuse a recorded PASS for the identical merged tree and the
#                            identical key (check command, selected tests or `full`, env-strip config).
#                            0 = always run, and record nothing. governor/.post-merge-cache/<repo>
#                            (runtime state, gitignored) is an append-only run log, one line per real
#                            run, pass or fail: tree, key hash, epoch, PR, selected test count (or
#                            `full`), rc, seconds. Only an rc 0 line is ever reused; a line that is
#                            corrupt or does not match is ignored.
#   GOVERN_POST_MERGE_CACHE_TTL  seconds a recorded PASS stays reusable. 0 (default) = no expiry: a
#                            PASS answers for one exact tree, and any other merge makes another tree.
#   GOVERN_GATE_ENV_STRIP    comma-separated extra VARIABLE PREFIXES (no spaces, e.g. AWS_,STRIPE_)
#                            stripped from the check command's environment on top of the fixed
#                            GOVERN_/WSP_ strip. A workspace whose own knobs live under another
#                            prefix lists that prefix here.
#
# Child environment: the selector and the check command must judge the merged tree, not the merged tree
# as seen through whatever the calling session exported. Every GOVERN_*/WSP_* variable and every
# GOVERN_GATE_ENV_STRIP prefix is removed from what both receive; this script reads its own knobs from
# the parent environment first. GOVERN_LABS_FILE is the one deliberate handoff.
#
# Exit codes:
#   0   passed (or gate off, or no command configured)
#   7   the check command FAILED on the merged tree: the caller must NOT merge
#   8   no trustworthy merged tree (fetch failure, missing ref, a conflict, a git too old to build one,
#       worktree failure). FAIL-CLOSED: an unverifiable tree never counts as a pass
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"

REPO="${1:?repo required}"
PR="${2:?pr number required}"

pmc_refuse() { # <message>
  echo "[govern ERROR] post-merge-check: $1" >&2
  exit 8
}

if [[ "${GOVERN_POST_MERGE_GATE:-1}" != "1" ]]; then
  govern::log "post-merge-check: GOVERN_POST_MERGE_GATE=0 — gate off, passing"
  exit 0
fi
# Per-repo check command: workspace.sh may define wsp_post_merge_cmd() (a case on the repo name,
# e.g. the meta repo's bash -n sweep vs a sub-repo's test gate); fall back to the global knob.
if declare -F wsp_post_merge_cmd >/dev/null 2>&1; then
  CMD="$(wsp_post_merge_cmd "$REPO")"
else
  CMD="${GOVERN_POST_MERGE_CMD:-}"
fi
if [[ -z "$CMD" ]]; then
  govern::log "post-merge-check: GOVERN_POST_MERGE_CMD empty — gate armed but inert (nothing to run), passing"
  exit 0
fi
[[ "$PR" =~ ^[0-9]+$ ]] || pmc_refuse "'$PR' is not a PR number, so there is no head to merge"

localdir="$(govern::repo_localdir "$REPO")"
[[ -d "$localdir/.git" || -f "$localdir/.git" ]] \
  || pmc_refuse "no checkout of '$REPO' at $localdir to build the merged tree through"

if [[ "${GOVERN_ECHO:-0}" == "1" ]]; then
  printf 'WOULD RUN (check on %s main + PR #%s): %s\n' "$REPO" "$PR" "$CMD"
  exit 0
fi

# GOVERN_GATE_ENV_STRIP entries become a regex alternation and a variable-name filter, so each
# must be a plain identifier prefix. An empty entry (a trailing comma) is dropped; any other
# malformed entry refuses the gate rather than silently stripping nothing.
strip_re='GOVERN_|WSP_'
strip_extra=""
if [[ -n "${GOVERN_GATE_ENV_STRIP:-}" ]]; then
  IFS=',' read -r -a strip_entries <<<"$GOVERN_GATE_ENV_STRIP"
  for strip_entry in ${strip_entries[@]+"${strip_entries[@]}"}; do
    [[ -z "$strip_entry" ]] && continue
    [[ "$strip_entry" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
      || pmc_refuse "GOVERN_GATE_ENV_STRIP entry '$strip_entry' is not a variable-name prefix (letters, digits, underscore; no leading digit); refusing to run the gate with a strip list that would not apply"
    strip_extra="${strip_extra:+$strip_extra|}$strip_entry"
  done
  [[ -n "$strip_extra" ]] && strip_re="$strip_extra|$strip_re"
fi

# The strip as `env -u` arguments, built once and shared by both children (the selector and the check
# command). A malformed name in the environment is skipped rather than misread as an argument.
sargs=()
while IFS= read -r sv; do
  [[ "$sv" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
  sargs+=(-u "$sv")
done < <(env | grep -E "^(${strip_re})" | cut -d= -f1)

tmp="$(mktemp -d "${TMPDIR:-/tmp}/govern-post-merge-check.XXXXXX")"
# The PR head is fetched into a ref of this run's own, removed on exit, so the checkout keeps nothing.
headref="refs/shiploop/merged-tree-check/$PR-$$"
cleanup() {
  git -C "$localdir" worktree remove --force "$tmp/check" >/dev/null 2>&1 || true
  git -C "$localdir" update-ref -d "$headref" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT

# Both ends come from a FRESH fetch: what origin/main and the PR are now, not what this checkout last
# saw. GitHub serves every PR's head at refs/pull/<N>/head, a fork's included.
git -C "$localdir" fetch --quiet origin "+refs/heads/main:refs/remotes/origin/main" \
    "+refs/pull/$PR/head:$headref" >/dev/null 2>&1 \
  || pmc_refuse "fetch of origin main and PR #$PR's head failed for $REPO: cannot verify the merged tree"
sha="$(git -C "$localdir" rev-parse -q --verify "refs/remotes/origin/main^{commit}")" \
  || pmc_refuse "no origin/main ref on $REPO after fetch"
head_sha="$(git -C "$localdir" rev-parse -q --verify "$headref^{commit}")" \
  || pmc_refuse "PR #$PR's head could not be read on $REPO after fetch"

# `merge-tree --write-tree` computes the merge without a commit, a branch or an identity. Merging main
# with itself can only fail when this git does not have it, which would otherwise read as a conflict.
if ! git -C "$localdir" merge-tree --write-tree "$sha" "$sha" >/dev/null 2>&1; then
  pmc_refuse "$(git --version 2>/dev/null || echo 'this git') has no 'merge-tree --write-tree': building the merged tree needs git 2.38 or newer. Upgrade git, or set GOVERN_POST_MERGE_GATE=0 to merge unchecked"
fi
mtrc=0
git -C "$localdir" merge-tree --write-tree "$sha" "$head_sha" >"$tmp/merge.out" 2>"$tmp/merge.err" || mtrc=$?
if [[ "$mtrc" -ne 0 ]]; then
  mt_msg="$(cat "$tmp/merge.out" "$tmp/merge.err")"
  mt_msg="${mt_msg//$'\n'/ }"
  if [[ "$mtrc" -eq 1 ]]; then mt_what="CONFLICTS"; else mt_what="failed (git rc $mtrc)"; fi
  pmc_refuse "merging $REPO#$PR (${head_sha:0:12}) into origin/main (${sha:0:12}) $mt_what, so there is no merged tree to check: ${mt_msg:0:300}"
fi
merged_tree=""
IFS= read -r merged_tree <"$tmp/merge.out" || true
[[ -n "$merged_tree" ]] || pmc_refuse "git printed no merged tree for $REPO#$PR"

git -C "$localdir" worktree add --detach "$tmp/check" "$sha" >/dev/null 2>&1 \
  || pmc_refuse "could not check out origin/main ($sha) for $REPO at $tmp/check"
git -C "$tmp/check" read-tree -u --reset "$merged_tree" >/dev/null 2>&1 \
  || pmc_refuse "could not put the merged tree ($merged_tree) into $tmp/check"

# Test selection (GOVERN_POST_MERGE_SELECT), from what the merge changes on origin/main.
labsfile=""
select="${GOVERN_POST_MERGE_SELECT:-}"
if [[ -n "$select" && -f "$tmp/check/$select" ]]; then
  git -C "$tmp/check" diff --name-only "$sha" "$merged_tree" >"$tmp/changed.txt" 2>/dev/null \
    || pmc_refuse "could not list what PR #$PR changes on $REPO"
  case "$select" in
    *.js|*.cjs|*.mjs) select_cmd=(node "./$select") ;;
    *)                select_cmd=("./$select") ;;
  esac
  if ( cd "$tmp/check" && env ${sargs[@]+"${sargs[@]}"} "${select_cmd[@]}" --changed "$tmp/changed.txt" \
       >"$tmp/labs.txt" 2>"$tmp/select.log" </dev/null ); then
    labsfile="$tmp/labs.txt"
    govern::log "post-merge-check: selected $(grep -c . "$labsfile" || true) test(s) with $select: $(tail -n 1 "$tmp/select.log")"
  else
    govern::log "post-merge-check: selector $select failed; running the full check"
  fi
elif [[ -n "$select" ]]; then
  govern::log "post-merge-check: no $select in $REPO's merged tree; running the full check"
fi

# PASS reuse. Decided after the selection, because the selected tests are what the command runs: a
# selector whose answer changed must not reuse a verdict recorded for a smaller set.
CACHE_ENABLED=1
[[ "${GOVERN_POST_MERGE_CACHE:-1}" != "0" ]] || CACHE_ENABLED=0
cachefile="$GOVERNOR_DIR/.post-merge-cache/$REPO"
key=""
labs_count="full"
if [[ "$CACHE_ENABLED" == "1" ]]; then
  labs_key="full"
  if [[ -n "$labsfile" ]]; then
    labs_key="selected:$(cat "$labsfile")"
    labs_count="$(grep -c . "$labsfile" || true)"
  fi
  key="$(printf '%s\0%s\0%s' "$CMD" "$labs_key" "${GOVERN_GATE_ENV_STRIP:-}" \
    | { shasum -a 256 2>/dev/null || sha256sum 2>/dev/null; } | awk '{print $1}')"
fi
if [[ "$CACHE_ENABLED" == "1" && -s "$cachefile" ]]; then
  now="$(date +%s)"
  ttl="${GOVERN_POST_MERGE_CACHE_TTL:-0}"
  [[ "$ttl" =~ ^[0-9]+$ ]] || ttl=0
  reuse_ts=""
  while read -r c_tree c_key c_ts _c_pr _c_labs c_rc _c_rest; do
    [[ "$c_rc" == "0" && "$c_tree" == "$merged_tree" && "$c_key" == "$key" && "$c_ts" =~ ^[0-9]+$ ]] || continue
    if [[ "$ttl" -gt 0 ]]; then
      (( now - c_ts >= 0 && now - c_ts < ttl )) || continue
    fi
    reuse_ts="$c_ts"
  done <"$cachefile"
  if [[ -n "$reuse_ts" ]]; then
    cached_at="$(date -r "$reuse_ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d "@$reuse_ts" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%ss' "$reuse_ts")"
    govern::log "post-merge-check: reuse PASS on merged tree $merged_tree (recorded at $cached_at)"
    exit 0
  fi
fi

govern::log "post-merge-check: running GOVERN_POST_MERGE_CMD on $REPO main (${sha:0:12}) + PR #$PR (${head_sha:0:12}), merged tree $merged_tree"
stripped_n="$(env | grep -cE "^(${strip_re})" || true)"
govern::log "post-merge-check: sanitized gate child env (stripped $stripped_n var(s) matching ${strip_re})"
run_start="$(date +%s)"
rc=0
(
  cd "$tmp/check"
  if [[ -n "$labsfile" ]]; then
    env ${sargs[@]+"${sargs[@]}"} GOVERN_LABS_FILE="$labsfile" bash -c "$CMD"
  else
    env ${sargs[@]+"${sargs[@]}"} bash -c "$CMD"
  fi
) || rc=$?
if [[ "$CACHE_ENABLED" == "1" ]] && mkdir -p "$(dirname "$cachefile")" 2>/dev/null; then
  now="$(date +%s)"
  printf '%s %s %s %s %s %s %s\n' "$merged_tree" "$key" "$now" "$PR" "$labs_count" "$rc" "$((now - run_start))" \
    >>"$cachefile" 2>/dev/null || true
fi
if [[ "$rc" -ne 0 ]]; then
  govern::log "post-merge-check: FAIL (rc=$rc) on the merged tree of $REPO#$PR: $CMD"
  exit 7
fi
govern::log "post-merge-check: PASS on the merged tree of $REPO#$PR"
exit 0
