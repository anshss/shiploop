#!/usr/bin/env bash
# post-merge-check.sh's reuse of a recorded PASS: a PASS answers for one exact merged tree and key.
#   1. by default it is reused whatever its age, because the tree it proved cannot change
#   2. a positive GOVERN_POST_MERGE_CACHE_TTL caps that age
#   3. another merged tree never reuses it, and neither does the same PR once main moved
#   4. GOVERN_POST_MERGE_CACHE=0 always runs and logs nothing
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
export GOVERN_POST_MERGE_CACHE=1   # assert.sh pins it off; it is this file's subject
set +e

GATE="$DIR/../post-merge-check.sh"
[[ -f "$GATE" ]] || { echo "SKIP: post-merge-check.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/governor"
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/pusher" 2>/dev/null
( cd "$T/pusher" && git config user.email t@t && git config user.name t && git checkout -q -B main \
  && echo base > base.txt && git add -A && git commit -qm base && git push -q origin main
  for n in 11 12; do
    git checkout -q -b "pr$n" main && echo "$n" > "file$n" && git add -A && git commit -qm "pr $n" \
      && git push -q origin "HEAD:refs/pull/$n/head"
  done
  git checkout -q main )
git clone -q "$T/origin.git" "$T/alpha" 2>/dev/null

RUNS="$T/runs"; : > "$RUNS"
LOG="$T/governor/.post-merge-cache/alpha"
gate() { # <pr> [VAR=VAL ...] -> rc, out
  local pr="$1"; shift
  out="$(cd "$T" && env GOVERN_POST_MERGE_CMD="echo run >> $RUNS" "$@" bash "$GATE" alpha "$pr" 2>&1)"; rc=$?
}
runs() { wc -l < "$RUNS" | tr -d ' '; }
age_log() { awk -v s="$1" '{ $3 = $3 - s; print }' "$LOG" > "$T/aged" && cp "$T/aged" "$LOG"; }

gate 11
assert_eq "$rc $(runs)" "0 1" "1. the first check runs the command"
gate 11
assert_eq "$rc $(runs)" "0 1" "1. the same merged tree reuses the PASS"
age_log 864000
gate 11
assert_contains "$out" "reuse PASS" "1. a ten-day-old PASS is still reused: no expiry by default"
assert_eq "$rc $(runs)" "0 1" "1. ...without running the command"

gate 11 GOVERN_POST_MERGE_CACHE_TTL=1800
assert_eq "$rc $(runs)" "0 2" "2. a PASS older than a positive TTL runs the command again"
assert_eq "$(wc -l < "$LOG" | tr -d ' ')" "2" "2. ...and appends to the log"
gate 11 GOVERN_POST_MERGE_CACHE_TTL=1800
assert_eq "$rc $(runs)" "0 2" "2. ...and the fresh PASS is reused within it"

gate 12
assert_eq "$rc $(runs)" "0 3" "3. another PR makes another tree and runs"
( cd "$T/pusher" && echo more > more.txt && git add -A && git commit -qm more && git push -q origin main )
gate 11
assert_eq "$rc $(runs)" "0 4" "3. the same PR on a newer main makes another tree and runs"

gate 11 GOVERN_POST_MERGE_CACHE=0
assert_eq "$rc $(runs)" "0 5" "4. the cache off always runs"
assert_eq "$(wc -l < "$LOG" | tr -d ' ')" "4" "4. ...and logs nothing"

assert_done
