#!/usr/bin/env bash
# The history row resolve-ticket.sh writes carries the ticket's own time and turn figures:
#   1. elapsedMs runs from the earliest to the latest entry timestamp across the agent transcripts
#      recorded in governor/agents/<N>/*.json, and turns counts distinct assistant message ids
#      (one response written as two lines counts once);
#   2. pr, prCreatedAt and prMergedAt come from the reported PR and gh's view of it;
#   3. a ticket with no agent record and no PR carries nulls for all five, and its costUsd stays null;
#   4. resolve prints the ticket's cost line from that row, and nothing with the spend component off.
#   5. a report that is not resolved writes its row and moves to reports/<N>.<epoch>.json: read twice it
#      counts once, two attempts count as two, and `attempt` numbers them;
#   6. a group report writes one row per failed or parked member, each with its own status; a member
#      it calls resolved did not land and gets no row;
#   7. an agent's tokens count on one row: a second member of the same worker carries nulls and
#      spendOf, and a retry's row counts the retry's agent alone;
#   8. mode says who did the work, and a row that cannot be written is named with its path.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
RT="$DIR/../resolve-ticket.sh"
[[ -f "$RT" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

setup_case() { # sets CASE_T
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mk_ws_stub "$t" "alpha"
  export GOVERN_ALLOW_EMPTY_RESOLVE=1
  mkdir -p "$t/bin/lib" "$t/queue" "$t/governor/agents/1" "$t/stubbin"
  git -C "$t" init -q -b main
  git -C "$t" config user.email t@t; git -C "$t" config user.name t
  printf '# Tickets\n\n## #1 — a ticket\n\n**Severity:** Medium\n\nDone when: it lands.\n' > "$t/queue/tickets.md"
  printf 'governor/\n' > "$t/.gitignore"
  cp "$RT" "$t/bin/resolve-ticket.sh"
  cp "$DIR/../land-resolution.sh" "$t/bin/land-resolution.sh"
  cp "$DIR/../lib/common.sh" "$t/bin/lib/common.sh"
  cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$t/bin/lib/"  # common.sh sources them
  [[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$t/bin/lib/"
  [[ -f "$DIR/../post-merge-check.sh" ]] && cp "$DIR/../post-merge-check.sh" "$t/bin/"
  printf '#!/usr/bin/env bash\nprintf "green\\n"\n' > "$t/bin/await-ci.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$t/bin/merge-pr.sh"
  chmod +x "$t/bin"/*.sh
  git -C "$t" add -A; git -C "$t" commit -qm init
}

# 1 and 2: two agent transcripts, a reported PR and a gh that answers `pr view`.
# mk_case1 <extra env assignment> -> sets CASE_T, CASE_OUT (resolve's combined output)
mk_case1() {
  setup_case; local T1="$CASE_T"
  local A1="$T1/a1.jsonl" A2="$T1/a2.jsonl"
  {
    echo '{"type":"assistant","timestamp":"2026-12-18T10:00:00.000Z","message":{"id":"m1","model":"x","usage":{"input_tokens":1,"output_tokens":1}}}'
    echo '{"type":"assistant","timestamp":"2026-12-18T10:00:01.000Z","message":{"id":"m1","model":"x","usage":{"input_tokens":1,"output_tokens":1}}}'
    echo '{"type":"assistant","timestamp":"2026-12-18T10:10:00.000Z","message":{"id":"m2","model":"x","usage":{"input_tokens":1,"output_tokens":1}}}'
  } > "$A1"
  echo '{"type":"assistant","timestamp":"2026-12-18T10:41:44.000Z","message":{"id":"m3","model":"x","usage":{"input_tokens":1,"output_tokens":1}}}' > "$A2"
  printf '{"agent_id":"a1","agent_type":"worker","transcript":"%s","ts":1}\n' "$A1" > "$T1/governor/agents/1/a1.json"
  printf '{"agent_id":"a2","agent_type":"worker","transcript":"%s","ts":2}\n' "$A2" > "$T1/governor/agents/1/a2.json"
  cat > "$T1/stubbin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") printf '{"number":7,"state":"MERGED","createdAt":"2026-12-18T10:30:00Z","mergedAt":"2026-12-18T10:50:00Z","headRefName":"ticket-1","headRefOid":"abc","baseRefName":"main","url":"http://pr/7"}\n' ;;
  *) echo "[]" ;;
esac
exit 0
GH
  chmod +x "$T1/stubbin/gh"
  local report='{"status":"resolved","pr":{"repo":"alpha","number":7,"url":"http://pr/7"},"lessonPatch":null,"newTickets":[],"doneWhen":[]}'
  CASE_OUT="$( cd "$T1" && printf '%s' "$report" | env "$@" PATH="$T1/stubbin:$PATH" bash "$T1/bin/resolve-ticket.sh" 1 2>&1 )"
}
mk_case1 SPEND_FIXTURE=1; T1="$CASE_T"
row="$(tail -1 "$T1/governor/ticket-history.jsonl" 2>/dev/null)"
assert_eq "$(jq -r '.status' <<<"$row")" "resolved" "1. the ticket resolved (prerequisite)"
assert_eq "$(jq -r '.elapsedMs' <<<"$row")" "2504000" "1. elapsedMs spans the earliest to the latest timestamp across both transcripts (41m44s)"
assert_eq "$(jq -r '.turns' <<<"$row")" "3" "1. turns counts distinct message ids (m1 twice, m2, m3)"
assert_eq "$(jq -r '.pr' <<<"$row")" "7" "2. pr is the reported PR number"
assert_eq "$(jq -r '.prCreatedAt' <<<"$row")" "2026-12-18T10:30:00Z" "2. prCreatedAt comes from gh"
assert_eq "$(jq -r '.prMergedAt' <<<"$row")" "2026-12-18T10:50:00Z" "2. prMergedAt comes from gh"
assert_eq "$(jq -r '.costUsd' <<<"$row")" "null" "1. costUsd stays null"
assert_contains "$CASE_OUT" "#1 cost: 6 tokens, 41.7 min worker, 20 min CI wait, 0 retries" "4. resolve prints the ticket's cost line from the row it just wrote"
rm -rf "$T1"
mk_case1 SHIPLOOP_SPEND_AWARENESS=0; T1="$CASE_T"
assert_eq "$(printf '%s\n' "$CASE_OUT" | grep -c 'cost:')" "0" "4. with the spend component off resolve prints no cost line"
assert_eq "$(tail -1 "$T1/governor/ticket-history.jsonl" | jq -r '.elapsedMs')" "2504000" "4. the history row is still widened with the component off"
rm -rf "$T1"

# 3: no agent record, no PR
setup_case; T2="$CASE_T"
rmdir "$T2/governor/agents/1"
( cd "$T2" && printf '%s' '{"status":"resolved","lessonPatch":null,"newTickets":[]}' | bash "$T2/bin/resolve-ticket.sh" 1 >/dev/null 2>&1 )
row="$(tail -1 "$T2/governor/ticket-history.jsonl" 2>/dev/null)"
assert_eq "$(jq -r '[.elapsedMs, .turns, .pr, .prCreatedAt, .prMergedAt] | map(. == null) | all' <<<"$row")" "true" "3. a ticket with no agent record and no PR carries null for all five"
assert_eq "$(jq -r 'has("elapsedMs") and has("turns") and has("pr")' <<<"$row")" "true" "3. the keys are present, not absent"
rm -rf "$T2"

# ── 5 to 8 ───────────────────────────────────────────────────────────────────────────────────────
rt() { # <root> <N> [report on stdin, else none] -> combined output
  if [[ -n "${3:-}" ]]; then ( cd "$1" && printf '%s' "$3" | bash "$1/bin/resolve-ticket.sh" "$2" 2>&1 )
  else ( cd "$1" && bash "$1/bin/resolve-ticket.sh" "$2" </dev/null 2>&1 ); fi
}
rows() { jq -c "$2" "$1/governor/ticket-history.jsonl" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
archived() { find "$1/governor/reports" -name "$2.[0-9]*.json" 2>/dev/null | wc -l | tr -d ' '; }
dispatched() { # <root> <N>...: a dispatch record per ticket, an hour old
  local r="$1" at n; shift
  mkdir -p "$r/scripts/worktree/lib" "$r/scripts/govern/lib" "$r/.worktrees"
  cp "$DIR/../../worktree/lib/registry.sh" "$r/scripts/worktree/lib/"
  cp "$DIR/../lib/lock.sh" "$r/scripts/govern/lib/"
  at="$(jq -nr 'now - 3600 | floor | todate')"
  for n in "$@"; do jq -nc --argjson n "$n" --arg at "$at" --arg r "$r" '{($n | tostring): {ticket: $n, primary: $n, worktree: "t\($n)", path: "\($r)/wt/t\($n)", createdAt: $at}}'; done \
    | jq -s '{slots: [], tickets: add}' > "$r/.worktrees/registry.json"
}
FAILED='{"status":"failed","escalation":{"reason":"tests stay red"}}'

setup_case; T="$CASE_T"; mkdir -p "$T/governor/reports"; dispatched "$T" 1
printf '%s' "$FAILED" > "$T/governor/reports/1.json"
out="$(rt "$T" 1)"; rc=$?
assert_eq "$rc" "2" "5. a failed report still exits 2"
assert_eq "$(rows "$T" '[.ticket, .status, .attempt]')" '[1,"failed",1]' "5. ...after writing its row"
assert_eq "$([[ -e "$T/governor/reports/1.json" ]] && echo kept || echo moved) $(archived "$T" 1)" "moved 1" "5. ...and moving the saved report aside"
printf '%s\n' "$FAILED" > "$T/governor/reports/1.json"   # the same worker stopped again
rt "$T" 1 >/dev/null; rt "$T" 1 "$FAILED" >/dev/null
assert_eq "$(rows "$T" .status)" '"failed"' "5. the same report saved again, then piped in, counts once"
assert_eq "$([[ -e "$T/governor/reports/1.json" ]] && echo kept || echo moved) $(archived "$T" 1)" "moved 1" "5. ...and leaves one copy"
rt "$T" 1 '{"status":"parked"}' >/dev/null
assert_eq "$(rows "$T" '[.status, .attempt]')" '["failed",1] ["parked",2]' "5. another outcome is another row, attempt 2"
rm -rf "$T"
setup_case; T="$CASE_T"; mkdir -p "$T/governor/reports"
rt "$T" 1 "$FAILED" >/dev/null
assert_eq "$(rows "$T" .status) $(archived "$T" 1)" '"failed" 1' "5. a report only piped in is saved beside its row"
rm -rf "$T"

setup_case; T="$CASE_T"; mkdir -p "$T/governor/reports"; dispatched "$T" 1 2 3 4
G='{"status":"parked","tickets":[{"ticket":1,"status":"failed"},{"ticket":2,"status":"parked"},{"ticket":3,"status":"resolved"},{"ticket":4}],"prs":[{"repo":"alpha","number":7,"url":"http://pr/7"}]}'
for n in 1 2 3 4; do printf '%s' "$G" > "$T/governor/reports/$n.json"; done
out="$(rt "$T" 1)"
assert_eq "$(rows "$T" '[.ticket, .status]')" '[1,"failed"] [2,"parked"] [4,"parked"]' "6. one row per member with its own status, the report's when it has none"
assert_contains "$out" "#3 is reported resolved" "6. the member that did not land is named"
assert_contains "$out" "NOT landed, no history row. PRs: http://pr/7. Report: $(ls "$T"/governor/reports/3.[0-9]*.json)." "6. ...with its PR and where its report is"
rt "$T" 2 >/dev/null
assert_eq "$(rows "$T" .ticket | wc -w | tr -d ' ')" "3" "6. a second member's copy of the report adds no row"
printf '# Tickets\n\n## #3 — a member\n\nDone when: it lands.\n' > "$T/queue/tickets.md"; git -C "$T" commit -qam member
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/stubbin/gh"; chmod +x "$T/stubbin/gh"
land="$(sed -n 's/.*To land #3 alone: \(.*\) | npm run govern:resolve -- 3$/\1/p' <<<"$out")"
out="$(PATH="$T/stubbin:$PATH" rt "$T" 3 "$(eval "$land")")"; rc=$?
assert_eq "$rc" "0" "6. the printed command lands that member"
assert_eq "$(rows "$T" '[.ticket, .status]')" '[1,"failed"] [2,"parked"] [4,"parked"] [3,"resolved"]' "6. ...and adds exactly one row, resolved, for it alone"
rm -rf "$T"

agent() { # <root> <ticket> <id> <ts> <tokens>
  mkdir -p "$1/governor/agents/$2"
  printf '{"type":"assistant","timestamp":"2026-12-18T10:0%s:00Z","message":{"id":"%s","model":"m","usage":{"input_tokens":%s,"output_tokens":0}}}\n' "$4" "$3" "$5" > "$1/$3.jsonl"
  jq -nc --arg i "$3" --arg t "$1/$3.jsonl" --argjson ts "$4" '{agent_id: $i, agent_type: "worker", transcript: $t, ts: $ts}' > "$1/governor/agents/$2/$3.json"
}
setup_case; T="$CASE_T"; dispatched "$T" 1 2
agent "$T" 1 g1 1 100; agent "$T" 2 g1 1 100
rt "$T" 1 '{"status":"failed","tickets":[{"ticket":1,"status":"failed"},{"ticket":2,"status":"failed"}]}' >/dev/null
assert_eq "$(rows "$T" '[.ticket, .tokens.total, .spendOf, .mode]')" '[1,100,null,"worker"] [2,null,1,"worker"]' "7. one worker, two tickets: the second row points at the first"
agent "$T" 1 g2 2 40
rt "$T" 1 '{"status":"resolved"}' >/dev/null
assert_eq "$(rows "$T" 'select(.status == "resolved") | [.tokens.total, .spendOf, .agentIds, .attempt]')" '[40,null,["g2"],2]' "7. a retry's row counts the retry's agent alone"
rm -rf "$T"

setup_case; T="$CASE_T"; rmdir "$T/governor/agents/1"
rt "$T" 1 '{"status":"resolved"}' >/dev/null
assert_eq "$(rows "$T" '[.mode, .spendOf]')" '["direct",null]' "8. no agent record: the session did it"
rm -rf "$T"
setup_case; T="$CASE_T"; mkdir -p "$T/governor/ticket-history.jsonl" "$T/governor/reports"
printf '%s' "$FAILED" > "$T/governor/reports/1.json"
out="$(rt "$T" 1)"
assert_contains "$out" "could not append the 'failed' row to $T/governor/ticket-history.jsonl" "8. a row that cannot be written is named with its path"
assert_eq "$([[ -e "$T/governor/reports/1.json" ]] && echo kept || echo moved)" "kept" "8. ...and its report stays to be booked later"
out="$(rt "$T" 1 '{"status":"resolved"}')"; rc=$?
assert_eq "$rc" "0" "8. a resolve still lands without its row"
assert_contains "$out" "could not append the 'resolved' row" "8. ...and says the row is missing"
rm -rf "$T"
assert_done
