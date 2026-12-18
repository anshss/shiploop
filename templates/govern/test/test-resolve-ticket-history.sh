#!/usr/bin/env bash
# The history row resolve-ticket.sh writes carries the ticket's own time and turn figures:
#   1. elapsedMs runs from the earliest to the latest entry timestamp across the agent transcripts
#      recorded in governor/agents/<N>/*.json, and turns counts distinct assistant message ids
#      (one response written as two lines counts once);
#   2. pr, prCreatedAt and prMergedAt come from the reported PR and gh's view of it;
#   3. a ticket with no agent record and no PR carries nulls for all five, and its costUsd stays null;
#   4. resolve prints the ticket's cost line from that row, and nothing with the spend component off.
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
assert_done
