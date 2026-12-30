#!/usr/bin/env bash
# lib/facts.sh owns each fact the scripts read about a PR, its CI, a worktree or a ticket. Unit-level:
#   1. pr_state is squash-aware (a merge time decides), and a failed lookup is "unknown", never a state
#   2. pr_head_is / pr_base_is: match, mismatch (prints what GitHub has), unverifiable
#   3. branch_prs: one query, exact head match, normalized state
#   4. ci_state: buckets first; a pending check whose check run carries a conclusion and completed_at
#      is finished with that conclusion; one without a conclusion stays pending; a failed job with zero
#      steps and no log is `refused`, unless a real failure sits beside it
#   5. await-ci.sh: that pending-but-concluded check is green on the FIRST poll; a check with no
#      conclusion still waits; refused comes back as its own token
#   6. worktree_busy names the process running inside a worktree
#   7. ticket_resolved: filed then gone on origin/main = resolved; present = open; never seen = unknown
#   8. ticket_record / ticket_worktree / worktree_tickets read the dispatch record
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 0; }

T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/bin" "$T/jobs" "$T/scripts/worktree/lib" "$T/scripts/govern/lib"
cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/registry.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"

# gh stub: answers from env / files so each case states exactly what GitHub would say.
cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view"*)   [[ "\${FAKE_VIEW_FAIL:-0}" == "1" ]] && exit 1; printf '%s' "\${FAKE_VIEW:-}" ;;
  *"pr list"*)   printf '%s' "\${FAKE_LIST:-[]}" ;;
  *"pr checks"*) [[ "\${FAKE_CHECKS_FAIL:-0}" == "1" ]] && exit 1; printf '%s' "\${FAKE_CHECKS:-[]}" ;;
  *"check-runs"*) printf '%s' "\${FAKE_RUNS:-}" ;;
  *"actions/jobs/"*"/logs"*) a="\$*"; id="\${a##*actions/jobs/}"; id="\${id%%/*}"; cat "$T/jobs/\$id.log" 2>/dev/null ;;
  *"actions/jobs/"*) a="\$*"; id="\${a##*actions/jobs/}"; id="\${id%% *}"; cat "$T/jobs/\$id.json" 2>/dev/null || exit 1 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
source "$DIR/../lib/common.sh"
set +e   # common.sh turns errexit on; the cases below read return codes

# ── 1. pr_state ──────────────────────────────────────────────────────────────────────────────────
st() { FAKE_VIEW="$1" govern::pr_state alpha 5; }
assert_eq "$(st '{"number":5,"state":"OPEN"}')" "OPEN" "1. an open PR reads OPEN"
assert_eq "$(st '{"number":5,"state":"MERGED","mergedAt":"2026-12-01T00:00:00Z"}')" "MERGED" "1. a merged PR reads MERGED"
assert_eq "$(st '{"number":5,"state":"CLOSED","mergedAt":"2026-12-01T00:00:00Z"}')" "MERGED" "1. a squash merge reported CLOSED with a merge time reads MERGED"
assert_eq "$(st '{"number":5,"state":"CLOSED","mergedAt":null}')" "CLOSED" "1. a closed, never-merged PR reads CLOSED"
out="$(FAKE_VIEW_FAIL=1 govern::pr_state alpha 5)"; rc=$?
assert_eq "$out|$rc" "|1" "1. a failed lookup prints nothing and returns 1 (unknown, not unmerged)"

# ── 2. head / base ───────────────────────────────────────────────────────────────────────────────
V='{"number":5,"state":"OPEN","headRefOid":"aaa111","baseRefName":"main"}'
FAKE_VIEW="$V" govern::pr_head_is alpha 5 aaa111 >/dev/null; assert_eq "$?" "0" "2. matching head: rc 0"
out="$(FAKE_VIEW="$V" govern::pr_head_is alpha 5 bbb222)"; rc=$?
assert_eq "$out|$rc" "aaa111|1" "2. stale head: rc 1 and prints the PR's head"
FAKE_VIEW_FAIL=1 govern::pr_head_is alpha 5 aaa111 >/dev/null; assert_eq "$?" "2" "2. unreadable head: rc 2 (unverifiable)"
FAKE_VIEW="$V" govern::pr_base_is alpha 5 main >/dev/null; assert_eq "$?" "0" "2. matching base: rc 0"
out="$(FAKE_VIEW="$V" govern::pr_base_is alpha 5 release)"; rc=$?
assert_eq "$out|$rc" "main|1" "2. wrong base: rc 1 and prints the PR's base"
FAKE_VIEW='{"number":5}' govern::pr_base_is alpha 5 main >/dev/null; assert_eq "$?" "2" "2. a view without a base: rc 2 (unverifiable)"

# ── 3. branch_prs ────────────────────────────────────────────────────────────────────────────────
L='[{"number":7,"state":"CLOSED","mergedAt":"2026-12-01T00:00:00Z","url":"u7","baseRefName":"main","headRefName":"ticket-9","headRefOid":"abc7"},
    {"number":8,"state":"OPEN","url":"u8","baseRefName":"main","headRefName":"ticket-90"}]'
assert_eq "$(FAKE_LIST="$L" govern::branch_prs alpha ticket-9)" "$(printf '7\tMERGED\tu7\t2026-12-01T00:00:00Z\tmain\tabc7')" \
  "3. only the exact head matches, a squash merge reads MERGED, and the head commit is last"

# ── 4. ci_state ──────────────────────────────────────────────────────────────────────────────────
HEADV='{"number":5,"state":"OPEN","headRefOid":"sha5","baseRefName":"main"}'
ci() { FAKE_VIEW="$HEADV" FAKE_CHECKS="$1" FAKE_RUNS="${2:-}" govern::ci_state alpha 5; }
assert_eq "$(ci '[{"name":"test","bucket":"pass"}]')" "green" "4. every check passed: green"
assert_eq "$(ci '[]')" "empty" "4. no checks: empty"
assert_eq "$(FAKE_CHECKS_FAIL=1 govern::ci_state alpha 5)" "error" "4. gh gives no checks: error"
assert_eq "$(ci '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","status":"in_progress","conclusion":"success","completed_at":"2026-12-01T00:00:00Z"}]}')" \
  "green" "4. pending bucket, check run concluded success with completed_at: green"
assert_eq "$(ci '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","status":"in_progress","conclusion":null,"completed_at":null}]}')" \
  "pending" "4. pending bucket, check run without a conclusion: still pending"
assert_eq "$(ci '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","status":"in_progress","conclusion":"failure","completed_at":"2026-12-01T00:00:00Z"}]}')" \
  "red" "4. pending bucket, check run concluded failure: red"
assert_eq "$(ci '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","conclusion":"success","completed_at":"2026-12-01T00:00:00Z"},{"id":2,"name":"test","status":"in_progress","conclusion":null,"completed_at":null}]}')" \
  "pending" "4. the newest run per name decides (a re-run in progress supersedes an older success)"
printf '%s' '{"id":61,"conclusion":"failure","steps":[]}' > "$T/jobs/61.json"; : > "$T/jobs/61.log"
printf '%s' '{"id":62,"conclusion":"failure","steps":[{"name":"run tests","conclusion":"failure"}]}' > "$T/jobs/62.json"
printf 'FAIL test-x\n' > "$T/jobs/62.log"
assert_eq "$(ci '[{"name":"test","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/61"}]')" \
  "refused" "4. a failed job that ran zero steps and left no log: refused"
assert_eq "$(ci '[{"name":"test","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/62"}]')" \
  "red" "4. a failed job with steps: red"
assert_eq "$(ci '[{"name":"a","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/61"},{"name":"b","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/62"}]')" \
  "red" "4. a refused job beside a real failure: red"
assert_eq "$(ci '[{"name":"test","bucket":"fail"}]')" "red" "4. a failed check with no job to look up stays red"

# ── 5. await-ci.sh over ci_state ─────────────────────────────────────────────────────────────────
aw() { FAKE_VIEW="$HEADV" FAKE_CHECKS="$1" FAKE_RUNS="${2:-}" GOVERN_CI_MAX_TRIES=1 GOVERN_CI_NONE_GRACE=0 GOVERN_CI_ERR_MAX=1 \
         GOVERN_CI_INTERVAL=0 bash "$DIR/../await-ci.sh" alpha 5 2>/dev/null; }
# MAX_TRIES=1: a check that still read pending would print `pending` here, so `green` is the first poll.
assert_eq "$(aw '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","status":"in_progress","conclusion":"success","completed_at":"2026-12-01T00:00:00Z"}]}')" \
  "green" "5. await-ci: a pending bucket whose check run concluded success is green on the first poll"
assert_eq "$(aw '[{"name":"test","bucket":"pending"}]' \
  '{"check_runs":[{"id":1,"name":"test","status":"queued","conclusion":null,"completed_at":null}]}')" \
  "pending" "5. await-ci: a check with no conclusion still waits"
assert_eq "$(aw '[{"name":"test","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/61"}]')" \
  "refused" "5. await-ci: an account-side refusal is its own token"

# ── 6. worktree_busy ─────────────────────────────────────────────────────────────────────────────
mkdir -p "$T/wt/busy" "$T/wt/idle"
if command -v lsof >/dev/null 2>&1; then
  ( cd "$T/wt/busy" && exec sleep 60 ) & bp=$!
  bg_reap "$bp"
  sleep 0.3
  out="$(govern::worktree_busy "$T/wt/busy")"; rc=$?
  assert_eq "$rc" "0" "6. a process inside the worktree: busy"
  assert_contains "$out" "$bp sleep" "6. ...naming its pid and command"
  govern::worktree_busy "$T/wt/idle" >/dev/null; assert_eq "$?" "1" "6. nothing inside: idle"
  kill "$bp" 2>/dev/null; wait "$bp" 2>/dev/null
else
  echo "ok   - 6. SKIPPED (lsof unavailable)"
fi

# ── 7. ticket_resolved ───────────────────────────────────────────────────────────────────────────
git -C "$T" init -q -b main; git -C "$T" config user.email t@t; git -C "$T" config user.name t
mkdir -p "$T/queue"
printf '# T\n\n## #3 — one\n\n## #4 — two\n' > "$T/queue/tickets.md"
git -C "$T" add queue/tickets.md; git -C "$T" commit -qm file
printf '# T\n\n## #4 — two\n' > "$T/queue/tickets.md"
git -C "$T" commit -qam "resolve #3"
govern::ticket_resolved 3; assert_eq "$?" "0" "7. filed then removed on main (no origin): resolved"
govern::ticket_resolved 4; assert_eq "$?" "1" "7. still in the queue: open"
govern::ticket_resolved 5; assert_eq "$?" "2" "7. never filed on that ref: unknown, never resolved"

# ── 8. the dispatch record ───────────────────────────────────────────────────────────────────────
mkdir -p "$T/.worktrees" "$T/wt/t9"
jq -n --arg root "$T" '{slots: {"0": {name: "__main__", path: $root}, "1": {name: "t9", path: ($root + "/wt/t9")}}, nextSlot: 2,
  tickets: {"9": {ticket: 9, primary: 9, worktree: "t9", path: ($root + "/wt/t9"), branch: "t9", base: "", prs: []},
            "10": {ticket: 10, primary: 9, worktree: "t9", path: ($root + "/wt/t9"), branch: "t9", base: "", prs: []}}}' \
  > "$T/.worktrees/registry.json"
assert_eq "$(govern::ticket_record 10 | jq -r '.primary')" "9" "8. ticket_record reads a member's record"
assert_eq "$(govern::ticket_worktree 9)" "$(printf 't9\t%s/wt/t9' "$T")" "8. ticket_worktree: name and path"
govern::ticket_worktree 11 >/dev/null; assert_eq "$?" "1" "8. no record: rc 1"
assert_eq "$(govern::worktree_tickets t9 | sort -n | tr '\n' ' ')" "9 10 " "8. worktree_tickets: every ticket recorded against the worktree"

assert_done
