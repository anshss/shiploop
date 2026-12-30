#!/usr/bin/env bash
# resolve-ticket.sh's GROUP landing path: a report carrying a non-empty `tickets` array (a worker
# batched several tickets onto one branch/one PR) lands PER TICKET instead of once. Proves:
#   1. a group of two tickets, both reported resolved, lands BOTH queue blocks and merges ONCE.
#   2. a group where one ticket resolves and one parks lands exactly the resolved one; the parked
#      one is never landed and stays in the queue.
#   3. a ticket the `tickets` array never names (dispatched as part of the group, but simply absent
#      from the array) is never landed either — no guessing at what the worker meant.
#   4. an unparseable report lands nothing (the existing top-level JSON guard, unchanged).
#   5. a single-ticket report with no `tickets` array lands exactly as it always has.
#   6. `newTickets`/`lessonPatch` (group-wide findings the worker states once) ride only the
#      PRIMARY ticket's landing call; every other group member's call has them stripped, so one
#      worker run never double-files a newTicket or double-promotes a lesson.
# A named set containing a dependency pair is never grouped in the first place: naming a group is a
# judgment call the dispatching session makes, per the two constraints templates/governor/README.md's
# "Batching several tickets into one worker" section states. Not re-proven here.
# Sandboxed exactly like test-resolve-ticket.sh: stubbed land-resolution.sh/merge-pr.sh/await-ci.sh/
# gh, no network, no real push.
set -uo pipefail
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

LANDED="$T/landed.log"
MERGED="$T/merged.log"
cp "$RT" "$T/bin/resolve-ticket.sh"
cp "$DIR/../lib/common.sh" "$T/bin/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/bin/lib/"  # common.sh sources them
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$T/bin/lib/"
# resolve-ticket.sh invokes the post-merge gate ($DIR/post-merge-check.sh) after every successful
# merge. Copy the REAL script into the sandbox: with GOVERN_POST_MERGE_CMD empty its gate is
# armed-but-inert (nothing to run, pass), so these landing paths stay hermetic while the real pass
# path still runs. The gate's refusal path is asserted in test-resolve-ticket.sh.
if [[ -f "$DIR/../post-merge-check.sh" ]]; then cp "$DIR/../post-merge-check.sh" "$T/bin/"; fi

# Logs "landed <N>" and the exact stdin body it received to land-body-<N>.json, so a case can
# inspect what resolve-ticket.sh actually sent this group member (newTickets/lessonPatch stripped
# or not).
cat > "$T/bin/land-resolution.sh" <<'STUB'
#!/usr/bin/env bash
body="$(cat)"
printf '%s' "$body" > "$LAND_BODY_DIR/land-body-${1:-0}.json"
printf 'landed %s\n' "${1:-}" >> "$LANDED_LOG"
exit 0
STUB
cat > "$T/bin/await-ci.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${STUB_CI_STATE:-green}"
exit 0
STUB
cat > "$T/bin/merge-pr.sh" <<'STUB'
#!/usr/bin/env bash
[[ "${4:-}" == "--check" ]] && exit 0   # the gates pass; only a real merge is logged
printf '%s %s\n' "$1" "$2" >> "$MERGED_LOG"
exit "${STUB_MERGE_RC:-0}"
STUB
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *headRefName*) echo "stub-branch" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$T/bin"/*.sh "$T/bin/gh"
export PATH="$T/bin:$PATH"
export LANDED_LOG="$LANDED"
export MERGED_LOG="$MERGED"
export LAND_BODY_DIR="$T"

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #40 — locality group primary

**Severity:** High

Done when: both group members land.

---

## #41 — locality group secondary

**Severity:** Medium

Done when: it lands alongside #40.
TIX
( cd "$T" && git add -A && git commit -qm init )

run_rt() { # <ticket> <report-json>
  ( cd "$T" && printf '%s' "$2" | bash "$T/bin/resolve-ticket.sh" "$1" >/dev/null 2>&1; echo "$?" )
}
landed_count() { [[ -f "$LANDED" ]] || { echo 0; return 0; }; tr -cd '\n' < "$LANDED" | wc -c | tr -d ' '; }
merged_count() { [[ -f "$MERGED" ]] || { echo 0; return 0; }; tr -cd '\n' < "$MERGED" | wc -c | tr -d ' '; }
landed() { grep -qxF "landed $1" "$LANDED" 2>/dev/null && echo yes || echo no; }

# ── 1. both group members resolved: both land, ONE merge ────────────────────────────────────────
: > "$LANDED"; : > "$MERGED"
report='{"status":"resolved","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[],
  "tickets":[{"ticket":40,"status":"resolved","note":"landed"},{"ticket":41,"status":"resolved","note":"landed"}]}'
rc="$(run_rt 40 "$report")"
assert_eq "$(landed 40)" "yes" "1a. group primary #40 lands"
assert_eq "$(landed 41)" "yes" "1b. group secondary #41 lands too"
assert_eq "$(landed_count)" "2" "1c. exactly two land calls for a two-member group"
assert_eq "$(merged_count)" "1" "1d. the shared PR is merged exactly once"

# ── 2. one resolved, one parked: only the resolved member lands ─────────────────────────────────
: > "$LANDED"; : > "$MERGED"
report='{"status":"resolved","pr":{"repo":"alpha","number":10,"url":"u"},"prs":[],
  "tickets":[{"ticket":40,"status":"resolved","note":"landed"},{"ticket":41,"status":"parked","note":"needs an operator call"}]}'
rc="$(run_rt 40 "$report")"
assert_eq "$(landed 40)" "yes" "2a. the resolved member lands"
assert_eq "$(landed 41)" "no"  "2b. the parked member is never landed"
assert_eq "$(landed_count)" "1" "2c. exactly one land call"

# ── 3. the array never names #41 at all: #41 is never landed ────────────────────────────────────
: > "$LANDED"; : > "$MERGED"
report='{"status":"resolved","pr":{"repo":"alpha","number":11,"url":"u"},"prs":[],
  "tickets":[{"ticket":40,"status":"resolved","note":"landed"}]}'
rc="$(run_rt 40 "$report")"
assert_eq "$(landed 40)" "yes" "3a. the named member lands"
assert_eq "$(landed 41)" "no"  "3b. a ticket the array never mentions is never landed"

# ── 4. an unparseable report lands nothing ───────────────────────────────────────────────────────
: > "$LANDED"; : > "$MERGED"
rc="$(run_rt 40 "not json at all")"
assert_eq "$(landed_count)" "0" "4a. unparseable stdin lands nothing"
assert_not_contains "$rc" "0" "4b. and exits non-zero"

# ── 5. a single-ticket report (no tickets array) lands exactly as before ────────────────────────
: > "$LANDED"; : > "$MERGED"
report='{"status":"resolved","pr":{"repo":"alpha","number":12,"url":"u"},"prs":[]}'
rc="$(run_rt 40 "$report")"
assert_eq "$(landed 40)" "yes" "5a. the single ticket lands"
assert_eq "$(landed_count)" "1" "5b. exactly one land call, unchanged from the legacy path"

# ── 6. newTickets/lessonPatch ride the PRIMARY ticket's call only ──────────────────────────────
: > "$LANDED"; : > "$MERGED"
report='{"status":"resolved","pr":{"repo":"alpha","number":13,"url":"u"},"prs":[],
  "newTickets":[{"title":"group-wide finding","severity":"Low","body":"found while working the group"}],
  "lessonPatch":{"file":"CLAUDE.md","anchor":"## Misc","text":"a group-wide lesson"},
  "tickets":[{"ticket":40,"status":"resolved","note":"landed"},{"ticket":41,"status":"resolved","note":"landed"}]}'
rc="$(run_rt 40 "$report")"
assert_contains "$(cat "$T/land-body-40.json" 2>/dev/null)" "group-wide finding" \
  "6a. the primary ticket's (#40) land call carries newTickets"
assert_not_contains "$(cat "$T/land-body-41.json" 2>/dev/null)" "group-wide finding" \
  "6b. the secondary ticket's (#41) land call has newTickets stripped"
assert_not_contains "$(cat "$T/land-body-41.json" 2>/dev/null)" "a group-wide lesson" \
  "6c. …and lessonPatch stripped too"

# ── 7. a BARE-NUMBER tickets array equal to N ([41]) is a one-member batch: the single path ──────
# The `.tickets[].ticket` walk errors on a bare number ("Cannot index number with ..."); unguarded,
# the error is swallowed, the loop runs zero times, and the tail prints "landed" and records
# "resolved" while land-resolution.sh never runs and the block stays queued.
mkdir -p "$T/governor"
: > "$LANDED"; : > "$MERGED"
hist="$T/governor/ticket-history.jsonl"; : > "$hist"
report='{"status":"resolved","pr":{"repo":"alpha","number":14,"url":"u"},"prs":[],"tickets":[40]}'
rc="$(run_rt 40 "$report")"
assert_eq "$(landed 40)" "yes" "7a. tickets:[40] resolves through the single path and lands"
assert_eq "$(landed_count)" "1" "7b. exactly one land call"
assert_eq "$rc" "0" "7c. exit 0"
assert_contains "$(cat "$hist")" '"status":"resolved"' "7d. a resolved history row is written"

# ── 8. a non-empty array that parses to nothing refuses BEFORE ANY MERGE ──────────────────────────
# Cases: a bare number that is NOT this ticket, a string, an object without .ticket. Each must exit
# non-zero with no merge call, no land call, no "landed"/bookkeeping output, no new history row, and
# the queue block byte-identical (the 6e pre-flight fires before the merge gate; the landing
# classifier behind it is defense-in-depth only).
TICKETS_BEFORE="$(cat "$T/queue/tickets.md")"
hist_case() { # <report> <label-prefix>
  : > "$LANDED"; : > "$MERGED"; : > "$hist"
  local rc out
  out="$( ( cd "$T" && printf '%s' "$1" | bash "$T/bin/resolve-ticket.sh" 40 2>&1 ); echo $? )"
  rc="${out##*$'\n'}"
  assert_eq "$(landed_count)" "0" "$2: nothing lands"
  assert_eq "$(merged_count)" "0" "$2: nothing merges (refusal is pre-merge)"
  assert_not_contains "$rc" "0" "$2: exits non-zero"
  assert_not_contains "$out" "resolve-ticket #40: landed" "$2: no landed line"
  assert_eq "$([[ -s "$hist" ]] && echo present || echo absent)" "absent" "$2: no history row"
  assert_contains "$out" "tickets array is malformed" "$2: the refusal names the malformed shape"
  assert_eq "$(cat "$T/queue/tickets.md")" "$TICKETS_BEFORE" "$2: the queue block survives byte-identical"
}
hist_case '{"status":"resolved","pr":{"repo":"alpha","number":15,"url":"u"},"prs":[],"tickets":[99]}' "8a. a bare number that is not N"
hist_case '{"status":"resolved","pr":{"repo":"alpha","number":16,"url":"u"},"prs":[],"tickets":["junk"]}' "8b. a bare string"
hist_case '{"status":"resolved","pr":{"repo":"alpha","number":17,"url":"u"},"prs":[],"tickets":[{}]}' "8c. an object without .ticket"

# ── 8d. the OBSERVED live shape: a bare STRING array of this ticket's own number ─────────────────
# "tickets":["40"] is exactly what the hunt workspace's worker emitted (their #114, 2026-11-25):
# it must refuse pre-merge, never be coerced into single-ticket semantics.
hist_case '{"status":"resolved","pr":{"repo":"alpha","number":19,"url":"u"},"prs":[],"tickets":["40"]}' "8d. a string array of N"

# ── 8e. the same refusal on the --no-merge path (no merge at stake, the shape is still fatal) ────
: > "$LANDED"; : > "$MERGED"; : > "$hist"
out="$( ( cd "$T" && printf '%s' '{"status":"resolved","pr":{"repo":"alpha","number":20,"url":"u"},"prs":[],"tickets":["40"]}' | bash "$T/bin/resolve-ticket.sh" 40 --no-merge 2>&1 ); echo $? )"
rc="${out##*$'\n'}"
assert_not_contains "$rc" "0" "8e-a. --no-merge with a string array exits non-zero"
assert_eq "$(landed_count)" "0" "8e-b. nothing lands"
assert_contains "$out" "tickets array is malformed" "8e-c. the refusal names the malformed shape"
assert_eq "$(cat "$T/queue/tickets.md")" "$TICKETS_BEFORE" "8e-d. the queue block survives byte-identical"

# ── 8f. an object entry missing .status refuses pre-merge too (status must be a string) ──────────
hist_case '{"status":"resolved","pr":{"repo":"alpha","number":21,"url":"u"},"prs":[],"tickets":[{"ticket":40}]}' "8f. an object without .status"

# ── 9. a group whose every member is parked books nothing: honest refusal at the tail ────────────
: > "$LANDED"; : > "$MERGED"; : > "$hist"
report='{"status":"resolved","pr":{"repo":"alpha","number":18,"url":"u"},"prs":[],
  "tickets":[{"ticket":40,"status":"parked","note":"blocked"},{"ticket":41,"status":"parked","note":"blocked"}]}'
out="$( ( cd "$T" && printf '%s' "$report" | bash "$T/bin/resolve-ticket.sh" 40 2>&1 ); echo $? )"
rc="${out##*$'\n'}"
assert_not_contains "$rc" "0" "9a. an all-parked group exits non-zero"
assert_eq "$(landed_count)" "0" "9b. nothing lands"
assert_contains "$out" "booked nothing" "9c. the tail says so honestly"
assert_not_contains "$out" "resolve-ticket #40: landed" "9d. no landed line"
assert_not_contains "$(cat "$hist")" '"status":"resolved"' "9e. no resolved history row"

assert_done
