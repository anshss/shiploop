#!/usr/bin/env bash
# resolve-ticket.sh against the REAL land-resolution.sh, on a real repo with a real origin (the other
# resolve tests stub one side or the other):
#   1. one unmet Done-when clause leaves a block holding only that clause and the Landed line, and the
#      history row counts it; --accept-unmet deletes the block instead.
#   2. a group: each member's block holds only its own unmet clauses, whichever ticket is listed first.
#   3. a group where nobody landed files newTickets and touches no block.
#   4. land-resolution.sh's refusals arrive as resolve's exits 12, 16, 18 and 19, each worded by what
#      state the queue is in.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
for f in resolve-ticket.sh land-resolution.sh; do
  [[ -f "$DIR/../$f" ]] || { echo "SKIP: $f not found"; exit 77; }
done
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 77; }
export GOVERN_NO_PUSH=0

ROOTS=(); trap 'for r in "${ROOTS[@]}"; do rm -rf "$r"; done' EXIT
setup_case() { # sets T: a workspace on main, pushed, with tickets 40, 41 and 42
  T="$(cd "$(mktemp -d)" && pwd -P)"; ROOTS+=("$T")
  mk_ws_stub "$T"
  mkdir -p "$T/bin/lib" "$T/queue" "$T/governor/reports"
  cp "$DIR/../resolve-ticket.sh" "$DIR/../land-resolution.sh" "$T/bin/"
  if [[ -f "$DIR/../post-merge-check.sh" ]]; then cp "$DIR/../post-merge-check.sh" "$T/bin/"; fi
  cp "$DIR"/../lib/*.sh "$T/bin/lib/"
  # The PR merges, and MERGE_HOOK then changes the world: what land-resolution.sh meets is a state
  # that arose after every check resolve makes up front.
  cat > "$T/bin/merge-pr.sh" <<'STUB'
#!/usr/bin/env bash
[[ "${4:-}" != "--check" ]] || exit 0
eval "${MERGE_HOOK:-:}"
exit 0
STUB
  printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/gh"
  chmod +x "$T/bin"/*.sh "$T/bin/gh"
  {
    printf '# Tickets\n'
    for n in 40 41 42; do
      printf '\n---\n\n## #%s — ticket %s\n\n**Severity:** Low\n\n**Observed:** seen %s\n\n**Done when:** first %s; second %s\n' "$n" "$n" "$n" "$n" "$n"
    done
  } > "$T/queue/tickets.md"
  printf '/bin/\n/governor/\n/origin.git/\n' > "$T/.gitignore"
  git -C "$T" init -q -b main
  git -C "$T" config user.email t@t; git -C "$T" config user.name t
  git -C "$T" add -A; git -C "$T" commit -qm init
  git init -q --bare -b main "$T/origin.git"
  git -C "$T" remote add origin "$T/origin.git"
  git -C "$T" push -q -u origin main
  BEFORE="$(cat "$T/queue/tickets.md")"
}
resolve() { # <N> <report> [flag]... -> sets out, rc
  local n="$1" rep="$2"; shift 2
  rc=0
  out="$( cd "$T" && printf '%s' "$rep" | PATH="$T/bin:$PATH" bash "$T/bin/resolve-ticket.sh" "$n" "$@" 2>&1 )" || rc=$?
}
block() { awk -v h="## #$1 " 'index($0, h) == 1 { on = 1; print; next } /^## #/ || /^---$/ { on = 0 } on && NF' "$T/queue/tickets.md"; }
on_origin() { git -C "$T" show "origin/main:queue/tickets.md" 2>/dev/null; }
row() { jq -r '"\(.ticket) \(.status) \(.unmet // "-")"' "$T/governor/ticket-history.jsonl" 2>/dev/null | paste -sd'|' -; }
URL="https://github.com/acme/alpha/pull/9"
R="\"status\":\"resolved\",\"prs\":[{\"repo\":\"alpha\",\"number\":9,\"url\":\"$URL\"}]"
DW='"doneWhen":[{"clause":"first 40","verdict":"met"},{"clause":"second 40","verdict":"not met"},{"clause":"cut a release","verdict":"not applicable"}]'

# ── 1. a single ticket with one unmet clause ────────────────────────────────────────────────────
setup_case
resolve 40 "{$R,$DW}"
assert_eq "$rc/$(row)" "0/40 resolved 1" "1. it lands, and the row counts the unmet clause"
assert_eq "$(block 40)" "## #40 — ticket 40
**Severity:** Low
**Observed:** seen 40
**Done when:** second 40
**Landed:** $URL, $(date +%F); the clauses above remain" "1. the block holds only the unmet clause and the Landed line"
assert_eq "$(on_origin)" "$(cat "$T/queue/tickets.md")" "1. ...on origin too"
assert_contains "$out" "#40 stays in the queue with only its 1 unmet Done-when clause(s)" "1. ...and resolve says so"

setup_case
resolve 40 "{$R,$DW}" --accept-unmet
assert_eq "$rc/$(row)/$(block 40)" "0/40 resolved -/" "1. --accept-unmet deletes the block"
assert_contains "$(block 41)" "**Done when:** first 41; second 41" "1. ...and only that one"

# ── 2. a group whose array does not start with the ticket resolve was called on ─────────────────
setup_case
resolve 40 "{$R,\"doneWhen\":[{\"clause\":\"second 40\",\"verdict\":\"not met\"},{\"ticket\":41,\"clause\":\"first 41\",\"verdict\":\"not met\"}],
  \"tickets\":[{\"ticket\":42,\"status\":\"resolved\"},{\"ticket\":41,\"status\":\"resolved\"},{\"ticket\":40,\"status\":\"resolved\"}]}"
assert_eq "$rc/$(row)" "0/42 resolved -|41 resolved 1|40 resolved 1" "2. every member lands with its own count"
assert_eq "$(block 40 | command grep 'Done when')/$(block 41 | command grep 'Done when')/$(block 42)" \
  "**Done when:** second 40/**Done when:** first 41/" "2. a clause that names no ticket is #40's, not the first listed member's"

# ── 3. nobody landed ────────────────────────────────────────────────────────────────────────────
setup_case
resolve 40 "{$R,\"newTickets\":[{\"title\":\"found on the way\",\"body\":\"b\"}],\"tickets\":[{\"ticket\":40,\"status\":\"parked\"},{\"ticket\":41,\"status\":\"failed\"}]}"
assert_eq "$rc/$(row)" "15/40 parked -|41 failed -" "3. it books nobody"
assert_contains "$(on_origin)" "## #43 — found on the way" "3. ...but files the new ticket"
assert_eq "$(for n in 40 41 42; do block "$n"; done)" "$(for n in 40 41 42; do awk -v h="## #$n " 'index($0, h) == 1 { on = 1; print; next } /^## #/ || /^---$/ { on = 0 } on && NF' <<<"$BEFORE"; done)" \
  "3. ...and leaves every block as it was"

# ── 4. each refusal, met after the merge ────────────────────────────────────────────────────────
refusal() { # <exit> <merge hook> <expected text>
  setup_case
  export MERGE_HOOK="$2"
  resolve 40 "{$R}"
  unset MERGE_HOOK
  assert_eq "$rc/$(row)" "$1/" "4. exit $1, and no row claims a landing"
  assert_contains "$out" "$3" "4. exit $1 says what state the queue is in"
}
refusal 12 'echo "a hand edit" >> "$GOVERN_WS_ROOT/queue/tickets.md"' "queue not booked: the tickets file has uncommitted changes this run did not make"
assert_eq "$(cat "$T/queue/tickets.md")" "$BEFORE
a hand edit" "4. exit 12 leaves the hand edit and the blocks alone"
refusal 18 'git -C "$GOVERN_WS_ROOT" checkout -q -b feature' "ticket #40 NOT booked: the main checkout is not on main"
assert_eq "$(cat "$T/queue/tickets.md")" "$BEFORE" "4. exit 18 edits nothing"
refusal 19 'printf "#!/bin/sh\nexit 1\n" > "$GOVERN_WS_ROOT/.git/hooks/pre-commit"; chmod +x "$GOVERN_WS_ROOT/.git/hooks/pre-commit"' \
  "ticket #40 NOT booked: the commit failed"
assert_eq "$(git -C "$T" status --porcelain | cut -c4-)/$(block 40)/$(on_origin | command grep -c '^## #40 ')" "queue/tickets.md//1" "4. exit 19 leaves the edit in the file and nothing on origin"
refusal 16 'printf "#!/bin/sh\nexit 1\n" > "$GOVERN_WS_ROOT/origin.git/hooks/pre-receive"; chmod +x "$GOVERN_WS_ROOT/origin.git/hooks/pre-receive"' \
  "ticket #40 is committed on local main, but its push to origin/main failed"
assert_eq "$(block 40)/$(on_origin | command grep -c '^## #40 ')" "/1" "4. exit 16: gone from local main, still open on origin"

assert_done
