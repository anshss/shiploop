#!/usr/bin/env bash
# One queue in every heading and field shape the fleet writes, read by each consumer of the format.
# Every consumer goes through lib/tickets.sh, so each must give the same answer for every ticket:
#   ##  #N (two spaces), em dash and hyphen titles; `**Where:**`, bulleted `- **Where:**`,
#   `**Where**:` (colon outside the bold) and plain `Where:`; the same shapes for Done when and
#   Severity. Each ticket names one sub-repo path in its Where.
#   dispatch     dispatch.sh --print-blocks shows every ticket's Done when and Proposed solution
#   packet       dispatch-packet.sh writes every ticket's block and resolves its sub-repo from the Where
#   plan         the batch check resolves every ticket to the same sub-repo (one group, no drop)
#   pregate      govern::pregate_where_paths finds every ticket's Where file
#   lint         lint-tickets.sh passes the clean queue, and sees a two-space heading collide
#   externalize  govern::externalize_candidates stages every Low ticket that targets the sub-repo
# A heading or field quoted inside a ``` fence is content to all of them.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts/worktree/lib" "$T/scripts/lib" "$T/scripts/govern/lib" "$T/alpha" "$T/queue" "$T/governor"
cp "$DIR/../../worktree/new.sh" "$T/scripts/worktree/new.sh"
cp "$DIR/../../worktree/lib/registry.sh" "$DIR/../../worktree/lib/base-ref.sh" "$T/scripts/worktree/lib/"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"
cat > "$T/scripts/lib/workspace.sh" <<EOF
ROOT_PM=npm
GITHUB_ORG=acme
WORKTREE_BASE="$T/wt"
REPOS=(alpha)
REPO_PORTS=("")
SLOT_PORT_STEP=10
wsp_repos_csv() { echo alpha; }
wsp_repo_port() { :; }
wsp_repo_slug() { printf 'acme/%s' "\$1"; }
wsp_repo_localdir() { printf '%s/%s' "$T" "\$1"; }
wsp_is_merge_repo() { return 1; }
EOF

cat > "$T/queue/tickets.md" <<'EOF'
# Tickets

<!--
  ## #99 — an example inside the seed's comment, never a ticket

  **Where:** `alpha/never.conf`
-->

## #1 — em dash, bold fields

**Severity:** Low
**Where:** `alpha/one.conf` (the retry ladder)
**Proposed solution:** cap one at three.
**Done when:** one stops at three.

---

##  #2 - hyphen title, two spaces, bulleted fields

- **Severity:** Low
- **Where:** alpha/two.conf
- **Proposed solution:** cap two at three.
- **Done when:** two stops at three.

```
## #1 — a quoted heading is content
**Where:** `alpha/quoted.conf`
```

---

## #3 — colon outside the bold

**Severity**: Low
**Where**: `alpha/three.conf`
**Proposed solution**: cap three at three.
**Done when**: three stops at three.

---

## #4 - plain labels

Severity: Low
Where: `alpha/four.conf`
Proposed solution: cap four at three.
Done when: four stops at three.

---
EOF

git -C "$T" init -q -b main
git -C "$T" config user.email t@t; git -C "$T" config user.name t
echo root > "$T/root.txt"; git -C "$T" add -A; git -C "$T" commit -qm init >/dev/null
git -C "$T/alpha" init -q -b main
git -C "$T/alpha" config user.email t@t; git -C "$T/alpha" config user.name t
for f in one two three four; do echo "retry = 5" > "$T/alpha/$f.conf"; done
echo "# alpha rules" > "$T/alpha/CLAUDE.md"
git -C "$T/alpha" add -A; git -C "$T/alpha" commit -qm init >/dev/null

export GOVERN_WS_ROOT="$T" WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10
TF="$T/queue/tickets.md"
NUMS="1 2 3 4"
WORD=(x one two three four)

# ── the module itself: the same four tickets, the comment and the fence invisible ────────────────
source "$DIR/../lib/common.sh"
set +e
assert_eq "$(govern::ticket_numbers "$TF" | tr '\n' ' ')" "1 2 3 4 " "module: four tickets, the comment example and the fenced quote are not headings"

# ── dispatch ─────────────────────────────────────────────────────────────────────────────────────
out="$(bash "$DIR/../dispatch.sh" --print-blocks 1,2,3,4 2>&1)"
for n in $NUMS; do
  w="${WORD[$n]}"
  assert_contains "$out" "$w stops at three." "dispatch: #$n's Done when is found"
  assert_contains "$out" "cap $w at three." "dispatch: #$n's Proposed solution is found"
done
assert_not_contains "$out" "(none found)" "dispatch: no ticket reads as missing a field"

# ── packet ───────────────────────────────────────────────────────────────────────────────────────
for n in $NUMS; do
  w="${WORD[$n]}"
  pk="$(cd "$T" && bash "$DIR/../dispatch-packet.sh" "$n" 2>/dev/null | sed -n '1p')"
  pc="$(cat "$pk" 2>/dev/null)"
  assert_contains "$pc" "## Ticket #$n" "packet: #$n's packet names it"
  assert_contains "$pc" "$w stops at three." "packet: #$n's block is carried whole"
  assert_contains "$pc" "Sub-repo CLAUDE.md: $T/wt/t$n/alpha/CLAUDE.md" "packet: #$n's Where resolves its sub-repo"
done
assert_not_contains "$(cat "$T/wt/t1/.dispatch-packet.md")" "a quoted heading is content" "packet: #1's block stops at #2, the fenced quote stays in #2"
assert_contains "$(cat "$T/wt/t2/.dispatch-packet.md")" "a quoted heading is content" "packet: #2's block keeps its fenced quote"

# ── plan ─────────────────────────────────────────────────────────────────────────────────────────
pdc_gate_one() { echo proceed; }
source "$DIR/../lib/plan.sh"
set +e
for n in $NUMS; do
  assert_eq "$(_pdc_repo_for_ticket "$n")" "alpha" "plan: #$n resolves to sub-repo alpha"
done

# ── pregate ──────────────────────────────────────────────────────────────────────────────────────
for n in $NUMS; do
  got="$(GOVERN_PREGATE_LIVE_ROOT="$T" GOVERN_PREGATE_PREFIXES="alpha/" govern::pregate_where_paths "$n" "$TF")"
  assert_eq "$got" "alpha/${WORD[$n]}.conf" "pregate: #$n's Where file is found"
done

# ── lint ─────────────────────────────────────────────────────────────────────────────────────────
out="$(bash "$DIR/../lint-tickets.sh" "$TF" 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "lint: the mixed-shape queue is clean"
cp "$TF" "$T/dup.md"; printf '\n##  #3 — a second three\n\n**Severity:** Low\n\n---\n' >> "$T/dup.md"
out="$(bash "$DIR/../lint-tickets.sh" "$T/dup.md" 2>/dev/null)"; rc=$?
assert_eq "$rc" "1" "lint: a two-space heading reusing #3 fails"
assert_contains "$out" "HEADING #3 ×2" "lint: ...and is counted as #3, the heading every reader sees"

# ── externalize ──────────────────────────────────────────────────────────────────────────────────
got="$(GOVERN_EXTERNALIZE_SUBREPO=alpha govern::externalize_candidates "$TF" | tr '\n' ' ')"
assert_eq "$got" "1 2 3 4 " "externalize: every Low ticket targeting alpha is a candidate, in every shape"

assert_done
