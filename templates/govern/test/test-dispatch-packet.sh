#!/usr/bin/env bash
# dispatch-packet.sh: everything a worker needs to start, written to disk instead of re-typed
# into a prompt or re-derived by the worker.
#
#   1. single ticket: worktree created (named t<N>), packet written with the ticket block verbatim,
#      the Worktree line; stdout is exactly the packet path then
#      the one-line dispatch prompt.
#      A saved report that is not resolved is put on the ledger first (1a).
#   2. --adopt reuse: a second call for the SAME tickets does not error on "path already exists"
#      and reuses the same packet path.
#   3. a named GROUP: the worktree is keyed on the PRIMARY (first-named) ticket, both ticket blocks
#      are in the packet, and the GOVERN_BATCH_MEMBER_TURNS line appears (single-ticket does not).
#   4. recorded gotchas: a **Paths:**-tagged CLAUDE.md entry matching a ticket's own path shows up
#      in the packet's "Recorded gotchas" section.
#   7. the Sub-repo CLAUDE.md line: a repo-prefixed path or a bare path that exists inside the
#      repo yields it; a bare path found nowhere, or a repo with no CLAUDE.md, yields none.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

DP="$DIR/../dispatch-packet.sh"
[[ -f "$DP" ]] || { echo "SKIP: dispatch-packet.sh not found"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

TICKETS_BODY='# Tickets

## #7 — tighten the alpha retry ladder

**Severity:** Low

**Where:** `alpha/retry.conf`

**Proposed solution:** cap it at three.

**Precision:** stated

Done when: the ladder stops at three.

---

## #8 — alpha: log every retry attempt

**Severity:** Low

**Proposed solution:** add one log line per retry.

**Precision:** open

Done when: a log line appears per retry.
'

setup_case() { # -> sets CASE_T; a real meta root + a real "alpha" sub-repo, worktree:new copied in
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mkdir -p "$t/scripts/worktree/lib" "$t/scripts/lib" "$t/alpha" "$t/queue" "$t/governor"
  cp "$DIR/../../worktree/new.sh" "$t/scripts/worktree/new.sh"
  cp "$DIR/../../worktree/lib/registry.sh" "$t/scripts/worktree/lib/registry.sh"
  mkdir -p "$t/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$t/scripts/govern/lib/"  # registry.sh sources lock.sh
  cp "$DIR/../../worktree/lib/base-ref.sh" "$t/scripts/worktree/lib/base-ref.sh"
  cat > "$t/scripts/lib/workspace.sh" <<EOF
ROOT_PM=npm
GITHUB_ORG=acme
WORKTREE_BASE="$t/wt"
REPOS=(alpha)
REPO_PORTS=("")
SLOT_PORT_STEP=10
wsp_repos_csv() { echo alpha; }
wsp_repo_port() { :; }
wsp_repo_slug() { printf 'acme/%s' "\$1"; }
wsp_repo_localdir() { printf '%s/%s' "$t" "\$1"; }
wsp_is_merge_repo() { return 1; }
EOF

  printf '%s' "$TICKETS_BODY" > "$t/queue/tickets.md"

  git -C "$t" init -q -b main
  git -C "$t" config user.email t@t; git -C "$t" config user.name t
  echo root > "$t/root.txt"; git -C "$t" add -A; git -C "$t" commit -qm init >/dev/null

  git -C "$t/alpha" init -q -b main
  git -C "$t/alpha" config user.email t@t; git -C "$t/alpha" config user.name t
  echo "retry = 5" > "$t/alpha/retry.conf"; git -C "$t/alpha" add -A; git -C "$t/alpha" commit -qm init >/dev/null

  export GOVERN_WS_ROOT="$t"
  export WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10
}
run_dp() { local errfile; errfile="$(mktemp)"; ( cd "$CASE_T" && bash "$DP" "$@" ) 2>"$errfile"; local rc=$?; rm -f "$errfile"; return $rc; }

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 1. single ticket
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
out1="$(run_dp 7)"; rc1=$?
assert_eq "$rc1" "0" "1. dispatch-packet exits 0 for a single ticket"
packet1="$(printf '%s\n' "$out1" | sed -n '1p')"
prompt1="$(printf '%s\n' "$out1" | sed -n '2p')"
assert_eq "$packet1" "$CASE_T/wt/t7/.dispatch-packet.md" "1. line 1 is the packet path, named t<N>"
assert_eq "$prompt1" "Resolve #7. Read your packet at $packet1 first and follow it." "1. line 2 is the exact one-line dispatch prompt"
assert_eq "$(printf '%s\n' "$out1" | wc -l | tr -d ' ')" "2" "1. stdout is EXACTLY two lines"
assert_eq "$([ -f "$packet1" ] && echo y || echo n)" "y" "1. the packet file exists"
pcontent1="$(cat "$packet1")"
assert_contains "$pcontent1" "## Ticket #7" "1. the packet names ticket #7"
assert_contains "$pcontent1" "tighten the alpha retry ladder" "1. the ticket's own heading is in the packet"
assert_contains "$pcontent1" "cap it at three" "1. the Proposed solution is in the packet verbatim"
assert_not_contains "$pcontent1" "Advisor-consult" "1. the packet carries no advisor-consult budget line"
assert_contains "$pcontent1" "Worktree: $CASE_T/wt/t7" "1. the worktree path is in the packet"
assert_not_contains "$pcontent1" "GOVERN_BATCH_MEMBER_TURNS" "1. a single-ticket packet carries no batch-turns line"
assert_not_contains "$pcontent1" "Wall-clock cap" "1. the packet carries no wall-clock cap line"
assert_not_contains "$pcontent1" "Operator rules" "1. a workspace whose preferences.md holds only the seed text adds no Operator rules section"
assert_not_contains "$pcontent1" "Created:" "1. the packet has no Created: line (the PACKET-CREATED stamp carries the time)"
assert_not_contains "$pcontent1" "Role:" "1. the packet has no Role: line"
rm -rf "$CASE_T"

# 1a. a failed attempt nobody resolved is on the ledger before the ticket is dispatched again
setup_case
mkdir -p "$CASE_T/governor/reports"; printf '{"status":"failed"}' > "$CASE_T/governor/reports/7.json"
run_dp 7 >/dev/null; run_dp 7 >/dev/null
assert_eq "$(jq -c '[.ticket, .status]' "$CASE_T/governor/ticket-history.jsonl" 2>/dev/null)" '[7,"failed"]' "1a. a saved failed report is booked once, on the next dispatch"
assert_eq "$(ls "$CASE_T/governor/reports" | grep -c '^7\.[0-9]*\.json$')" "1" "1a. ...and moved aside"
printf '{"status":"resolved"}' > "$CASE_T/governor/reports/7.json"; run_dp 7 >/dev/null
assert_eq "$([[ -e "$CASE_T/governor/reports/7.json" ]] && echo kept)" "kept" "1a. a resolved report is left for resolve"
rm -rf "$CASE_T"

# 1b. an answered escalation's rule line reaches the packet under "## Operator rules"
setup_case
mkdir -p "$CASE_T/governor"
printf '# Governor preferences\n\nseed text only\n\n## Auto-added rules (from answered escalations)\n- (#5, 2026-12-01) never rotate the staging key\n' > "$CASE_T/governor/preferences.md"
out1b="$(run_dp 7)"; packet1b="$(printf '%s\n' "$out1b" | sed -n '1p')"
assert_contains "$(cat "$packet1b")" "## Operator rules" "1b. a rule line adds the Operator rules section"
assert_contains "$(cat "$packet1b")" "never rotate the staging key" "1b. ...carrying the rule"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 2. --adopt reuse: a second call for the same ticket does not error, same packet path
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
out2a="$(run_dp 7)"
out2b="$(run_dp 7)"; rc2b=$?
assert_eq "$rc2b" "0" "2. a second dispatch for the same ticket does not error (adopts, not re-creates)"
assert_eq "$(printf '%s\n' "$out2a" | sed -n '1p')" "$(printf '%s\n' "$out2b" | sed -n '1p')" "2. the packet path is identical across both calls"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 3. a named group: worktree keyed on the PRIMARY, both blocks present, batch-turns line present
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
out3="$(run_dp 7,8)"; rc3=$?
assert_eq "$rc3" "0" "3. a group dispatch exits 0"
packet3="$(printf '%s\n' "$out3" | sed -n '1p')"
prompt3="$(printf '%s\n' "$out3" | sed -n '2p')"
assert_eq "$packet3" "$CASE_T/wt/t7/.dispatch-packet.md" "3. the worktree is keyed on the PRIMARY (first-named) ticket, #7"
assert_eq "$prompt3" "Resolve #7, #8. Read your packet at $packet3 first and follow it." "3. the prompt names both tickets, primary first"
pcontent3="$(cat "$packet3")"
assert_contains "$pcontent3" "## Ticket #7" "3. ticket #7's block is in the packet"
assert_contains "$pcontent3" "## Ticket #8" "3. ticket #8's block is in the packet too"
assert_contains "$pcontent3" "log every retry attempt" "3. #8's own heading is present"
assert_not_contains "$pcontent3" "Advisor-consult" "3. a multi-ticket packet carries no budget line either"
assert_contains "$pcontent3" "GOVERN_BATCH_MEMBER_TURNS: 60" "3. a multi-ticket packet carries the batch-turns default"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 4. recorded gotchas: a **Paths:**-tagged CLAUDE.md entry matching the ticket's own path
# ══════════════════════════════════════════════════════════════════════════════════════════════
export GOVERN_GOTCHA_INJECT=1   # assert.sh forces this off suite-wide; this is the test that opts back in
setup_case
cat > "$CASE_T/CLAUDE.md" <<'EOF'
## Recorded gotchas
### alpha's retry.conf silently caps at 10 upstream
**Paths:** alpha/retry.conf
Raising it past 10 needs a matching change in the alpha daemon's own config.
EOF
git -C "$CASE_T" add -A && git -C "$CASE_T" commit -qm "add gotcha" >/dev/null
out4="$(run_dp 7)"; rc4=$?
assert_eq "$rc4" "0" "4. dispatch-packet still exits 0 with a gotcha present"
packet4="$(printf '%s\n' "$out4" | sed -n '1p')"
assert_contains "$(cat "$packet4")" "silently caps at 10 upstream" "4. the recorded gotcha for the ticket's own path is folded into the packet"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 5. the dispatch record: one record per named ticket in .worktrees/registry.json (worktree, path,
#    branch, base, primary), read back by resolve/merge-pr/rm/reap/status; a re-dispatch rewrites it,
#    and nothing is written under governor/dispatch-worktrees/ any more
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
rec() { jq -c --arg n "$1" '(.tickets // {})[$n] // empty | {ticket, primary, worktree, path, branch, base, prs}' "$CASE_T/.worktrees/registry.json" 2>/dev/null; }
out5="$(run_dp 7)"; rc5=$?
assert_eq "$rc5" "0" "5. dispatch-packet exits 0"
assert_eq "$(rec 7)" "$(jq -cn --arg p "$CASE_T/wt/t7" '{ticket:7, primary:7, worktree:"t7", path:$p, branch:"t7", base:"", prs:[]}')" \
  "5. the ticket's record names its worktree, path, branch and (default) base"
assert_eq "$([[ -e "$CASE_T/governor/dispatch-worktrees" ]] && echo present || echo absent)" "absent" "5. no stamp file is written"
jq --arg n 7 '.tickets[$n].prs = [{"repo":"alpha","number":1,"url":"u"}]' "$CASE_T/.worktrees/registry.json" > "$CASE_T/reg.tmp" && mv "$CASE_T/reg.tmp" "$CASE_T/.worktrees/registry.json"
run_dp 7 >/dev/null
assert_eq "$(rec 7 | jq -c '.prs')" "[]" "5. a re-dispatch (--adopt) rewrites the record (a fresh attempt starts with no PRs)"
run_dp 7,8 >/dev/null
assert_eq "$(rec 8 | jq -c '[.ticket, .primary, .worktree]')" '[8,7,"t7"]' "5. a group dispatch records every member against the PRIMARY's worktree"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 6. validation records: one packet line naming every record whose covered paths overlap the
#    ticket's paths, each marked current or stale against HEAD; no line when none does
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
VR="$DIR/../validation-record.sh"
HEAD1="$(git -C "$CASE_T/alpha" rev-parse HEAD)"
( cd "$CASE_T" && GOVERN_WS_ROOT="$CASE_T" bash "$VR" --ticket 21 --title "VALIDATION: older retry check" --evidence "PASS" \
    --source test --gating self --sha "alpha=$HEAD1" --paths "alpha/retry.conf" >/dev/null 2>&1 )
( cd "$CASE_T" && GOVERN_WS_ROOT="$CASE_T" bash "$VR" --ticket 22 --title "VALIDATION: elsewhere" --evidence "PASS" \
    --source test --gating self --sha "alpha=$HEAD1" --paths "alpha/other/file.ts" >/dev/null 2>&1 )
echo "retry = 6" > "$CASE_T/alpha/retry.conf"
git -C "$CASE_T/alpha" commit -qam "raise retries"
HEAD2="$(git -C "$CASE_T/alpha" rev-parse HEAD)"
( cd "$CASE_T" && GOVERN_WS_ROOT="$CASE_T" bash "$VR" --ticket 20 --title "VALIDATION: retry ladder holds" --evidence "PASS" \
    --source test --gating self --sha "alpha=$HEAD2" --env prod --paths "alpha/retry.conf" --proved "ladder stops at three" >/dev/null 2>&1 )
out6="$(run_dp 7)"; rc6=$?
assert_eq "$rc6" "0" "6. dispatch-packet exits 0 with validation records present"
packet6="$(cat "$(printf '%s\n' "$out6" | sed -n '1p')")"
assert_eq "$(printf '%s\n' "$packet6" | grep -c '^Validation records for this Where: ')" "1" "6. exactly one validation-records line, when a record covers the ticket's Where"
assert_contains "$packet6" "Validation records for this Where: .claude/shiploop/validation/ticket-20-validation-retry-ladder-holds.md (current); " \
  "6. a record no later commit touched is listed first, marked current"
assert_contains "$packet6" "; .claude/shiploop/validation/ticket-21-validation-older-retry-check.md (stale: 1 commits since " \
  "6. a record a later covered commit touched is marked stale with the count"
assert_not_contains "$packet6" "ticket-22-validation-elsewhere" "6. a record covering other paths stays out"
assert_contains "$packet6" $'Validation records for this Where: .claude/shiploop/validation/ticket-20-validation-retry-ladder-holds.md (current); .claude/shiploop/validation/ticket-21-validation-older-retry-check.md (stale: 1 commits since '"$HEAD1"' in alpha, newest ' \
  "6. the whole line is one line, records in file order, each marked against HEAD"
rm -rf "$CASE_T"

setup_case
out6b="$(run_dp 7)"; packet6b="$(cat "$(printf '%s\n' "$out6b" | sed -n '1p')")"
assert_not_contains "$packet6b" "Validation records for this Where" "6. no record covering the ticket's paths: no line at all"
assert_eq "$(printf '%s\n' "$out6b" | wc -l | tr -d ' ')" "2" "6. stdout stays exactly two lines"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 7. Sub-repo CLAUDE.md line, by repo-prefixed and by bare repo-relative Where paths
# ══════════════════════════════════════════════════════════════════════════════════════════════
sub_case() { # <where path> <with CLAUDE.md: 1|0> -> packet text on stdout
  setup_case
  printf '%s' "$TICKETS_BODY" | sed "s|alpha/retry.conf|$1|" > "$CASE_T/queue/tickets.md"
  mkdir -p "$CASE_T/alpha/conf"; echo "retry = 5" > "$CASE_T/alpha/conf/retry.conf"
  if [[ "$2" == 1 ]]; then
    echo "# alpha rules" > "$CASE_T/alpha/CLAUDE.md"
  fi
  git -C "$CASE_T/alpha" add -A; git -C "$CASE_T/alpha" commit -qm rules >/dev/null
  local out; out="$(run_dp 7)"
  cat "$(printf '%s\n' "$out" | sed -n '1p')"
  rm -rf "$CASE_T"
}
assert_contains "$(sub_case 'conf/retry.conf' 1)" "/wt/t7/alpha/CLAUDE.md" "7. a bare path that exists in the repo yields the Sub-repo CLAUDE.md line"
assert_contains "$(sub_case 'alpha/conf/retry.conf' 1)" "Sub-repo CLAUDE.md: " "7. a repo-prefixed path still yields the line"
assert_not_contains "$(sub_case 'nowhere/missing.conf' 1)" "Sub-repo CLAUDE.md" "7. a bare path that exists in no repo adds nothing"
assert_not_contains "$(sub_case 'conf/retry.conf' 0)" "Sub-repo CLAUDE.md" "7. a repo without a CLAUDE.md adds nothing"

assert_done
