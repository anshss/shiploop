#!/usr/bin/env bash
# Proves the duplicate `**Severity:**` field detector: a ticket carrying two fields is flagged,
# a clean queue passes. Negative controls: prose and backticked mentions of the field marker
# never match the LINE-ANCHORED regex, and a clean file returns rc 0.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
source "$DIR/../lib/common.sh"
set +e   # rc-expecting calls below (duplicate_severity_fields returns 1 on a hit) need -e off

# A prose or backticked mention of the field marker is NOT a field (a LINE STARTING with the bare
# marker is one — the anchor matches the line, not the markdown).
if [[ '`**Severity:**`' =~ $GOVERN_SEVERITY_FIELD_RE ]]; then
  echo "FAIL - backticked field mention matched the anchored regex"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - backticked mention does not match the anchored regex"
fi
if printf '%s\n' "prose mentions **Severity:** mid-line" | grep -E "$GOVERN_SEVERITY_FIELD_RE" -q; then
  echo "FAIL - mid-line mention matched the LINE-ANCHORED regex"; ASSERT_FAILS=$((ASSERT_FAILS+1))
else
  echo "ok   - mid-line mention does not match the anchored regex"
fi

# duplicate_severity_fields: two fields in one block → flagged `#N ×count`, rc 1; clean → rc 0.
cat > "$T/tickets.md" <<'EOF'
## #700 — clean ticket
**Severity:** High
body
---
## #701 — body carries its own Severity copy
**Severity:** Medium

**Severity:** High — a caller restated it in the body

---
EOF
out="$(govern::duplicate_severity_fields "$T/tickets.md")"
rc=$?
assert_eq "$rc" "1" "a two-field ticket fails the duplicate-severity check"
assert_contains "$out" "#701 ×2" "the offending ticket number is named with its count"
assert_not_contains "$out" "#700" "the clean ticket is not flagged"
assert_eq "$(govern::duplicate_severity_fields "$T/nope.md")" "" "missing file is silently clean"

assert_done
