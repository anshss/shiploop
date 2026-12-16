#!/usr/bin/env bash
# Guard test for the queue-isolation advisory wiring: the Stop hook
# (ticket-sweep-reminder.sh) folds a SOFT, never-blocking note into its reconcile
# reason for any ticket whose **Where:** line targets NEITHER a sub-repo NOR the
# harness — i.e. an EXTERNAL tool/skill that merely shared this terminal. Verifies
# the wiring end-to-end against common.sh's govern::out_of_scope_tickets: an
# out-of-scope ticket is flagged, an in-scope one is not, and a Where-less ticket
# is never flagged. Deterministic — no real Claude, no network.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
# The hook lives at templates/hooks (template) | <root>/scripts (workspace); GOVERN_HOOKS_DIR
# (from assert.sh) resolves whichever layout we're in.
SWEEP="$GOVERN_HOOKS_DIR/ticket-sweep-reminder.sh"

# Build a sandbox "main checkout": a git repo owning queue/tickets.md, plus a hermetic
# scripts/lib/workspace.sh (via mk_ws_stub) so the hook's advisory subshell — which forces
# GOVERN_WS_ROOT="$MAIN" — reads a KNOWN in-scope REPOS list (alpha web). Echoes $T.
mk_main() {
  local T; T="$(mktemp -d)"
  mkdir -p "$T/main/queue"
  ( cd "$T/main" && git init -q && git config user.email t@t && git config user.name t \
      && printf '## #1 — seed\n' > queue/tickets.md && git add -A && git commit -q -m init )
  mk_ws_stub "$T/main"   # writes $T/main/scripts/lib/workspace.sh, REPOS=(alpha web)
  echo "$T"
}

# Run the Stop hook against sandbox <T> for a session whose transcript shows file-ticket.sh filing
# the tickets named in <filed...>. A ticket the session never touched is never named in the note.
sweep() { # <T> <session_id> <filed-number>...
  local root="$1" sid="$2" td tr n; shift 2; td="$(mktemp -d)"; tr="$root/tr.jsonl"
  python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"scripts/govern/file-ticket.sh x Low"}}]}}))' > "$tr"
  for n in "$@"; do
    python3 -c 'import json,sys; print(json.dumps({"type":"user","message":{"content":[{"type":"tool_result","content":"[govern] file-ticket: filed #"+sys.argv[1]+" - x"}]}}))' "$n" >> "$tr"
  done
  printf '{"session_id":"%s","cwd":"%s/main","transcript_path":"%s","stop_hook_active":false}' "$sid" "$root" "$tr" \
    | META_ROOT="$root/main" GOVERN_WS_ROOT="$root/main" TMPDIR="$td" bash -x "$SWEEP" 2>&1
}

assert_not_contains() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then
    printf 'FAIL - %s\n       [%s] UNEXPECTEDLY found in output\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

# ── 1. Out-of-scope ticket flagged; in-scope + no-Where NOT flagged ──
T="$(mk_main)"
cat > "$T/main/queue/tickets.md" <<'EOF'
## #10 — in-scope sub-repo work
**Severity:** MEDIUM
**Where:** `alpha/src/handler.ts`
**Observed:** targets a real sub-repo.

## #11 — external tool follow-up
**Severity:** LOW
**Where:** apollo-mcp integration (external tool, its own tracker)
**Observed:** shared this terminal but belongs elsewhere.

## #12 — no Where line
**Severity:** LOW
**Observed:** has no Where line at all.
EOF
out="$(sweep "$T" iso1 10 11 12)"
assert_contains     "$out" '"decision": "block"' "hook fires (the session filed tickets)"
assert_contains     "$out" 'Out of scope'        "out-of-scope ticket surfaces the isolation note"
assert_contains     "$out" '#11'                 "the external-tool ticket #11 is named in the advisory"
assert_not_contains "$out" '#10'                 "the in-scope sub-repo ticket #10 is NOT flagged"
assert_not_contains "$out" '#12'                 "the Where-less ticket #12 is NOT flagged"

# ── 2. All tickets in-scope → the hook still fires but NO isolation advisory ──
T="$(mk_main)"
cat > "$T/main/queue/tickets.md" <<'EOF'
## #20 — sub-repo work
**Severity:** MEDIUM
**Where:** `web/pages/index.tsx`
**Observed:** a real sub-repo.

## #21 — harness work
**Severity:** LOW
**Where:** `scripts/govern/spawn-worker.sh`
**Observed:** the harness itself.

## #22 — no Where
**Observed:** nothing targetable.
EOF
out="$(sweep "$T" iso2 20 21 22)"
assert_contains     "$out" '"decision": "block"' "hook still fires with only in-scope tickets"
assert_not_contains "$out" 'Out of scope'       "no note when every ticket is in-scope"

# ── 3. An out-of-scope ticket this session never touched is not named ──
T="$(mk_main)"
printf '## #30 — external\n**Severity:** LOW\n**Where:** apollo-mcp integration (external tool)\n\n## #31 — real\n**Where:** `web/a.ts`\n' > "$T/main/queue/tickets.md"
out="$(sweep "$T" iso3 31)"
assert_not_contains "$out" 'Out of scope' "an out-of-scope ticket the session did not touch is not named"

assert_done
