#!/usr/bin/env bash
# govern::ticket_paths: the path scope a ticket names, read through the one field rule. Proves:
#   (A) it returns the path tokens of the `**Files:**` field, then of the `**Where:**` field (bulleted,
#       colon-outside or plain label alike), backticked or bare, in that order; it drops shell
#       interpolations and globs, and reads only each field's first paragraph, so body prose after
#       a blank line never enters the scope.
# The overlap nudge, the batch checks, the packet's gotcha lookup and the pregate all key off it.
# Sandboxed: temp tickets.md, hermetic workspace stub; no network, no worker spawned.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

# Assertion: needle must NOT be present in haystack (assert.sh has no assert_absent).
assert_absent() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then printf 'FAIL - %s\n       [%s] unexpectedly present\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
mk_ws_stub "$ROOT/ws"
source "$DIR/../lib/common.sh"

TF="$ROOT/tickets.md"
cat > "$TF" <<'EOF'
## #1, spawn-worker knob
**Severity:** High

**Files:** templates/govern/spawn-worker.sh templates/govern/lib/common.sh

Body prose mentioning some/other/path.ts that must not enter the measured set.
---
## #3, spawn-worker retry
**Severity:** Medium

**Files:** templates/govern/resolve-ticket.sh templates/govern/spawn-worker.sh $WORKTREE_BASE/ticket-N
---
## #5, no paths at all
**Severity:** Medium

Where: the operator's judgment about how aggressive the default should be
---
## #6, a plain label is a field
**Severity:** Low

Where: templates/govern/spawn-worker.sh and templates/govern/lib/common.sh
---
##  #7 - Files then a bulleted Where
**Files:** templates/govern/lib/plan.sh
- **Where:** `templates/govern/dispatch.sh:37` and `templates/govern/lib/plan.sh`, also templates/govern/lib/pregate.sh

Later prose names templates/never/this.sh.
---
## #8 — colon outside the bold
**Where**: `templates/hooks/a.sh` (the hook)
---
EOF

# ── (A) measured-path derivation ────────────────────────────
assert_eq "$(govern::ticket_paths 1 "$TF" | tr '\n' ' ')" \
  "templates/govern/spawn-worker.sh templates/govern/lib/common.sh " \
  "A1: **Files:** yields the measured path list, in order"
assert_eq "$(govern::ticket_paths 3 "$TF" | tr '\n' ' ')" \
  "templates/govern/resolve-ticket.sh templates/govern/spawn-worker.sh " \
  "A2: \$VAR interpolation is dropped, not treated as a measured path"
assert_eq "$(govern::ticket_paths 5 "$TF")" "" "A3: a ticket declaring no path is unmeasured"
assert_eq "$(govern::ticket_paths 6 "$TF" | tr '\n' ' ')" \
  "templates/govern/spawn-worker.sh templates/govern/lib/common.sh " \
  "A4: a plain Where: field's bare paths are the scope"
assert_eq "$(govern::ticket_paths 7 "$TF" | tr '\n' ' ')" \
  "templates/govern/lib/plan.sh templates/govern/dispatch.sh templates/govern/lib/pregate.sh " \
  "A6: Files first, then a bulleted Where's backticked paths (file:line suffix dropped), deduped"
assert_eq "$(govern::ticket_paths 8 "$TF" | tr '\n' ' ')" \
  "templates/hooks/a.sh " \
  "A7: a colon-outside **Where**: label is the same field"
# Body prose must never leak into the measured set.
assert_absent "$(govern::ticket_paths 1 "$TF")" "some/other/path.ts" \
  "A5: body prose paths are not measured scope"

assert_done
