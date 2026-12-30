#!/usr/bin/env bash
# Ported from the harness regression (scripts/govern/test/test-no-force-push.sh), adapted to the
# single-driver meta-repo template baseline: the governor's meta-repo `main` bookkeeping must push
# FAST-FORWARD-ONLY and must NEVER rewrite already-pushed history (no force-push, no `+refspec`, no
# `--force-with-lease`, no history rewrite of a shared branch).
#
# Why this is load-bearing: `tickets.md` (and any lesson/newTicket appends) live on `origin/main`, and
# an interactive operator session can commit meta files to the SAME `main` alongside a running
# governor. If a govern script ever force-pushed `main`, it would drop an already-pushed commit from
# origin; a concurrent operator's routine `git pull --rebase origin main` then replays those superseded
# commits as fresh duplicate SHAs. The defense is structural: the governor's only `main` push
# (govern::publish_main, which every queue writer calls) is a plain `git push` (ff-only by git's default — a non-ff push is REJECTED,
# never forced), and on rejection it rebases its OWN append-only commit and retries — it never
# rewrites origin.
#
# This test LOCKS that invariant so a future edit that introduces a force-push to a shared branch
# fails here. It proves: (1) no govern mechanism script force-pushes anything; (2) the bookkeep
# main-push path uses a plain `git push origin main:main` (no `+`/`--force`); (3) the rejection path
# rebases the local commit + retries rather than forcing.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
SUITE_GOVERN_DIR="$(cd "$DIR/.." && pwd)"
GOVERN_LIB_DIR="$SUITE_GOVERN_DIR/lib"
LIB_DIR="$(cd "$DIR/../../lib" && pwd)"

# ── 1. No govern mechanism script force-pushes a shared branch ──────────────────────────────────
# Scan the real mechanism scripts (scripts/govern/*.sh + scripts/govern/lib/*.sh + scripts/lib/*.sh).
# Deliberately EXCLUDE the test/ dir — these test files legitimately carry the forbidden patterns as
# string literals (this very file does). Match a `git push` that forces:
#   git push --force / -f / --force-with-lease   |   git push ... +<ref>  (forced refspec)
shopt -s nullglob
SCRIPTS=( "$SUITE_GOVERN_DIR"/*.sh "$GOVERN_LIB_DIR"/*.sh "$LIB_DIR"/*.sh )
violations=""
for f in "${SCRIPTS[@]}"; do
  # strip comments so a comment that merely MENTIONS force-push doesn't trip the guard, then look
  # for a real `git push` carrying a force flag or a `+`-prefixed refspec.
  hit="$(sed 's/#.*$//' "$f" \
    | grep -nE 'git[[:space:]].*push([[:space:]].*)?(--force|--force-with-lease|[[:space:]]-f([[:space:]]|$)|[[:space:]]\+[A-Za-z])' \
    || true)"
  if [[ -n "$hit" ]]; then violations+="$(basename "$f"): $hit"$'\n'; fi
done
assert_eq "$violations" "" "no govern mechanism script force-pushes (no --force / -f / --force-with-lease / +refspec)"

# Also assert no script rewrites a SHARED branch via filter-repo / filter-branch.
filter="$(grep -rnE 'filter-repo|filter-branch' "$SUITE_GOVERN_DIR"/*.sh "$GOVERN_LIB_DIR"/*.sh "$LIB_DIR"/*.sh 2>/dev/null || true)"
assert_eq "$filter" "" "no govern script rewrites history with filter-repo / filter-branch"

# ── 2. Every queue writer publishes through govern::publish_main, whose push is plain ff-only ────
COMMON_CODE="$(sed 's/#.*$//' "$GOVERN_LIB_DIR/common.sh")"
PUSH_MAIN="$(awk '/^govern::push_main\(\)/ { g = 1 } g { print } g && /^}/ { exit }' <<<"$COMMON_CODE")"
assert_contains "$PUSH_MAIN" "push origin main:main" "push_main pushes main via plain ff-only 'git push origin main:main'"
forced="$(grep -E 'push.*main:main' <<<"$PUSH_MAIN" | grep -E '\-\-force|\+main' || true)"
assert_eq "$forced" "" "push_main: the main push carries no --force / +main"
for w in land-resolution file-ticket ticket-set lesson-route externalize-low-tickets escalations-apply-answers; do
  code="$(sed 's/#.*$//' "$SUITE_GOVERN_DIR/$w.sh")"
  assert_contains "$code" "govern::publish_main" "$w publishes through publish_main"
  assert_eq "$(grep -E 'push origin (HEAD|main):main' <<<"$code" || true)" "" "$w pushes main nowhere else"
done

# ── 3. On a REJECTED push the publisher reconciles its OWN commit (rebase-retry), never forces ───
assert_contains "$PUSH_MAIN" "govern::pull_rebase_autostash" "a rejected push rebases the local commit (no force) and retries"
assert_contains "$COMMON_CODE" "pull --rebase origin main" "...with a plain pull --rebase"

assert_done
