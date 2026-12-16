#!/usr/bin/env bash
# ticket-set.sh <N> <Label> (value on stdin): the one locked way to edit a ticket field.
#   1. two tickets carry the same labels: setting a field on one changes only that field of that
#      ticket (every other line of the file is byte-identical), keeps the label marker as written
#      (bulleted, colon outside, plain), and keeps the blank lines after the field.
#   2. a ticket without the field gets `**<Label>:**` after its last non-blank line; a multi-line
#      value reads back whole.
#   3. refusals write nothing: a ticket that is absent or headed twice, an empty value, a value
#      whose later line would parse as a heading (it would not read back as given).
#   4. a concurrent writer holding the bookkeep lock makes ticket-set WAIT, then proceed once the
#      holder releases.
#   5. in a git repo with an origin: the edit is committed (`docs(tickets): set <Label> on #N`) and
#      pushed, and a workspace with no governor/.ticket-seq gets one raised to the file max.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
TS="$DIR/../ticket-set.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor"
TF="$T/queue/tickets.md"
cat > "$TF" <<'EOF'
# Tickets

## #1 — first

**Severity:** Low
**Where:** `alpha/one.sh`
**Done when:** one is done

---

##  #2 - second, bulleted where

**Severity:** Low
- **Where:** `alpha/two.sh`
  still the where

**Done when:** two is done

---

## #3 — third, colon outside and plain

**Severity**: Medium
Done when: three is done

---
EOF
set_field() { printf '%s' "$3" | GOVERN_WS_ROOT="$T" bash "$TS" "$1" "$2" 2>"$T/err"; }
source "$DIR/../lib/common.sh"
set +e   # diff and the refusal cases below return non-zero on purpose

# ── 1. only that field of that ticket ─────────────────────────────────────────────────────────────
cp "$TF" "$T/before.md"
set_field 2 Where 'alpha/two-new.sh'; rc=$?
assert_eq "$rc" "0" "1. setting #2 Where exits 0"
assert_eq "$(govern::ticket_field 2 Where "$TF")" "alpha/two-new.sh" "1. #2 Where reads back as the new value"
assert_eq "$(govern::ticket_field 1 Where "$TF")" "alpha/one.sh" "1. #1 Where (same label) is untouched"
d="$(diff "$T/before.md" "$TF")"
assert_eq "$d" "$(printf '%s\n' '14,15c14' '< - **Where:** `alpha/two.sh`' '<   still the where' '---' '> - **Where:** alpha/two-new.sh')" \
  "1. the diff is exactly #2's Where lines, bullet marker kept, the blank line after it kept"
cp "$TF" "$T/before.md"
set_field 3 'Done when' $'three is really done\n- and verified'; rc=$?
assert_eq "$rc" "0" "1. setting a plain-label field exits 0"
assert_contains "$(diff "$T/before.md" "$TF")" "> Done when: three is really done" "1. the plain label marker is kept as written"
assert_eq "$(govern::ticket_field 3 'Done when' "$TF")" $'three is really done\n- and verified' "1. a multi-line value reads back whole"
assert_eq "$(govern::ticket_field 1 'Done when' "$TF")" "one is done" "1. #1 Done when is untouched"
assert_eq "$(govern::ticket_field 2 'Done when' "$TF")" "two is done" "1. #2 Done when is untouched"

# ── 2. an absent field is added ───────────────────────────────────────────────────────────────────
set_field 1 'Proposed solution' $'Rewrite one.sh.\n\nThen test it.'; rc=$?
assert_eq "$rc" "0" "2. adding an absent field exits 0"
assert_eq "$(govern::ticket_proposal 1 "$TF")" $'Rewrite one.sh.\n\nThen test it.' "2. the added proposal reads back, paragraphs included"
assert_contains "$(govern::ticket_block 1 "$TF")" $'**Done when:** one is done\n**Proposed solution:** Rewrite one.sh.' \
  "2. it lands after the block's last non-blank line"
assert_eq "$(govern::duplicate_ticket_headings "$TF")" "" "2. the file still has no duplicate heading"

# ── 3. refusals write nothing ─────────────────────────────────────────────────────────────────────
cp "$TF" "$T/before.md"
set_field 9 Where 'x'; rc=$?
assert_eq "$rc" "1" "3. an absent ticket refuses"
set_field 2 Where ''; rc=$?
assert_eq "$([[ "$rc" -ne 0 ]] && echo refused || echo "rc=$rc")" "refused" "3. an empty value refuses"
set_field 2 Where $'alpha/x.sh\n## #7 — not a value'; rc=$?
assert_eq "$rc" "1" "3. a value line that parses as a heading refuses"
assert_contains "$(cat "$T/err")" "does not read back" "3. ...saying why"
assert_eq "$(diff "$T/before.md" "$TF")" "" "3. no refusal changed the file"
cp "$TF" "$T/pre-dup.md"
printf '\n## #2 — a second heading for two\n\n---\n' >> "$TF"; cp "$TF" "$T/before.md"
set_field 2 Where 'x'; rc=$?
assert_eq "$rc" "1" "3. a ticket headed twice refuses"
assert_eq "$(diff "$T/before.md" "$TF")" "" "3. ...and changes nothing"
cp "$T/pre-dup.md" "$TF"

# ── 4. a concurrent writer waits on the lock ──────────────────────────────────────────────────────
LOCK="$T/governor/.bookkeep.lock"
( govern::_lock_claim "$LOCK" && sleep 3 && govern::lock_release "$LOCK" ) & holder=$!
bg_reap "$holder"
for _ in $(seq 1 50); do [[ -d "$LOCK" ]] && break; sleep 0.1; done
start="$(date +%s)"
set_field 1 Where 'alpha/one-after-lock.sh'; rc=$?
elapsed=$(( $(date +%s) - start ))
assert_eq "$rc" "0" "4. ticket-set proceeds once the holder releases"
assert_eq "$([[ "$elapsed" -ge 2 ]] && echo waited || echo "did not wait (${elapsed}s)")" "waited" "4. ...after waiting on the held lock"
assert_eq "$(govern::ticket_field 1 Where "$TF")" "alpha/one-after-lock.sh" "4. ...and the field is set"
wait "$holder" 2>/dev/null

# ── 5. commit + push, and the seq file is raised ─────────────────────────────────────────────────
G="$(mktemp -d)"
mk_ws_stub "$G"
mkdir -p "$G/queue" "$G/governor"
cp "$T/pre-dup.md" "$G/queue/tickets.md"
( cd "$G" && git init -q && git config user.email t@t && git config user.name t && git checkout -q -b main )
git -C "$G" add -A; git -C "$G" commit -qm init
git init -q --bare "$G/origin.git"
git -C "$G" remote add origin "$G/origin.git"
git -C "$G" push -q origin main
out="$(printf 'alpha/three.sh\n' | GOVERN_WS_ROOT="$G" GOVERN_NO_PUSH=0 bash "$TS" 3 Where 2>&1)"; rc=$?
assert_eq "$rc" "0" "5. ticket-set in a repo with an origin exits 0"
assert_eq "$(git -C "$G" log -1 --format=%s)" "docs(tickets): set Where on #3" "5. the edit is committed under its own subject"
assert_contains "$(git -C "$G" show origin/main:queue/tickets.md)" "**Where:** alpha/three.sh" "5. ...and pushed to origin/main"
assert_eq "$(tr -dc '0-9' < "$G/governor/.ticket-seq")" "3" "5. a missing seq file is raised to the file max"
assert_eq "$(git -C "$G" status --porcelain -- queue/tickets.md)" "" "5. the tickets file is left clean"
rm -rf "$G"

assert_done
