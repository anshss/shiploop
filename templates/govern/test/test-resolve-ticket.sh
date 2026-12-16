#!/usr/bin/env bash
# resolve-ticket.sh — the session-side resolve path (shiploop 1.19.2, the loop purge).
#
# The one invariant worth more than all the others: it must NEVER land a resolution it did not
# earn. Landing edits tickets.md, rewrites CLAUDE.md and pushes to origin/main, so a land on a red
# CI, on an unmerged PR, or on a validation ticket with no evidence is an irreversible wrong write.
# Every assertion below is a "did NOT land" assertion except the single happy path.
#
#   1. a report whose status is not "resolved" does not land.
#   2. merge refusal (merge-pr.sh exit 3 red / 4 unverifiable) does not land, and exits non-zero.
#   3. the no-evidence rule: a validation ticket with validation.ranLiveTest != true does not land.
#   4. the measured-negative rule: validation.gatePassed == false does not land.
#   5. the green path lands EXACTLY once.
#   6. GOVERN_RESOLVE_TICKET=0 refuses (exit 1) and does not land.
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

# Sandbox the script next to STUBS of the collaborators it shells out to ("$DIR/merge-pr.sh" etc),
# so we exercise resolve-ticket's own decisions without a network, a gh, or a real push.
cp "$RT" "$T/bin/resolve-ticket.sh"
cp "$DIR/../lib/common.sh" "$T/bin/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/bin/lib/"  # common.sh sources them
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$T/bin/lib/"
# resolve-ticket.sh invokes the post-merge gate ($DIR/post-merge-check.sh) after every successful
# merge. Copy the REAL script into the sandbox: with GOVERN_POST_MERGE_CMD empty its gate is
# armed-but-inert (nothing to run, pass), so these landing paths stay hermetic while the real pass
# path still runs. The gate's refusal path is asserted in a dedicated scenario below.
if [[ -f "$DIR/../post-merge-check.sh" ]]; then cp "$DIR/../post-merge-check.sh" "$T/bin/"; fi

LANDED="$T/landed.log"
cat > "$T/bin/land-resolution.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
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
exit "${STUB_MERGE_RC:-0}"
STUB
# $WS_ROOT/scripts/worktree/rm.sh is never stubbed here (no worktree:new/rm concern in THIS
# file — see test-resolve-ticket-worktree-teardown.sh for that), so it's always "missing" and
# the teardown step's `ticket-$N` attempt always falls through to the PR-head-branch fallback.
# Stub `gh` (bare-name, PATH-resolved — unlike every other collaborator here, which resolve-
# ticket.sh calls by absolute $DIR/ path) so that fallback's `gh pr view --json headRefName`
# hits this stub instead of a live network call.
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

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #40 — VALIDATION: does cross-provider restore round-trip

**Severity:** High

Done when: a real restore is proven end to end.

---

## #41 — backend: tighten the retry ladder

**Severity:** Low

Done when: the ladder stops at three.
TIX
( cd "$T" && git add -A && git commit -qm init )

rpt() { # <status> <ranLiveTest> <gatePassed-or-null>
  printf '{"status":"%s","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[],"validation":{"ranLiveTest":%s,"gatePassed":%s,"evidence":"deploy 1, PASS"}}' "$1" "$2" "$3"
}
run_rt() { # <ticket> <report-json> ; env passed by caller
  ( cd "$T" && printf '%s' "$2" | bash "$T/bin/resolve-ticket.sh" "$1" >/dev/null 2>&1; echo "$?" )
}
# grep -c prints 0 AND exits 1 on no match, so a `|| echo 0` tail double-counts. Count with wc.
landed_count() { [[ -f "$LANDED" ]] || { echo 0; return 0; }; tr -cd '\n' < "$LANDED" | wc -c | tr -d ' '; }

# ── 1. a non-resolved report never lands ─────────────────────────────────────────────────────────
: > "$LANDED"
rc="$(run_rt 41 "$(rpt parked true null)")"
assert_eq "$(landed_count)" "0" "1. a report whose status is not 'resolved' does not land"

# ── 2. merge refusal (CI red) never lands, and is reported as non-zero ────────────────────────────
: > "$LANDED"
rc="$(STUB_MERGE_RC=3 run_rt 41 "$(rpt resolved true null)")"
assert_eq "$(landed_count)" "0" "2. a merge refusal (CI red, merge-pr rc=3) does not land"
assert_not_contains "$rc" "0" "2. a merge refusal exits non-zero so the session can act"

# ── 2b. CI unverifiable is equally a refusal ─────────────────────────────────────────────────────
: > "$LANDED"
rc="$(STUB_MERGE_RC=4 run_rt 41 "$(rpt resolved true null)")"
assert_eq "$(landed_count)" "0" "2b. CI-unverifiable (merge-pr rc=4) does not land"

# ── 3. no live-test evidence on a VALIDATION ticket never lands ──────────────────────────────────
: > "$LANDED"
rc="$(run_rt 40 "$(rpt resolved false null)")"
assert_eq "$(landed_count)" "0" "3. a validation ticket with ranLiveTest!=true does not land"

# ── 4. a measured NEGATIVE is never auto-shipped ─────────────────────────────────────────────────
: > "$LANDED"
rc="$(run_rt 40 "$(rpt resolved true false)")"
assert_eq "$(landed_count)" "0" "4. validation.gatePassed=false does not land"

# ── 6. kill switch refuses and does not land ─────────────────────────────────────────────────────
: > "$LANDED"
rc="$(GOVERN_RESOLVE_TICKET=0 run_rt 41 "$(rpt resolved true null)")"
assert_eq "$(landed_count)" "0" "6. GOVERN_RESOLVE_TICKET=0 does not land"
assert_eq "$rc" "1" "6. GOVERN_RESOLVE_TICKET=0 exits 1 (never a silent no-op)"

# ── 5. the green path lands EXACTLY once ─────────────────────────────────────────────────────────
: > "$LANDED"
rc="$(STUB_MERGE_RC=0 run_rt 41 "$(rpt resolved true null)")"
assert_eq "$(landed_count)" "1" "5. a green, merged, evidenced resolve lands exactly once"

# ── 5b. the post-merge gate refusing blocks the landing even though the MERGE succeeded ──────────
# The PR is already merged when the gate runs, so the merge cannot be undone: the contract is
# "merged but NOT booked landed" (refusal exit + no land call), never a silent land on a broken
# merged ref. Replace the sandbox's real post-merge-check.sh with a failing stub to model the
# check-command-failed contract (exit 7); any non-zero rc must refuse identically.
: > "$LANDED"
cat > "$T/bin/post-merge-check.sh" <<'STUB'
#!/usr/bin/env bash
exit "${STUB_PM_RC:-0}"
STUB
chmod +x "$T/bin/post-merge-check.sh"
out="$( cd "$T" && printf '%s' "$(rpt resolved true null)" | STUB_PM_RC=7 bash "$T/bin/resolve-ticket.sh" 41 2>&1 )"
rc="$( cd "$T" && printf '%s' "$(rpt resolved true null)" | STUB_PM_RC=7 bash "$T/bin/resolve-ticket.sh" 41 >/dev/null 2>&1; echo $? )"
assert_eq "$(landed_count)" "0" "5b. a failed post-merge check on a MERGED PR never books 'landed'"
assert_contains "$out" "post-merge check FAILED" "5b. the merged-post-merge-check-failed refusal is classified on stderr"

# ── 7. opt-in local sync after a merge (GOVERN_POST_MERGE_SYNC) ────────────────────────────────
# The sub-repo checkout is fast-forwarded only when the knob is 1, the post-merge check passed, and
# the checkout is on its default branch. Origin gets one commit the clone lacks; "synced" means the
# clone's HEAD now equals origin's.
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/alpha" 2>/dev/null
( cd "$T/alpha" && git config user.email t@t && git config user.name t \
  && git checkout -q -b main 2>/dev/null; echo a > a.txt && git add a.txt && git commit -qm a && git push -q origin main \
  && git remote set-head origin main >/dev/null 2>&1 )
git clone -q "$T/origin.git" "$T/pusher" 2>/dev/null
( cd "$T/pusher" && git config user.email t@t && git config user.name t && echo b > b.txt && git add b.txt && git commit -qm b && git push -q origin main )
origin_head="$(git -C "$T/origin.git" rev-parse main)"
alpha_head() { git -C "$T/alpha" rev-parse HEAD; }
sync_rt() { # <pm-rc> [env assignments...]: run the green path with the post-merge stub's rc, return stderr
  local pmrc="$1"; shift
  ( cd "$T" && printf '%s' "$(rpt resolved true null)" | env STUB_PM_RC="$pmrc" "$@" bash "$T/bin/resolve-ticket.sh" 41 2>&1 >/dev/null )
}

: > "$LANDED"
sync_rt 0 GOVERN_POST_MERGE_SYNC=0 >/dev/null
assert_eq "$([[ "$(alpha_head)" == "$origin_head" ]] && echo synced || echo untouched)" "untouched" "7a. knob 0 leaves the checkout untouched"

sync_rt 7 GOVERN_POST_MERGE_SYNC=1 >/dev/null
assert_eq "$([[ "$(alpha_head)" == "$origin_head" ]] && echo synced || echo untouched)" "untouched" "7b. knob 1 with a failed post-merge check leaves the checkout untouched"

( cd "$T/alpha" && git checkout -q -b feature )
err="$(sync_rt 0 GOVERN_POST_MERGE_SYNC=1)"
assert_eq "$([[ "$(alpha_head)" == "$origin_head" ]] && echo synced || echo untouched)" "untouched" "7c. knob 1 on a feature branch leaves the checkout untouched"
assert_contains "$err" "is on 'feature', not 'main'" "7c. ...and prints the note naming the branch"
( cd "$T/alpha" && git checkout -q main )

sync_rt 0 GOVERN_POST_MERGE_SYNC=1 >/dev/null
assert_eq "$([[ "$(alpha_head)" == "$origin_head" ]] && echo synced || echo untouched)" "synced" "7d. knob 1, passed check, default branch: fast-forwarded"

assert_done
