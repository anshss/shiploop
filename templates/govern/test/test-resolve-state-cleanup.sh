#!/usr/bin/env bash
# #301: landing a ticket removes its per-ticket runtime records — governor/reports/<N>.json,
# governor/agents/<N>/ and the agents' governor/.bg-ledger/<agent-id>.tsv entries. They are
# gitignored, per-machine, keyed to ONE ticket, and dead the moment the booking commits; before
# this they piled up per ticket forever. A ticket that did NOT land keeps everything (refusals
# exit before the cleanup), so a re-run can still consume its report and records.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

RT="$DIR/../resolve-ticket.sh"
LR="$DIR/../land-resolution.sh"
[[ -f "$RT" && -f "$LR" ]] || { echo "SKIP: resolve-ticket.sh or land-resolution.sh not found"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 77; }

TICKET_BODY='# Tickets

## #9 — a ticket with no PR

**Severity:** Medium

Done when: it lands.
'

setup_case() { # sets CASE_T; seeds report + agents dir + bg-ledger for ticket 9
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mk_ws_stub "$t"
  export GOVERN_ALLOW_EMPTY_RESOLVE=1
  mkdir -p "$t/bin/lib" "$t/queue" "$t/governor/reports" "$t/governor/agents/9" "$t/governor/.bg-ledger"
  git -C "$t" init -q -b main
  git -C "$t" config user.email t@t; git -C "$t" config user.name t
  printf '%s' "$TICKET_BODY" > "$t/queue/tickets.md"
  printf 'governor/\n' > "$t/.gitignore"
  cp "$RT" "$t/bin/resolve-ticket.sh"
  cp "$LR" "$t/bin/land-resolution.sh"
  cp "$DIR/../lib/common.sh" "$t/bin/lib/common.sh"
  cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$t/bin/lib/"  # common.sh sources them
  chmod +x "$t/bin"/*.sh
  # the per-ticket runtime records a landed resolve must sweep
  printf '{"status":"resolved"}' > "$t/governor/reports/9.json"
  printf '{"agent_id":"a9a","agent_type":"worker","transcript":"/tmp/a9a.jsonl","ts":1}\n' > "$t/governor/agents/9/a9a.json"
  printf '1700000000\ttask-1\tbash\t\n' > "$t/governor/.bg-ledger/a9a.tsv"
  printf '1700000000\ttask-2\tbash\t\n' > "$t/governor/.bg-ledger/other-agent.tsv"
  git -C "$t" add -A; git -C "$t" commit -qm init
}
run_rt() { # <root> -> combined output
  local t="$1"
  ( cd "$t" && bash "$t/bin/resolve-ticket.sh" 9 </dev/null 2>&1 )
}

# 1. a landed resolve removes the report, the agents dir and the ticket's ledger entries,
#    and leaves OTHER agents' ledger files alone.
setup_case; T1="$CASE_T"
out="$(run_rt "$T1")"; rc=$?
assert_eq "$rc" "0" "1. the resolve lands (prerequisite)"
[[ -f "$T1/governor/reports/9.json" ]] && f=yes || f=no
assert_eq "$f" "no" "1. governor/reports/9.json removed after landing"
[[ -d "$T1/governor/agents/9" ]] && f=yes || f=no
assert_eq "$f" "no" "1. governor/agents/9/ removed after landing"
[[ -f "$T1/governor/.bg-ledger/a9a.tsv" ]] && f=yes || f=no
assert_eq "$f" "no" "1. the ticket's .bg-ledger entry (agent a9a) removed"
[[ -f "$T1/governor/.bg-ledger/other-agent.tsv" ]] && f=yes || f=no
assert_eq "$f" "yes" "1. another agent's .bg-ledger file is untouched"
[[ -d "$T1/governor/agents" ]] && f=yes || f=no
assert_eq "$f" "yes" "1. the governor/agents/ root itself stays"
rm -rf "$T1"

# 2. negative control: a REFUSED resolve (queue dirty before bookkeeping) keeps everything, so
#    the re-run can still read its report.
setup_case; T2="$CASE_T"
printf '\noperator hand-edit\n' >> "$T2/queue/tickets.md"
out="$(run_rt "$T2")"; rc=$?
[[ "$rc" -ne 0 ]] && f=yes || f=no
assert_eq "$f" "yes" "2. the dirty-queue resolve refuses (prerequisite)"
[[ -f "$T2/governor/reports/9.json" ]] && f=yes || f=no
assert_eq "$f" "yes" "2. a refused resolve keeps the report"
[[ -f "$T2/governor/agents/9/a9a.json" ]] && f=yes || f=no
assert_eq "$f" "yes" "2. a refused resolve keeps the agents dir"
[[ -f "$T2/governor/.bg-ledger/a9a.tsv" ]] && f=yes || f=no
assert_eq "$f" "yes" "2. a refused resolve keeps the ledger entries"
rm -rf "$T2"

# 3. saved reports of earlier attempts (reports/<N>.<epoch>.json) go with the ticket that landed, and
#    nothing else does: not another ticket's, not a file whose middle part is not a number.
# These cases stub land-resolution.sh: which flag it gets is asserted in test-resolve-ticket-group.sh.
stub_land() { printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$1/bin/land-resolution.sh"; }
names() { ( cd "$1/governor/reports" && for f in *; do echo "$f"; done | LC_ALL=C sort | paste -sd' ' - ); }
setup_case; T3="$CASE_T"; stub_land "$T3"
for f in 9.1700000001 9.1700000002 9.1700000001x 9.note 90.1700000001 8.1700000001; do echo '{}' > "$T3/governor/reports/$f.json"; done
run_rt "$T3" >/dev/null; rc=$?
assert_eq "$rc/$(names "$T3")" "0/8.1700000001.json 9.1700000001x.json 9.note.json 90.1700000001.json" \
  "3. a landed ticket's archived reports are removed, digits only, no other ticket's touched"
rm -rf "$T3"

# 4. a parked member keeps its archived reports; the member that landed does not.
setup_case; T4="$CASE_T"; stub_land "$T4"
for f in 9.1700000001 10 10.1700000001; do echo '{}' > "$T4/governor/reports/$f.json"; done
echo '{"status":"resolved","tickets":[{"ticket":9,"status":"resolved"},{"ticket":10,"status":"parked"}]}' > "$T4/governor/reports/9.json"
run_rt "$T4" >/dev/null; rc=$?
assert_eq "$rc/$(names "$T4")" "0/10.1700000001.json 10.json" "4. a parked member's saved and archived reports stay"
rm -rf "$T4"

# 5. a ticket kept open by an unmet clause gets another attempt: its earlier reports stay and the one
#    just landed joins them, so nothing is left as reports/9.json for the next resolve to read as new.
setup_case; T5="$CASE_T"; stub_land "$T5"
echo '{"status":"failed"}' > "$T5/governor/reports/9.1700000001.json"
echo '{"status":"resolved","doneWhen":[{"clause":"c","verdict":"not met","evidence":"why not"}]}' > "$T5/governor/reports/9.json"
run_rt "$T5" >/dev/null; rc=$?
assert_eq "$rc/$(names "$T5" | sed -E 's/9\.[0-9]+\.json/A/g')" "0/A A" "5. a ticket kept open keeps the earlier report and archives the landed one"
assert_contains "$(cat "$T5"/governor/reports/9.*.json)" "why not" "5. ...with the evidence for the unmet clause"
rm -rf "$T5"

assert_done
