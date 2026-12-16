#!/usr/bin/env bash
# lint-tickets.sh fails on THREE independent faults and TAGS each stdout line (`HEADING #N ×count`
# / `SEVERITY #N ×count` / `SEQ #N`) so ticket-sweep-reminder.sh can route them:
# before this, ANY non-zero
# exit was reported as a duplicate heading, and the remedy that came with it (renumber the LATER
# duplicate) silently corrupts a live ticket's `**Ref:**`/`depends on #N` pointers if followed for
# a severity-dup fault that never had a duplicate heading at all.
# Negative controls: a clean file exits 0 silently, and an untagged lint line surfaces as "read the
# lint's own output" rather than a guessed remedy.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e   # assert.sh arms -e; the lint intentionally exits 1 on a fault
LINT="$DIR/../lint-tickets.sh"
# GOVERN_HOOKS_DIR (assert.sh) resolves BOTH layouts: templates/hooks in the hub repo, <root>/scripts
# in a scaffolded workspace (hooks install flat there, so the hub-relative ../../hooks path misses).
SWEEP="$GOVERN_HOOKS_DIR/ticket-sweep-reminder.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"
mkdir -p "$T/governor" "$T/queue" 2>/dev/null || true

mk_ws_stub "$T"

# HEADING fault only.
printf '## #5 — one\n**Severity:** Low\n---\n## #5 — two filings collided\n**Severity:** Low\n---\n' > "$T/head.md"
out="$(bash "$LINT" "$T/head.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "1" "a duplicate heading fails the lint"
assert_contains "$out" "HEADING #5 ×2" "the heading fault is tagged HEADING"

# SEVERITY fault only: tagged SEVERITY, and NO heading line at all (this file has no dup heading).
printf '## #7 — two severity fields\n**Severity:** Medium\nbody\n**Severity:** High\n---\n' > "$T/sev.md"
out="$(bash "$LINT" "$T/sev.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "1" "a two-Severity-field ticket fails the lint"
assert_contains "$out" "SEVERITY #7 ×2" "the severity fault is tagged SEVERITY"
if printf '%s' "$out" | grep -q '^HEADING '; then
  echo "FAIL - a severity-only fault produced a HEADING line"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - a severity-only fault produces no HEADING line"
fi

# A bullet-prefixed field marker is a field as written: every reader goes through the one field rule
# in lib/tickets.sh, so the lint has nothing to report (it reports what the readers see).
printf '## #11 — bullet field\n**Severity:** Low\nObserved: x.\n\n- **Proposed solution:** Do the thing.\n- **Done when:** done\n\n---\n' > "$T/field.md"
out="$(bash "$LINT" "$T/field.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "a bullet-prefixed field marker passes the lint (the readers read it)"
assert_eq "$out" "" "...and the lint prints nothing"

# A bulleted **Severity:** is a Severity field: two of them in one ticket are a SEVERITY fault, the
# same as two column-0 ones (the lint and the readers count the same fields).
printf '## #12 — two severities, one bulleted\n**Severity:** Low\n- **Severity:** High\n- **a bold bullet with no colon** stays\n---\n' > "$T/sevbullet.md"
out="$(bash "$LINT" "$T/sevbullet.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "1" "a bulleted second **Severity:** is a duplicate Severity field"
assert_contains "$out" "SEVERITY #12" "...tagged SEVERITY"

# A heading quoted inside a ``` fence is content to every reader, so it never collides.
printf '## #14 — quotes another heading\n**Severity:** Low\n```\n## #15 — quoted\n## #14 — quoted again\n```\n---\n## #15 — real\n**Severity:** Low\n---\n' > "$T/fenced-head.md"
out="$(bash "$LINT" "$T/fenced-head.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "a fenced quote of a heading is not a collision"

# clean file: silent, exit 0 (negative control).
printf '## #8 — clean\n**Severity:** Low\n---\n## #9 — also clean\n**Severity:** High\n---\n' > "$T/clean.md"
out="$(bash "$LINT" "$T/clean.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "a clean file passes the lint"
assert_eq "$out" "" "a clean file prints no fault lines"

printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"scripts/govern/file-ticket.sh x Low"}}]}}' > "$T/tr.jsonl"
sweep_payload() { printf '{"session_id":"%s","stop_hook_active":false,"cwd":"%s","transcript_path":"%s/tr.jsonl"}' "$1" "$T" "$T"; }

# Sweep-hook ROUTING: the tagged lint line for each fault reaches the block (the hook names the
# fault, the tag says which one) when a session fact blocks.
mkdir -p "$T/queue"
cp "$T/sev.md" "$T/queue/tickets.md"
hook_out="$(sweep_payload srout \
  | META_ROOT="$T" bash "$SWEEP" 2>/dev/null)"
assert_contains "$hook_out" "SEVERITY #" "the sweep hook reports a severity fault under its SEVERITY tag"
if grep -q "HEADING #" <<<"$hook_out"; then
  echo "FAIL - sweep hook offered the renumber remedy for a severity-only fault"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - sweep hook does NOT offer the renumber remedy for a severity-only fault"
fi

# And a heading fault gets the renumber remedy (negative control).
cp "$T/head.md" "$T/queue/tickets.md"
hook_out="$(sweep_payload hrout \
  | META_ROOT="$T" bash "$SWEEP" 2>/dev/null)"
assert_contains "$hook_out" "HEADING #" "the sweep hook reports a heading fault under its HEADING tag"

# ── SEQ fault: a live heading numbered ABOVE the allocator's high-water mark ────────────────────
# file-ticket.sh allocates under the bookkeep lock and bumps governor/.ticket-seq on every filing,
# so nothing it allocated can land above it: a heading that did is a hand-minted filing. Every
# above-seq heading is its own tagged line. The pass is skipped when the seq file is absent (no
# high-water mark on disk: the allocator derives everything from the file), and a heading inside
# a ``` fence is a quotation, not a filing.
printf '11\n' > "$T/governor/.ticket-seq"
printf '## #11: allocated\n**Severity:** Low\n---\n## #12: hand-minted above seq\n**Severity:** Low\n---\n## #14: also above\n**Severity:** Low\n---\n' > "$T/seqmd.md"
out="$(bash "$LINT" "$T/seqmd.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "1" "a heading above the allocator high-water mark fails the lint"
assert_contains "$out" "SEQ #12" "the first above-seq heading is tagged SEQ"
assert_contains "$out" "SEQ #14" "the second above-seq heading is tagged SEQ"
if grep -qE '^(HEADING|SEVERITY|FIELD) ' <<<"$out"; then
  echo "FAIL - a SEQ-only fault produced another fault tag"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - a SEQ-only fault produces only SEQ lines"
fi

# No seq file on disk: the pass is skipped, however high the heading numbers run.
rm -f "$T/governor/.ticket-seq"
out="$(bash "$LINT" "$T/seqmd.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "no seq file: the SEQ pass is skipped"
assert_eq "$out" "" "no seq file: no SEQ line"

# A heading quoted inside a fence is evidence, not a filing.
printf '## #11: allocated\n**Severity:** Low\n\n```\n## #99: quoted in a fence\n```\n---\n' > "$T/seqfence.md"
out="$(bash "$LINT" "$T/seqfence.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "a fenced heading above seq passes the lint"
assert_eq "$out" "" "a fenced heading above seq prints no SEQ line"

# Sweep-hook ROUTING: a SEQ fault gets the allocator remedy (file through file-ticket.sh, then set
# the seq file to the live max), never the untagged fallback and never the duplicate-heading remedy.
printf '1\n' > "$T/governor/.ticket-seq"   # the no-seq case above removed it; the routing case needs a live seq
cp "$T/seqmd.md" "$T/queue/tickets.md"
hook_out="$(sweep_payload qrout \
  | META_ROOT="$T" bash "$SWEEP" 2>/dev/null)"
assert_contains "$hook_out" "SEQ #" "the sweep hook reports a SEQ fault under its SEQ tag"
if grep -q "untagged fault" <<<"$hook_out"; then
  echo "FAIL - sweep hook called a SEQ fault untagged"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - sweep hook does NOT report a SEQ fault as untagged"
fi
if grep -q "HEADING #" <<<"$hook_out"; then
  echo "FAIL - sweep hook offered the renumber remedy for a SEQ-only fault"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - sweep hook does NOT offer the renumber remedy for a SEQ-only fault"
fi

# Retired fields read as PLAIN TEXT: a queue whose tickets still carry **Precision:** (and other
# retired field labels) lints clean, so no queue migration was needed.
rm -f "$T/governor/.ticket-seq"   # the routing case above restored a live seq; this case runs seq-free
printf '## #21 — ticket still carrying retired fields\n**Severity:** Low\nObserved: x.\n\n**Proposed solution:** Do the thing.\n**Precision:** stated\n**Type:** Validation spike\n**Blocks:** #9\n**Test:** none\n**Fix-Files-Contain:** alpha:SIG\n**Flow:** f1\n\n---\n' > "$T/retired.md"
out="$(bash "$LINT" "$T/retired.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "a ticket carrying retired field labels lints clean (no queue migration)"
assert_eq "$out" "" "...and the lint prints nothing"

assert_done
