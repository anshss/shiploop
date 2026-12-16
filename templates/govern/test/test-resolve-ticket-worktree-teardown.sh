#!/usr/bin/env bash
# resolve-ticket.sh's worktree-teardown step must never ASSUME the worktree is named
# `ticket-$N` (the interactive lane is self-service, worker.md's own convention is
# `t<N>`, and a non-ticket session can name it anything). It resolves the name via a
# NON-destructive registry lookup (the SHIPPED worktree/lib/registry.sh, no drifting copy) BEFORE
# ever calling rm.sh, in priority order: `rootScope.worktree` (the report's own claim), then the
# headless convention `ticket-$N`, then the merged PR's own headRefName — never a blind rm.sh
# attempt whose failure is used as the "wrong name" signal.
#
#   A. headless-style: worktree registered as ticket-$N            -> torn down directly,
#      the PR-head-branch fallback (gh) is NEVER consulted.
#   B. interactive-style: worktree registered as t<N> (not ticket-$N) -> the ticket-$N lookup
#      is refused cleanly (rm.sh never even called for it), THEN the t$N packet-slug probe
#      recovers t<N> and tears it down without ever consulting gh.
#   C. neither name is registered (teardown genuinely can't find it) -> resolve-ticket still
#      lands the ticket (teardown is best-effort, never a landing blocker) and says so on stderr,
#      and rm.sh is never invoked at all.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

RT="$DIR/../resolve-ticket.sh"
[[ -f "$RT" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }
REGISTRY_LIB="$DIR/../../worktree/lib/registry.sh"
[[ -f "$REGISTRY_LIB" ]] || { echo "SKIP: worktree/lib/registry.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" 2>/dev/null || true
mkdir -p "$T/bin/lib" "$T/queue" "$T/governor" "$T/scripts/worktree/lib"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

cp "$RT" "$T/bin/resolve-ticket.sh"
cp "$DIR/../lib/common.sh" "$T/bin/lib/common.sh"
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$T/bin/lib/"
# resolve-ticket.sh invokes the post-merge gate ($DIR/post-merge-check.sh) after every successful
# merge. Copy the REAL script into the sandbox: with GOVERN_POST_MERGE_CMD empty its gate is
# armed-but-inert (nothing to run, pass), so these landing paths stay hermetic while the real pass
# path still runs. The gate's refusal path is asserted in test-resolve-ticket.sh.
if [[ -f "$DIR/../post-merge-check.sh" ]]; then cp "$DIR/../post-merge-check.sh" "$T/bin/"; fi
cp "$REGISTRY_LIB" "$T/scripts/worktree/lib/registry.sh"   # the REAL lookup resolve-ticket.sh sources
mkdir -p "$T/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$T/scripts/govern/lib/"  # registry.sh sources lock.sh

LANDED="$T/landed.log"
cat > "$T/bin/land-resolution.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf 'landed %s\n' "${1:-}" >> "$LANDED_LOG"
exit 0
STUB
cat > "$T/bin/await-ci.sh" <<'STUB'
#!/usr/bin/env bash
printf 'green\n'
exit 0
STUB
cat > "$T/bin/merge-pr.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$T/bin"/*.sh

# Trivial recorder: real gating now happens in the registry lookup ABOVE this call, never here —
# every invocation just records its name and "succeeds", so the assertions below are entirely
# about WHICH name(s) resolve-ticket.sh chose to call this with, and in what order.
cat > "$T/scripts/worktree/rm.sh" <<'STUB'
#!/usr/bin/env bash
name="$1"
echo "rm.sh called with: $name" >> "$RM_CALLS_LOG"
echo "removed $name" >> "$RM_CALLS_LOG"
exit 0
STUB
chmod +x "$T/scripts/worktree/rm.sh"

# gh stub: headRefName -> $STUB_HEAD_REF; everything else (PR-hygiene backstop's own gh calls)
# fails harmlessly, same as the real gh would against a repo that doesn't exist.
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh called: $*" >> "$GH_CALLS_LOG"
case "$*" in
  *headRefName*) printf '%s\n' "${STUB_HEAD_REF:-}"; [[ -n "${STUB_HEAD_REF:-}" ]] ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
export LANDED_LOG="$LANDED"

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #41 — backend: tighten the retry ladder

**Severity:** Low

Done when: the ladder stops at three.
TIX
( cd "$T" && git add -A && git commit -qm init )

report='{"status":"resolved","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[]}'
run_rt() { # -> sets rc; combined stderr+stdout on stdout
  ( cd "$T" && printf '%s' "$report" | bash "$T/bin/resolve-ticket.sh" 41 2>&1 )
}
# Registered name -> path; anything else in the registry is deliberately absent (unregistered).
seed_registry() { # <name>
  mkdir -p "$T/.worktrees"
  jq -n --arg root "$T" --arg n "$1" \
    '{slots: {"0": {name: "__main__", path: $root}, "1": {name: $n, path: ($root + "/wt/" + $n)}}, nextSlot: 2}' \
    > "$T/.worktrees/registry.json"
}

# ── A. headless-style: ticket-41 IS the registered worktree name ───────────────────────────────
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "ticket-41"
export RM_CALLS_LOG="$T/rm-calls.log" GH_CALLS_LOG="$T/gh-calls.log"
out="$(run_rt)"
assert_eq "$(tr -cd '\n' < "$LANDED" | wc -c | tr -d ' ')" "1" "A: ticket still lands"
assert_contains "$(cat "$T/rm-calls.log")" "removed ticket-41" "A: worktree ticket-41 was torn down directly"
# The PR-hygiene backstop's OWN `gh pr list --json ...,headRefName` runs regardless (unrelated to
# teardown), so this checks for teardown's specific `gh pr view <N> ... headRefName` call, not the
# substring alone.
assert_not_contains "$(cat "$T/gh-calls.log")" "gh called: pr view" "A: the PR-head-branch fallback is NEVER consulted when ticket-\$N matches"

# ── B. interactive-style: t41 is registered, ticket-41 is NOT: recovered by the t$N probe ────────
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "t41"
export STUB_HEAD_REF="t41"
out="$(run_rt)"
assert_eq "$(tr -cd '\n' < "$LANDED" | wc -c | tr -d ' ')" "1" "B: ticket still lands"
rmlog="$(cat "$T/rm-calls.log")"
assert_not_contains "$rmlog" "ticket-41" "B: the unregistered ticket-41 name is filtered by the registry lookup, rm.sh is never called with it"
assert_contains "$rmlog" "removed t41" "B: the t\$N packet-slug probe recovers the REAL worktree and it IS torn down"
assert_not_contains "$(cat "$T/gh-calls.log")" "gh called: pr view" "B: the PR-head-branch fallback is no longer needed once t\$N matches"

# ── C. neither ticket-41 nor the PR's headRefName is a registered worktree ──────────────────────
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "something-else"
export STUB_HEAD_REF="also-unregistered"
out="$(run_rt)"
assert_eq "$(tr -cd '\n' < "$LANDED" | wc -c | tr -d ' ')" "1" "C: teardown failure never blocks landing the ticket"
assert_contains "$out" "clean up manually" "C: an unrecoverable teardown says so on stderr rather than going silent"
assert_eq "$([[ -s "$T/rm-calls.log" ]] && echo present || echo absent)" "absent" "C: rm.sh is never invoked when no name resolves at all"

# ── D. packet-dispatched: t<N> registered, nothing else: the t$N probe finds it WITHOUT gh ───────
# dispatch-packet.sh creates the worktree as slug t<N>, so the t$N probe covers the packet-created
# worktree even when the report omits rootScope.worktree.
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "t41"
export STUB_HEAD_REF="unregistered-head"
out="$(run_rt)"
assert_eq "$(tr -cd '\n' < "$LANDED" | wc -c | tr -d ' ')" "1" "D: ticket still lands"
assert_contains "$(cat "$T/rm-calls.log")" "removed t41" "D: the t\$N slug probe recovers the packet-created worktree and tears it down"
assert_not_contains "$(cat "$T/gh-calls.log")" "gh called: pr view" "D: the PR-head-branch fallback is not needed when t\$N matches"

# ── E. the dispatch stamp wins: the name dispatch-packet.sh recorded is tried FIRST ──────────────
# A non-conventional recorded name (not t<N>, not ticket-$N) still tears down deterministically,
# and the stamp is consumed so it cannot steer a later resolve of the same number.
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "batch-wt"
mkdir -p "$T/governor/dispatch-worktrees"
printf 'batch-wt\n' > "$T/governor/dispatch-worktrees/41"
export STUB_HEAD_REF="unregistered-head"
out="$(run_rt)"
assert_eq "$(tr -cd '\n' < "$LANDED" | wc -c | tr -d ' ')" "1" "E: ticket still lands"
assert_contains "$(cat "$T/rm-calls.log")" "removed batch-wt" "E: the stamped name is used for the teardown"
assert_not_contains "$(cat "$T/gh-calls.log")" "gh called: pr view" "E: no fallback probes needed when the stamp matches"
assert_eq "$([[ -f "$T/governor/dispatch-worktrees/41" ]] && echo present || echo absent)" "absent" "E: the stamp is consumed after the teardown decision"

# ── F. a STALE stamp (names an unregistered worktree) degrades to the probes, never a blind rm ───
: > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"
seed_registry "ticket-41"
mkdir -p "$T/governor/dispatch-worktrees"
printf 'gone-wt\n' > "$T/governor/dispatch-worktrees/41"
export STUB_HEAD_REF="unregistered-head"
out="$(run_rt)"
assert_contains "$(cat "$T/rm-calls.log")" "removed ticket-41" "F: an unregistered stamp falls through to the ticket-\$N probe"

assert_done
