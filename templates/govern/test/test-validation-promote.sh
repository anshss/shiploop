#!/usr/bin/env bash
# Regression: an autonomous validation's evidence must be promoted into the git-tracked sink
# + a greppable pointer. Hermetic + generic (org acme). Proves:
#   (1) bookkeep on a PASS (validation.ranLiveTest=true + evidence) WRITES + commits
#       .claude/shiploop/validation/ticket-<N>-<slug>.md and records a pointer in ticket-history.jsonl;
#   (2) bookkeep does NOT promote when ranLiveTest!=true or evidence is empty (ordinary tickets);
#   (3) bookkeep NEVER clobbers a pre-existing (hand-authored) summary, but still records the pointer;
#   (4) wiring: bookkeep routes the promotion into the committed validation sink.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
BK="$DIR/../land-resolution.sh"
# Stop hook lives at templates/hooks/ (template) or <root>/scripts/ (scaffolded workspace).
# Use assert.sh's GOVERN_HOOKS_DIR resolver so this test is layout-agnostic.
SWEEP="$GOVERN_HOOKS_DIR/ticket-sweep-reminder.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"
mkdir -p "$T/queue" "$T/governor" "$T/logs/govern" 2>/dev/null || true

mk_ws_stub "$T"
# tickets.md stays at the sandbox root for this fixture
mkdir -p "$T/governor" "$T/.claude/shiploop/validation"
source "$DIR/../lib/common.sh"   # helpers bound to the temp WS_ROOT
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

mk_tickets() { cat > "$T/queue/tickets.md" <<'EOF'
# Tickets

## #40 — VALIDATION: does cross-provider restore round-trip

**Severity:** Medium

body

---

## #41 — ordinary code fix

**Severity:** Low

body

---
EOF
( cd "$T" && git add -A && git commit -q -m tickets >/dev/null 2>&1 ); }

HIST="$T/governor/ticket-history.jsonl"

# ── 1. PASS validation → promote summary + record pointer ──
mk_tickets; : > "$HIST"
rpt='{"status":"resolved","pr":{"repo":"alpha","number":99,"url":"https://x/99"},"newTickets":[],"lessonPatch":null,"validation":{"required":true,"ranLiveTest":true,"evidence":"deploy 3045 → snapshot snap_x → restore on api; sha256 byte-identical — PASS"}}'
GOVERN_NO_PUSH=1 printf '%s' "$rpt" | bash "$BK" 40 >/dev/null 2>&1
vfile="$T/.claude/shiploop/validation/ticket-40-validation-does-cross-provider-restore-round-trip.md"
assert_eq "$(test -f "$vfile" && echo y || echo n)" "y" "promote: validation summary written at ticket-40-<slug>.md"
assert_contains "$(cat "$vfile" 2>/dev/null)" "byte-identical — PASS" "promote: summary carries validation.evidence verdict"
assert_contains "$(cat "$vfile" 2>/dev/null)" "alpha#99" "promote: summary lists the PR"
# committed in the resolve commit (not left dirty)
assert_eq "$(cd "$T" && git status --porcelain .claude/shiploop/validation/ticket-40-validation-does-cross-provider-restore-round-trip.md | wc -l | tr -d ' ')" "0" "promote: summary committed, working tree clean"
assert_contains "$(cd "$T" && git log -1 --name-only --format= 2>/dev/null)" "ticket-40-validation-does-cross-provider-restore-round-trip.md" "promote: summary is part of the resolve commit"
# pointer recorded
ptr="$(grep '"validationDoc"' "$HIST" 2>/dev/null || true)"
assert_contains "$ptr" "\"ticket\":40" "pointer: history entry names ticket 40"
assert_contains "$ptr" ".claude/shiploop/validation/ticket-40-validation-does-cross-provider-restore-round-trip.md" "pointer: history entry records the validationDoc path"
assert_contains "$ptr" "\"repo\":\"alpha\"" "pointer: history entry records the PR repo"
assert_contains "$ptr" "\"number\":99" "pointer: history entry records the PR number"
assert_contains "$ptr" "validation-evidence" "pointer: history entry tagged kind=validation-evidence (greppable)"

# ── 2. ordinary ticket (no live test) → NO promotion, NO pointer ──
mk_tickets; : > "$HIST"
GOVERN_NO_PUSH=1 printf '{"status":"resolved","pr":{"repo":"alpha","number":7},"newTickets":[],"lessonPatch":null,"validation":null}' | bash "$BK" 41 >/dev/null 2>&1
assert_eq "$(ls "$T/.claude/shiploop/validation"/ticket-41-* 2>/dev/null | wc -l | tr -d ' ')" "0" "no-promote: ordinary ticket writes no validation summary"
assert_eq "$(grep '"ticket":41' "$HIST" 2>/dev/null | wc -l | tr -d ' ')" "0" "no-promote: ordinary ticket writes no pointer"

# ── 3. pre-existing hand-authored summary is NOT clobbered, pointer still recorded ──
mk_tickets; : > "$HIST"
hand="$T/.claude/shiploop/validation/ticket-40-validation-does-cross-provider-restore-round-trip.md"
printf 'HAND-AUTHORED — do not overwrite\n' > "$hand"
( cd "$T" && git add -A && git commit -q -m hand >/dev/null 2>&1 )
GOVERN_NO_PUSH=1 printf '%s' "$rpt" | bash "$BK" 40 >/dev/null 2>&1
assert_eq "$(cat "$hand")" "HAND-AUTHORED — do not overwrite" "no-clobber: existing summary left untouched"
assert_contains "$(grep '"validationDoc"' "$HIST" 2>/dev/null || true)" "ticket-40-validation-does-cross-provider-restore-round-trip.md" "no-clobber: pointer still recorded for the existing summary"

# ── 5. wiring ──
assert_contains "$(cat "$BK")" ".claude/shiploop/validation" "bookkeep promotes into the committed validation sink"
assert_contains "$(cat "$BK")" "validationDoc" "bookkeep records the greppable evidence pointer"

# ── 4. structured fields: the report's validatedShas, environment and measured, and the ticket's
# paths, reach the record's validation block; with no measured line the first evidence line is
# what was proved; a report carrying none of them writes only date and proved ─────────────────
mk_tickets; : > "$HIST"; rm -f "$T/.claude/shiploop/validation"/ticket-41-*
awk '$0 == "**Severity:** Low" && !done { print; print ""; print "**Where:** `alpha/deploy/restore.sh` (lines 1-9)"; done = 1; next } { print }' \
  "$T/queue/tickets.md" > "$T/queue/tickets.tmp" && mv "$T/queue/tickets.tmp" "$T/queue/tickets.md"
( cd "$T" && git commit -qam where >/dev/null 2>&1 )
rpt='{"status":"resolved","pr":{"repo":"alpha","number":8},"newTickets":[],"lessonPatch":null,"validation":{"ranLiveTest":true,"evidence":"table in PR","gatePassed":true,"measured":"+2.1%, n=140","validatedShas":{"alpha":"e4f5a6b","web":"00ff00"},"environment":"prod"}}'
printf '%s' "$rpt" | GOVERN_NO_PUSH=1 bash "$BK" 41 >/dev/null 2>&1
vfile="$T/.claude/shiploop/validation/ticket-41-ordinary-code-fix.md"
blk="$(awk '/^```validation/ { f = 1; next } f && /^```/ { exit } f' "$vfile" 2>/dev/null)"
assert_contains "$blk" "sha: alpha=e4f5a6b" "fields: each validatedShas entry becomes a sha line"
assert_contains "$blk" "sha: web=00ff00" "fields: a second sub-repo gets its own sha line"
assert_contains "$blk" "env: prod" "fields: the environment is recorded"
assert_contains "$blk" "paths: alpha/deploy/restore.sh" "fields: the ticket's Where path is the covered path, line suffix stripped"
assert_contains "$blk" "proved: +2.1%, n=140" "fields: measured is what was proved"
assert_contains "$blk" "date: $(date +%F)" "fields: the date is the write date"

mk_tickets; : > "$HIST"; rm -f "$T/.claude/shiploop/validation"/ticket-41-*
printf '%s' '{"status":"resolved","pr":{"repo":"alpha","number":8},"newTickets":[],"lessonPatch":null,"validation":{"ranLiveTest":true,"evidence":"\nsecond line is not the first\nPASS at HEAD","validatedShas":{"alpha":"not-a-sha"}}}' \
  | GOVERN_NO_PUSH=1 bash "$BK" 41 >/dev/null 2>&1
vfile="$T/.claude/shiploop/validation/ticket-41-ordinary-code-fix.md"
blk="$( [[ -f "$vfile" ]] && awk '/^```validation/ { f = 1; next } f && /^```/ { exit } f' "$vfile" || true )"
assert_contains "$blk" "proved: second line is not the first" "fields: without measured, the first evidence line is proved"
assert_not_contains "$blk" "sha:" "fields: a validatedShas value that is not a sha is left out, not written"
assert_not_contains "$blk" "paths:" "fields: a ticket with no paths has no paths line"

mk_tickets; : > "$HIST"; rm -f "$T/.claude/shiploop/validation"/ticket-41-*
printf '%s' '{"status":"resolved","pr":{"repo":"alpha","number":8},"newTickets":[],"lessonPatch":null,"validation":{"ranLiveTest":true,"evidence":"PASS"}}' \
  | GOVERN_NO_PUSH=1 bash "$BK" 41 >/dev/null 2>&1
vfile="$T/.claude/shiploop/validation/ticket-41-ordinary-code-fix.md"
blk="$( [[ -f "$vfile" ]] && awk '/^```validation/ { f = 1; next } f && /^```/ { exit } f' "$vfile" || true )"
assert_contains "$blk" "proved: PASS" "fields: with no shas, environment or measured the block still says what was proved"
assert_eq "$(printf '%s\n' "$blk" | sed -n '/^\(sha\|env\|paths\):/p' | wc -l | tr -d ' ')" "0" \
  "fields: ...and carries no sha, env or paths line (the finder reads that as unstructured)"

# ── attachments: cited untracked evidence files ride the resolve commit and outlive the worktree ──
mk_tickets; : > "$HIST"
rm -f "$T/.claude/shiploop/validation"/ticket-41-*
printf 'logs/\n' > "$T/.gitignore"   # unanchored, as every fleet carries: the copy sits under an ignored path
( cd "$T" && git add -f .gitignore && git commit -q -m ignore >/dev/null 2>&1 )
WT="$(mktemp -d)"
( cd "$WT" && git init -q && printf 'logs/investigations/\n' > .gitignore && mkdir -p logs/investigations/ticket-41 \
  && printf 'PNGDATA' > logs/investigations/ticket-41/shot.png )
rpt='{"status":"resolved","pr":{"repo":"alpha","number":8},"newTickets":[],"lessonPatch":null,"validation":{"required":true,"ranLiveTest":true,"evidence":"PASS, screenshot logs/investigations/ticket-41/shot.png"}}'
printf '%s' "$rpt" | GOVERN_EVIDENCE_ROOT="$WT" GOVERN_NO_PUSH=1 bash "$BK" 41 >/dev/null 2>&1
rm -rf "$WT"
attf=".claude/shiploop/validation/ticket-41-ordinary-code-fix/logs/investigations/ticket-41/shot.png"
assert_eq "$(cat "$T/$attf" 2>/dev/null)" "PNGDATA" "attach: the cited screenshot is readable from the sink after the worktree is gone"
assert_contains "$(cd "$T" && git log -1 --name-only --format= 2>/dev/null)" "$attf" "attach: the attachment is part of the resolve commit"

assert_done
