#!/usr/bin/env bash
# resolve-ticket.sh's handling of merge-pr.sh's newest refusals, each named on stderr:
#   rc 9 (GitHub refused the CI jobs before they ran: billing, a spending limit) PARKS the ticket,
#        exit 3, history row "parked", and is never worded as red CI;
#   rc 7 (stale-pr-head) and rc 8 (wrong-base) refuse like any not-known-good PR, exit 5.
# And land-resolution.sh's exit 10 (resolve commit not pushed) surfaces as resolve's exit 16.
# Nothing lands and the queue block survives. Hermetic: merge-pr.sh is a stub.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

RT="$DIR/../resolve-ticket.sh"
[[ -f "$RT" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" 2>/dev/null || true
mkdir -p "$T/bin/lib" "$T/queue"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

cp "$RT" "$T/bin/resolve-ticket.sh"
cp "$DIR/../lib/common.sh" "$T/bin/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/bin/lib/"  # common.sh sources them
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$T/bin/lib/"
# A merged PR runs the post-merge gate next; the real script with no check command passes.
cp "$DIR/../post-merge-check.sh" "$T/bin/"

LANDED="$T/landed.log"
cat > "$T/bin/land-resolution.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf 'landed %s\n' "${1:-}" >> "$LANDED_LOG"
exit "${LAND_RC:-0}"
STUB
cat > "$T/bin/await-ci.sh" <<'STUB'
#!/usr/bin/env bash
printf 'green\n'
exit 0
STUB
# merge-pr.sh's exit codes, chosen per PR number: 9 = CI refused for an account reason,
# 7 = stale PR head, 8 = wrong base. Records the ticket argument resolve passes.
cat > "$T/bin/merge-pr.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$MERGE_ARGS_LOG"
case "$2" in 101) exit 9 ;; 102) exit 7 ;; 103) exit 8 ;; esac
exit 0
STUB
chmod +x "$T/bin"/*.sh
export LANDED_LOG="$LANDED" MERGE_ARGS_LOG="$T/merge-args.log"
mkdir -p "$T/governor"
landed_count() { [[ -f "$LANDED" ]] || { echo 0; return 0; }; tr -cd '\n' < "$LANDED" | wc -c | tr -d ' '; }

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #1 — high one

**Severity:** High

Done when: x.

---
TIX
( cd "$T" && git add -A && git commit -qm init )

run() { # <pr-number> -> sets rc, out
  : > "$LANDED"
  out="$( cd "$T" && printf '{"status":"resolved","pr":{"repo":"alpha","number":%s,"url":"u"},"prs":[]}' "$1" \
          | bash "$T/bin/resolve-ticket.sh" 1 2>&1 )"; rc=$?
}

run 101
assert_eq "$rc" "3" "account-side CI refusal (merge-pr rc=9) PARKS the ticket: exit 3"
assert_contains "$out" "ci-refused-account" "the refusal is named, not reported as red CI"
assert_contains "$out" "billing" "...and says what kind of refusal it is"
assert_not_contains "$out" "CI is red" "it is never worded as a red CI"
assert_eq "$(landed_count)" "0" "nothing lands"
assert_eq "$(tail -1 "$T/governor/ticket-history.jsonl" | jq -r '.status')" "parked" "the history row records the ticket as parked"
assert_contains "$(cat "$T/merge-args.log")" "alpha 101 1" "resolve hands merge-pr.sh the ticket number, so it can read the dispatch record"

run 102
assert_eq "$rc" "5" "stale PR head (merge-pr rc=7) is a refusal: exit 5"
assert_contains "$out" "stale-pr-head" "the stale head is reported by name"

run 103
assert_eq "$rc" "5" "wrong base (merge-pr rc=8) is a refusal: exit 5"
assert_contains "$out" "wrong-base" "the wrong base is reported by name"
assert_eq "$(grep -c '^## #' "$T/queue/tickets.md")" "1" "the ticket block survives every refusal"

# land-resolution.sh's exit 10 (the resolve commit could not be pushed) is its own exit, 16.
export LAND_RC=10
run 104
unset LAND_RC
assert_eq "$rc" "16" "a landing whose push failed: resolve exits 16"
assert_contains "$out" "push to origin/main failed" "...and says origin still shows the ticket open"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# Every gate before the first merge, with the REAL merge-pr.sh, await-ci.sh and post-merge-check.sh.
# `gh` is a stand-in GitHub with state: one directory per PR, and a merge that really squashes onto
# the repo's origin. api is the backend and merges first, alpha is the frontend.
# ══════════════════════════════════════════════════════════════════════════════════════════════
export GOVERN_CI_NONE_GRACE=0 GOVERN_CI_ERR_MAX=1 GOVERN_CI_MAX_TRIES=1
RT_DIR="$DIR/.."
mk_world() { # a fresh workspace on main, two repos with one open green PR each: api#1 and alpha#2
  E="$(mktemp -d)"; E="$(cd "$E" && pwd -P)"
  mk_ws_stub "$E" "api,alpha"
  mkdir -p "$E/bin/lib" "$E/gh" "$E/queue" "$E/governor" "$E/scripts/worktree/lib" "$E/scripts/govern/lib" "$E/.worktrees"
  cp "$RT_DIR/resolve-ticket.sh" "$RT_DIR/merge-pr.sh" "$RT_DIR/await-ci.sh" "$RT_DIR/post-merge-check.sh" "$E/bin/"
  cp "$RT_DIR/lib/common.sh" "$RT_DIR/lib/lock.sh" "$RT_DIR/lib/facts.sh" "$RT_DIR/lib/tickets.sh" "$E/bin/lib/"
  cp "$RT_DIR/lib/lock.sh" "$RT_DIR/lib/facts.sh" "$RT_DIR/lib/tickets.sh" "$E/scripts/govern/lib/"
  cp "$RT_DIR/../worktree/lib/registry.sh" "$E/scripts/worktree/lib/"
  cp "$T/bin/land-resolution.sh" "$E/bin/"
  cat > "$E/bin/gh" <<'GH'
#!/usr/bin/env bash
slug=""; prev=""; head=""
for a in "$@"; do
  [[ "$prev" == "--repo" ]] && slug="${a##*/}"
  [[ "$prev" == "--head" ]] && head="$a"
  prev="$a"
done
d="$GH_STATE/$slug-${3:-}"
view() { # <dir>
  jq -nc --arg n "${1##*-}" --arg s "$(cat "$1/state")" --arg h "$(cat "$1/head")" --arg b "$(cat "$1/branch")" \
    '{number: ($n|tonumber), state: $s, mergedAt: (if $s == "MERGED" then "2026-01-01T00:00:00Z" else null end),
      createdAt: "2026-01-01T00:00:00Z", headRefName: $b, headRefOid: $h, baseRefName: "main", url: ("u" + $n), title: "t"}'
}
case "$1 $2" in
  "pr view")
    [[ -d "$d" ]] || exit 1
    case "$*" in *"-q .title"*) echo t ;; *"-q .headRefName"*) cat "$d/branch" ;; *) view "$d" ;; esac ;;
  "pr list") for x in "$GH_STATE/$slug"-*; do
      if [[ -d "$x" && "$(cat "$x/branch")" == "$head" ]]; then view "$x"; fi
    done | jq -sc . ;;
  "pr checks") printf '[{"name":"t","bucket":"%s"}]' "$(cat "$d/ci")" ;;
  "pr merge")
    [[ -f "$d/merge-fails" ]] && { echo "merge refused" >&2; exit 1; }
    ( cd "$GH_STATE/../push-$slug" && git fetch -q origin && git checkout -q -B main origin/main \
      && git merge -q --squash "$(cat "$d/head")" && git commit -qm "squash #$3" && git push -q origin main ) >/dev/null 2>&1 || exit 1
    echo MERGED > "$d/state" ;;
  *) exit 1 ;;
esac
GH
  chmod +x "$E/bin"/*
  local r n=0
  for r in api alpha; do
    n=$((n+1))
    git init -q --bare -b main "$E/origin-$r.git"
    git clone -q "$E/origin-$r.git" "$E/push-$r" 2>/dev/null
    ( cd "$E/push-$r" && git config user.email t@t && git config user.name t && git checkout -q -B main \
      && echo base > base.txt && git add -A && git commit -qm base && git push -q origin main \
      && git checkout -q -b ticket-1 && echo "$r" > "change-$r" && git add -A && git commit -qm change \
      && git push -q origin "HEAD:refs/pull/$n/head" && git checkout -q main )
    git clone -q "$E/origin-$r.git" "$E/$r" 2>/dev/null
    mkdir -p "$E/gh/$r-$n"
    echo OPEN > "$E/gh/$r-$n/state"; echo pass > "$E/gh/$r-$n/ci"; echo ticket-1 > "$E/gh/$r-$n/branch"
    git -C "$E/push-$r" rev-parse ticket-1 > "$E/gh/$r-$n/head"
  done
  cp "$T/queue/tickets.md" "$E/queue/tickets.md"
  printf '/*\n!/queue/\n!/tracked.txt\n!/.gitignore\n' > "$E/.gitignore"
  ( cd "$E" && git init -q -b main && git config user.email t@t && git config user.name t \
    && echo root > tracked.txt && git add -A && git commit -qm init )
}
BOTH='"prs":[{"repo":"api","number":1,"url":"u1"},{"repo":"alpha","number":2,"url":"u2"}]'
go() { # <report-fields> [resolve flags / VAR=VAL ...] -> rc, out
  local fields="$1" a flags=() vars=(A=1); shift
  for a in "$@"; do case "$a" in --*) flags+=("$a") ;; *) vars+=("$a") ;; esac; done
  : > "$LANDED"
  out="$( cd "$E" && printf '{"status":"resolved",%s}' "$fields" | env PATH="$E/bin:$PATH" GH_STATE="$E/gh" "${vars[@]}" \
          bash "$E/bin/resolve-ticket.sh" 1 ${flags[@]+"${flags[@]}"} 2>&1 )"; rc=$?
}
states() { echo "api=$(cat "$E/gh/api-1/state") alpha=$(cat "$E/gh/alpha-2/state")"; }

# A. a red backend holds the green frontend back, whichever comes first
mk_world; echo fail > "$E/gh/api-1/ci"
go "$BOTH"
assert_eq "$rc $(states) landed=$(landed_count)" "5 api=OPEN alpha=OPEN landed=0" "A. backend red, frontend green: nothing merges"
assert_contains "$out" "api#1 refused: CI is red" "A. ...the red PR is named"
assert_contains "$out" "Nothing was merged" "A. ...and the refusal says nothing was merged"
echo pass > "$E/gh/api-1/ci"; echo fail > "$E/gh/alpha-2/ci"
go "$BOTH"
assert_eq "$rc $(states)" "5 api=OPEN alpha=OPEN" "A. backend green, frontend red: nothing merges either"
echo pass > "$E/gh/alpha-2/ci"
go "$BOTH"
assert_eq "$rc $(states) landed=$(landed_count)" "0 api=MERGED alpha=MERGED landed=1" "A. both green: both merge and the ticket lands"
rm -rf "$E"

# B. the merged-tree check fails: that PR stays open, and so does everything after it
mk_world
go "$BOTH" GOVERN_POST_MERGE_CMD='! test -f change-api'
assert_eq "$rc $(states) landed=$(landed_count)" "5 api=OPEN alpha=OPEN landed=0" "B. a failed merged-tree check leaves that PR open and merges nothing after it"
assert_contains "$out" "Nothing was merged" "B. ...and says nothing was merged"
go "$BOTH" GOVERN_POST_MERGE_CMD='! test -f change-alpha'
assert_eq "$rc $(states) landed=$(landed_count)" "5 api=MERGED alpha=OPEN landed=0" "B. a failure on the second PR stops there"
assert_contains "$out" "merged by this run: api#1" "B. ...lists what merged"
assert_contains "$out" "not merged: alpha#2" "B. ...and what did not"
assert_not_contains "$out" "Nothing was merged" "B. ...and does not claim that nothing was merged"

# C. the second run after that partial landing
echo fail > "$E/gh/alpha-2/ci"
go "$BOTH"
assert_eq "$rc" "5" "C. a refusal on the second run"
assert_contains "$out" "already merged before this run: api#1" "C. ...names the PR the first run merged"
assert_not_contains "$out" "Nothing was merged" "C. ...and does not claim that nothing was merged"
echo pass > "$E/gh/alpha-2/ci"
go "$BOTH" GOVERN_POST_MERGE_CMD="echo run >> $E/runs"
assert_eq "$rc $(states) landed=$(landed_count)" "0 api=MERGED alpha=MERGED landed=1" "C. a clean second run books the ticket"
assert_contains "$out" "api#1(merged) alpha#2(merged)" "C. ...with both PRs recorded as merged"
assert_eq "$(wc -l < "$E/runs" | tr -d ' ')" "1" "C. ...and checks only the PR that was still open"
rm -rf "$E"

# D. a check command that reads stdin must not swallow the PRs still to come
mk_world
go "$BOTH" GOVERN_POST_MERGE_CMD='cat >/dev/null'
assert_eq "$rc $(states) landed=$(landed_count)" "0 api=MERGED alpha=MERGED landed=1" "D. a check command that runs cat still leaves both PRs handled"
rm -rf "$E"

# E. a needed migration under GOVERN_AUTONOMY=auto
mk_world
MIG="$BOTH"',"migration":{"needed":true,"destructive":false,"name":"add_x"}'
go "$MIG" GOVERN_AUTONOMY=auto
assert_eq "$rc $(states) landed=$(landed_count)" "6 api=OPEN alpha=OPEN landed=0" "E. a needed migration merges nothing"
assert_contains "$out" "needs a prod migration (add_x): apply it by hand, then re-run with --migration-applied. Nothing was merged." "E. ...with the one message"
go "$MIG" --migration-applied GOVERN_AUTONOMY=auto
assert_eq "$rc $(states) landed=$(landed_count)" "0 api=MERGED alpha=MERGED landed=1" "E. --migration-applied then merges and lands"
rm -rf "$E"

# F. a main checkout that is not on main, with and without a merge
mk_world; git -C "$E" checkout -q -b feature
go "$BOTH"
assert_eq "$rc $(states) landed=$(landed_count)" "18 api=OPEN alpha=OPEN landed=0" "F. the main checkout on another branch refuses with 18"
go "$BOTH" --no-merge
assert_eq "$rc landed=$(landed_count)" "18 landed=0" "F. ...with --no-merge too"
rm -rf "$E"

# G. a report that names no PR, and the PR on the ticket's branch was merged by hand
mk_world
mkdir -p "$E/wt/t1"; git clone -q "$E/push-api" "$E/wt/t1/api" 2>/dev/null; git -C "$E/wt/t1/api" checkout -q ticket-1
jq -n --arg root "$E" '{slots: {"0": {name: "__main__", path: $root}, "1": {name: "t1", path: ($root + "/wt/t1")}}, nextSlot: 2,
  tickets: {"1": {ticket: 1, primary: 1, worktree: "t1", path: ($root + "/wt/t1"), branch: "ticket-1", base: "", prs: []}}}' > "$E/.worktrees/registry.json"
rm -rf "$E/gh/alpha-2"; echo MERGED > "$E/gh/api-1/state"
NO_TEARDOWN=GOVERN_WORKTREE_CMD=true
go '"prs":[]' "$NO_TEARDOWN"
assert_eq "$rc landed=$(landed_count)" "0 landed=1" "G. a merged PR found on the ticket's branch counts as the work: it lands"
assert_contains "$out" "api#1(merged)" "G. ...and is recorded"
go '"prs":[]' --no-merge "$NO_TEARDOWN"
assert_eq "$rc landed=$(landed_count)" "0 landed=1" "G. ...with --no-merge too"
echo 0000000000000000000000000000000000000000 > "$E/gh/api-1/head"
go '"prs":[]' --no-merge "$NO_TEARDOWN"
assert_eq "$rc landed=$(landed_count)" "11 landed=0" "G. a merged PR with another head is not this work: refused as empty"
rm -rf "$E"

# H. the merge itself fails after every gate passed
mk_world; touch "$E/gh/alpha-2/merge-fails"
go "$BOTH"
assert_eq "$rc $(states) landed=$(landed_count)" "5 api=MERGED alpha=OPEN landed=0" "H. a merge GitHub refuses stops the run and lands nothing"
assert_contains "$out" "merged by this run: api#1" "H. ...and lists what merged"
rm -rf "$E"

# I. the root-scope pick conflicts after the PRs merged; the fixed re-run books the ticket
mk_world
( cd "$E" && git checkout -q -b scratch && echo theirs > tracked.txt && git commit -qam theirs && git checkout -q main \
  && echo ours > tracked.txt && git commit -qam ours )
ROOTS="$BOTH"',"rootScope":{"worktree":"t1","commits":["'"$(git -C "$E" rev-parse scratch)"'"]}'
go "$ROOTS"
assert_eq "$rc $(states) landed=$(landed_count)" "10 api=MERGED alpha=MERGED landed=0" "I. a conflicting root commit exits 10 after the merges"
assert_contains "$out" "these PRs are already merged: api#1, alpha#2. A re-run is safe" "I. ...lists the merged PRs and says a re-run is safe"
( cd "$E" && echo root > tracked.txt && git commit -qam "make room" )
go "$ROOTS"
assert_eq "$rc $(states) landed=$(landed_count)" "0 api=MERGED alpha=MERGED landed=1" "I. once the conflict is gone the re-run picks it and books the ticket"
assert_eq "$(cat "$E/tracked.txt")" "theirs" "I. ...with the root commit on main"
rm -rf "$E"

assert_done
