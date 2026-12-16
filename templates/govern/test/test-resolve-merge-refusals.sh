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

assert_done
