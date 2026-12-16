#!/usr/bin/env bash
# file-ticket.sh had ZERO dedup before this — only collision-safe numbering and a heading-collision
# lint. That gap is exactly how two tickets can get filed for the identical root cause, needing a
# manual supervisor merge. This proves the cheap word-overlap flag:
#   1. a title overlapping an existing ticket's title is FILED (never blocked), and the filer is
#      told "possible duplicate of #M" on stderr; nothing is written into the ticket body.
#   2. an unrelated title is filed with no advisory.
#   3. numbering / seq bumping is unaffected by the flag (still collision-safe).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
FILE_TICKET="$DIR/../file-ticket.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" 2>/dev/null || true
mkdir -p "$T/governor"

cat > "$T/queue/tickets.md" <<'EOF'
# Tickets

## #900 — publish failed on v0.5.3 and v0.5.4 — release wrapper stuck at old version

**Severity:** High

body one

---
EOF

# 1. overlapping title → filed, and the FILER is told it looks like a duplicate of #900. The note
# goes to stderr, never into the ticket body: a body marker outlives the question it raised.
got="$(printf 'Where: x\nObserved: publish keeps failing\nDone when: y\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "publish failed on v0.5.5 — wrapper stuck at old version" Low 2>"$T/err1")"
assert_eq "$got" "901" "overlapping title still files normally (#901)"
assert_contains "$(cat "$T/err1")" "possible duplicate of #900" "the filer is told it looks like a duplicate of #900"
assert_not_contains "$(cat "$T/queue/tickets.md")" "possible duplicate" "the advisory is not written into the queue"
assert_eq "$(grep -c '^## #901 —' "$T/queue/tickets.md")" "1" "ticket #901 block appended despite the flag"

# 2. unrelated title → filed with NO advisory.
got2="$(printf 'Where: y\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "unrelated layout regression in an unrelated panel" Low 2>"$T/err2")"
assert_eq "$got2" "902" "unrelated title still files normally (#902)"
assert_not_contains "$(cat "$T/err2")" "possible duplicate" "unrelated ticket #902 NOT flagged"

# 3. no shared title words, but the Where field names a file an open ticket's Where also names:
# flagged, naming the shared path.
cat >> "$T/queue/tickets.md" <<'EOF'

## #903 — gate misfires on parked entries

**Severity:** Low

**Where:** scripts/govern/guard-thing.sh (the gate), docs/other.md

body three

---
EOF
got3="$(printf 'Where: `scripts/govern/guard-thing.sh` lines 10-20\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "agents bypass restrictions silently" Low 2>"$T/err3")"
assert_eq "$got3" "904" "path-overlap ticket still files normally (#904)"
assert_contains "$(cat "$T/err3")" "possible duplicate of #903 (both name scripts/govern/guard-thing.sh)" "flagged via shared Where path, path named"

# 4. different path, no title overlap: no advisory.
got4="$(printf 'Where: scripts/govern/other-thing.sh\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "completely separate subject matter here" Low 2>"$T/err4")"
assert_eq "$got4" "905" "no-overlap ticket files normally (#905)"
assert_not_contains "$(cat "$T/err4")" "possible duplicate" "ticket #905 with no shared path NOT flagged"

# 5. open ticket's Where is a bullet list naming the file on its second bullet; the new ticket names
# it on a single Where line: flagged, path named.
cat >> "$T/queue/tickets.md" <<'EOF'

## #906 — pager stalls on empty queue

**Severity:** Low

**Where:**
- `lib/alpha.sh`: the loop
- `lib/pager-core.sh`: the retry

**Observed:** something

---
EOF
got6="$(printf 'Where: lib/pager-core.sh\nDone when: z\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "notifications vanish quietly" Low 2>"$T/err6")"
assert_contains "$(cat "$T/err6")" "possible duplicate of #906 (both name lib/pager-core.sh)" "bullet-list Where block is scanned"

assert_done
