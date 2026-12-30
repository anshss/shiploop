#!/usr/bin/env bash
# A lock that cannot be taken never proceeds degraded, and a landing whose push fails says so in its
# exit code:
#   1. land-resolution.sh, file-ticket.sh, ticket-set.sh and govern::next_ticket_number refuse while
#      a LIVE holder keeps the bookkeep lock: non-zero, the holder named, the queue untouched, and
#      the holder's lock left in place (the refuser never releases a lock it never took)
#   2. land-resolution.sh exits 10 when origin rejects every push of the resolve commit
#   3. file-ticket.sh and ticket-set.sh exit 10 when origin rejects every push, say the edit is
#      UNPUBLISHED, and file-ticket.sh prints no ticket number
# _SUITE_LOCK_TIMEOUT is the test seam that shortens the 60s wait.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
BK="$DIR/../land-resolution.sh"
FT="$DIR/../file-ticket.sh"
TS="$DIR/../ticket-set.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 0; }

QUEUE='# Tickets

## #60 — some ticket

**Severity:** Medium

Done when: it is done.

---
'
report='{"status":"resolved","pr":{"repo":"alpha","number":7},"newTickets":[],"lessonPatch":null}'

# ── 1. a held lock refuses ───────────────────────────────────────────────────────────────────────
T="$(mktemp -d)"; trap 'rm -rf "$T" "${T2:-}"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t && git checkout -q -b main )
printf '%s' "$QUEUE" > "$T/queue/tickets.md"
printf 'governor/\n' > "$T/.gitignore"
git -C "$T" add -A; git -C "$T" commit -qm init
HEAD0="$(git -C "$T" rev-parse HEAD)"

source "$DIR/../lib/lock.sh"
LOCK="$T/governor/.bookkeep.lock"
( govern::_lock_claim "$LOCK" && exec sleep 60 ) & holder=$!
bg_reap "$holder"
for _ in $(seq 1 50); do [[ -s "$LOCK/holder" ]] && break; sleep 0.1; done

out="$( cd "$T" && printf '%s' "$report" | _SUITE_LOCK_TIMEOUT=1 GOVERN_NO_PUSH=1 bash "$BK" 60 2>&1 )"; rc=$?
assert_eq "$([[ "$rc" -ne 0 ]] && echo refused || echo "proceeded rc=$rc")" "refused" "1. land-resolution refuses on a held lock"
assert_contains "$out" "busy" "1. ...saying the lock is busy"
assert_contains "$out" "held by live pid" "1. ...and naming its live holder"
assert_not_contains "$out" "degraded" "1. ...never proceeding degraded"
assert_eq "$(git -C "$T" rev-parse HEAD)" "$HEAD0" "1. no resolve commit was made"
assert_contains "$(cat "$T/queue/tickets.md")" "## #60" "1. the queue block is untouched"
assert_eq "$([[ -d "$LOCK" ]] && echo held || echo released)" "held" "1. the holder's lock is left in place"

out="$( printf 'body\n' | _SUITE_LOCK_TIMEOUT=1 GOVERN_WS_ROOT="$T" GOVERN_NO_PUSH=1 bash "$FT" "a new ticket" Low 2>&1 )"; rc=$?
assert_eq "$([[ "$rc" -ne 0 ]] && echo refused || echo "proceeded rc=$rc")" "refused" "1. file-ticket refuses on a held lock"
assert_not_contains "$(cat "$T/queue/tickets.md")" "a new ticket" "1. ...and appends nothing"
assert_eq "$(git -C "$T" rev-parse HEAD)" "$HEAD0" "1. ...and commits nothing"

out="$( printf 'a new where\n' | _SUITE_LOCK_TIMEOUT=1 GOVERN_WS_ROOT="$T" GOVERN_NO_PUSH=1 bash "$TS" 60 Where 2>&1 )"; rc=$?
assert_eq "$([[ "$rc" -ne 0 ]] && echo refused || echo "proceeded rc=$rc")" "refused" "1. ticket-set refuses on a held lock"
assert_contains "$out" "busy" "1. ...saying the lock is busy"
assert_not_contains "$(cat "$T/queue/tickets.md")" "a new where" "1. ...and writes nothing"
assert_eq "$(git -C "$T" rev-parse HEAD)" "$HEAD0" "1. ...and commits nothing"

n="$( source "$DIR/../lib/common.sh"; set +e; _SUITE_LOCK_TIMEOUT=1 govern::next_ticket_number "$T/queue/tickets.md" 2>/dev/null; echo "rc=$?" )"
assert_eq "$n" "rc=1" "1. next_ticket_number prints no number and returns 1 on a held lock"

kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

# ── 2. a push origin rejects ─────────────────────────────────────────────────────────────────────
T2="$(mktemp -d)"
mk_ws_stub "$T2"
mkdir -p "$T2/queue"
( cd "$T2" && git init -q && git config user.email t@t && git config user.name t && git checkout -q -b main )
printf '%s' "$QUEUE" > "$T2/queue/tickets.md"
printf 'governor/\n' > "$T2/.gitignore"
git -C "$T2" add -A; git -C "$T2" commit -qm init
git init -q --bare "$T2/origin.git"
git -C "$T2" remote add origin "$T2/origin.git"
git -C "$T2" push -q origin main
printf '#!/bin/sh\necho "rejected by test hook" >&2\nexit 1\n' > "$T2/origin.git/hooks/pre-receive"
chmod +x "$T2/origin.git/hooks/pre-receive"

out="$( cd "$T2" && printf '%s' "$report" | GOVERN_NO_PUSH=0 bash "$BK" 60 2>&1 )"; rc=$?
assert_eq "$rc" "10" "2. a resolve commit origin never accepts: land-resolution exits 10"
assert_contains "$out" "push to origin/main failed" "2. ...saying the push failed"
assert_contains "$(git -C "$T2" log -1 --format=%s)" "resolve #60" "2. ...with the resolve commit on local main only"
assert_contains "$(git -C "$T2" show origin/main:queue/tickets.md)" "## #60" "2. origin still carries the block"

# ── 3. file-ticket.sh and ticket-set.sh on a push origin rejects ─────────────────────────────────
# A filing origin never accepts is not a filed ticket: the next dispatch re-verifies against
# origin/main and would read it as missing, so the filer gets a non-zero exit and no number.
out="$( printf 'Where: x\nDone when: y\n' | GOVERN_WS_ROOT="$T2" GOVERN_NO_PUSH=0 bash "$FT" "a filing origin rejects" Low 2>"$T2/ft.err" )"; rc=$?
assert_eq "$rc" "10" "3. file-ticket exits 10 when every push is rejected"
assert_eq "$out" "" "3. ...and prints no ticket number"
assert_contains "$(cat "$T2/ft.err")" "UNPUBLISHED" "3. ...saying the ticket is unpublished"
assert_contains "$(git -C "$T2" log -1 --format=%s)" "a filing origin rejects" "3. ...with the filing committed on local main"
assert_not_contains "$(git -C "$T2" show origin/main:queue/tickets.md)" "a filing origin rejects" "3. origin does not carry it"

n3="$(sed -n 's/^## #\([0-9][0-9]*\) — a filing origin rejects$/\1/p' "$T2/queue/tickets.md")"
out="$( printf 'edited where\n' | GOVERN_WS_ROOT="$T2" GOVERN_NO_PUSH=0 bash "$TS" "$n3" Where 2>&1 )"; rc=$?
assert_eq "$rc" "10" "3. ticket-set exits 10 when every push is rejected"
assert_contains "$out" "UNPUBLISHED" "3. ...saying the edit is unpublished"
assert_contains "$(git -C "$T2" log -1 --format=%s)" "set Where on #$n3" "3. ...with the edit committed on local main"

# The next write that origin accepts publishes the commits left behind.
rm "$T2/origin.git/hooks/pre-receive"
printf 'edited where\n' | GOVERN_WS_ROOT="$T2" GOVERN_NO_PUSH=0 bash "$TS" "$n3" Where >/dev/null 2>&1; rc=$?
assert_eq "$rc" "0" "3. setting the same value once origin accepts again: 0"
assert_contains "$(git -C "$T2/origin.git" show main:queue/tickets.md)" "a filing origin rejects" "3. ...and origin/main now carries the stranded filing"
assert_eq "$(git -C "$T2" rev-parse HEAD)" "$(git -C "$T2/origin.git" rev-parse main)" "3. ...nothing left unpushed"

assert_done
