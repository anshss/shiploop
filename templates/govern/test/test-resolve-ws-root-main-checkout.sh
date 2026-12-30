#!/usr/bin/env bash
# A resolve started from inside a worker's worktree works on the MAIN checkout: the saved report, the
# history row and the archived report are all there, and nothing is left in the tree the teardown
# removes.
#   1. a resolved report, piped in: the block lands and the row is in the main checkout;
#   2. a failed report saved in the main checkout is found, booked and moved there.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
[[ -f "$DIR/../resolve-ticket.sh" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

R="$(mktemp -d)"; trap 'rm -rf "$R"' EXIT
T="$R/main"; W="$R/worker"
mk_ws_stub "$T"
export GOVERN_ALLOW_EMPTY_RESOLVE=1
mkdir -p "$T/bin/lib" "$T/queue"
git -C "$T" init -q -b main
git -C "$T" config user.email t@t; git -C "$T" config user.name t
printf '# Tickets\n\n## #1, a ticket\n\nDone when: it lands.\n\n---\n\n## #2, another\n\nDone when: it lands.\n' > "$T/queue/tickets.md"
printf 'governor/\n' > "$T/.gitignore"
cp "$DIR/../resolve-ticket.sh" "$DIR/../land-resolution.sh" "$T/bin/"
cp "$DIR/../lib/common.sh" "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/bin/lib/"
git -C "$T" add -A; git -C "$T" commit -qm init
git -C "$T" worktree add -q --detach "$W" 2>/dev/null
mkdir -p "$T/governor/reports" "$W/governor"
from_worktree() { ( cd "$W" && GOVERN_WS_ROOT="$W" bash "$W/bin/resolve-ticket.sh" "$1" 2>&1 ); }

out="$(printf '%s' '{"status":"resolved"}' | from_worktree 1)"
assert_contains "$out" "landed" "1. the resolve lands"
assert_eq "$(grep -c '^## #1' "$T/queue/tickets.md")" "0" "1. the main checkout's block is gone"
assert_eq "$(jq -c '[.ticket, .status]' "$T/governor/ticket-history.jsonl" 2>/dev/null)" '[1,"resolved"]' "1. the row is in the main checkout"
printf '{"status":"failed"}' > "$T/governor/reports/2.json"
from_worktree 2 </dev/null >/dev/null
assert_eq "$(tail -1 "$T/governor/ticket-history.jsonl" | jq -c '[.ticket, .status]')" '[2,"failed"]' "2. a report saved in the main checkout is booked there"
assert_eq "$(ls "$T/governor/reports" | grep -c '^2\.[0-9]*\.json$')" "1" "2. ...and moved there"
assert_eq "$(find "$W/governor" -type f | wc -l | tr -d ' ')" "0" "3. nothing is left in the worktree"
assert_done
