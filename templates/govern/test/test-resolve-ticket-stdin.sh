#!/usr/bin/env bash
# Where resolve-ticket.sh gets its report from, by the state of its stdin:
#   1. an open stdin that never sends anything does not block it: after the wait it lands the ticket
#      from governor/reports/<N>.json and says so;
#   2. the same stdin with no saved report is a refusal, not a hang;
#   3. a report piped in after a pause shorter than the wait is used, and wins over the saved one;
#   4. a multi-line report whose later lines come after the wait is read to its end;
#   5. an empty stdin falls straight through to the saved report.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
RT="$DIR/../resolve-ticket.sh"
[[ -f "$RT" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

setup_case() { # <saved report or empty> -> sets CASE_T
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mk_ws_stub "$t" "alpha"
  export GOVERN_ALLOW_EMPTY_RESOLVE=1
  mkdir -p "$t/bin/lib" "$t/queue" "$t/governor/reports"
  git -C "$t" init -q -b main
  git -C "$t" config user.email t@t; git -C "$t" config user.name t
  printf '# Tickets\n\n## #1 — a ticket\n\n**Severity:** Medium\n\nDone when: it lands.\n' > "$t/queue/tickets.md"
  printf 'governor/\n' > "$t/.gitignore"
  cp "$RT" "$DIR/../land-resolution.sh" "$t/bin/"
  cp "$DIR/../lib/common.sh" "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$t/bin/lib/"
  [[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$t/bin/lib/"
  [[ -f "$DIR/../post-merge-check.sh" ]] && cp "$DIR/../post-merge-check.sh" "$t/bin/"
  [[ -z "$1" ]] || printf '%s' "$1" > "$t/governor/reports/1.json"
  chmod +x "$t/bin"/*.sh
  git -C "$t" add -A; git -C "$t" commit -qm init
}
# run_case <wait seconds> <command that feeds stdin> -> CASE_OUT, CASE_RC, CASE_S. The feeder writes to
# a fifo in the background, so a run that stops waiting is not held up by a feeder that keeps it open.
run_case() {
  local t="$CASE_T" fifo="$CASE_T/in" t0 feeder
  mkfifo "$fifo"
  bash -c "$2" > "$fifo" & feeder=$!
  t0=$SECONDS
  CASE_OUT="$( cd "$t" && GOVERN_RESOLVE_STDIN_WAIT_S="$1" bash "$t/bin/resolve-ticket.sh" 1 2>&1 < "$fifo" )"; CASE_RC=$?
  CASE_S=$((SECONDS - t0))
  kill "$feeder" 2>/dev/null; wait "$feeder" 2>/dev/null
}
queued() { grep -c '^## #1 ' "$CASE_T/queue/tickets.md"; }
yes_no() { if "$@"; then echo yes; else echo no; fi; }
OK='{"status":"resolved","prs":[],"lessonPatch":null,"newTickets":[],"doneWhen":[]}'
FAILED='{"status":"failed","prs":[],"escalation":"the saved report was used"}'

setup_case "$OK"; run_case 1 'exec sleep 30'
assert_eq "$(queued)" "0" "1. a silent open stdin: the ticket lands from the saved report"
assert_eq "$(yes_no test "$CASE_S" -lt 25)" "yes" "1. and does not wait for the writer to close (took ${CASE_S}s)"
assert_eq "$(yes_no grep -q 'nothing arrived on stdin' <<<"$CASE_OUT")" "yes" "1. and says it stopped waiting"
rm -rf "$CASE_T"

setup_case ""; run_case 1 'exec sleep 30'
assert_eq "$(yes_no test "$CASE_RC" -ne 0)" "yes" "2. silent stdin and no saved report: refuses"
assert_eq "$(queued)" "1" "2. and leaves the ticket in the queue"
assert_eq "$(yes_no grep -q 'no report on stdin' <<<"$CASE_OUT")" "yes" "2. with the no-report message"
rm -rf "$CASE_T"

setup_case "$FAILED"; run_case 10 "sleep 1; printf '%s' '$OK'"
assert_eq "$(queued)" "0" "3. a report that arrives inside the wait is used, not the saved one"
rm -rf "$CASE_T"

setup_case "$FAILED"; run_case 1 "printf '{\"status\":\"resolved\",\n'; sleep 2; printf '\"prs\":[],\"lessonPatch\":null,\n\"newTickets\":[],\"doneWhen\":[]}\n'"
assert_eq "$(queued)" "0" "4. once the first line is in, a slow multi-line report is read to its end"
rm -rf "$CASE_T"

setup_case "$OK"; run_case 10 'true'
assert_eq "$(queued)" "0" "5. an empty stdin uses the saved report"
assert_eq "$(yes_no test "$CASE_S" -lt 9)" "yes" "5. without waiting (took ${CASE_S}s)"
rm -rf "$CASE_T"

assert_done
