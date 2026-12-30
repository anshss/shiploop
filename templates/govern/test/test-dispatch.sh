#!/usr/bin/env bash
# dispatch.sh: one command that runs the pre-dispatch gates, writes the packet (with its Model:
# line) and prints the ticket's own Proposed solution and Done when blocks plus the ready Agent call.
#
#   1. a proceeding ticket prints both blocks verbatim and an Agent call carrying the packet prompt,
#      with NO model param for the default sonnet.
#   2. --model opus records `Model: opus` in the packet and puts model: "opus" in the printed call.
#   3. a `skip:` verdict is passed through and writes no packet (negative control for 1).
#   4. a bad --model alias is refused.
#   5. a comma group prints one call naming the primary and both tickets' blocks.
#   6. a printed call is recorded in governor/picks.jsonl with basis null, a skip records nothing, and
#      the same batch again within the hour adds nothing.
#   7. --over, --why and --suggested reach the row, on a first run and as a late answer to the
#      reminder; an override prints the ones from earlier days and not today's.
#   8. a wrong pick flag is refused before any gate runs.
#   9. a picks file that cannot be written does not stop the dispatch.
#  10. the focus Area and Leanings print under the verdict, Declined does not.
#  11. --again reaches the gate script, ahead of the batches.
#  12. against the real gate, a ticket with a live worker is skipped and unrecorded, alone and in a
#      plan, and --again dispatches it.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

DS="$DIR/../dispatch.sh"
[[ -f "$DS" ]] || { echo "SKIP: dispatch.sh not found"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

TICKETS_BODY='# Tickets

## #7 — tighten the alpha retry ladder

**Severity:** Low

**Where:** `alpha/retry.conf`

**Done when:** the ladder stops at three, and a test pins it.

**Proposed solution:** cap it at three.
Edit retry.conf only.

**Pre-approvals:**
- If the ladder file is missing, create it without asking.

**Precision:** stated

---

## #8 — alpha: log every retry attempt

**Severity:** Low

**Where:** `alpha/retry.conf`

**Proposed solution:** add one log line per retry.

**Precision:** stated

Done when: a log line appears per retry.

---

## #9 — ops: rotate the provider credential by hand

**Severity:** Low

**NOT govern-automatable:** requires a human in a third-party console.

**Proposed solution:** n/a

Done when: rotated.
'

setup_case() { # sets CASE_T; a real meta root + a real "alpha" sub-repo, worktree:new copied in
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mkdir -p "$t/scripts/worktree/lib" "$t/scripts/lib" "$t/alpha" "$t/queue" "$t/governor"
  cp "$DIR/../../worktree/new.sh" "$t/scripts/worktree/new.sh"
  cp "$DIR/../../worktree/lib/registry.sh" "$t/scripts/worktree/lib/registry.sh"
  mkdir -p "$t/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$t/scripts/govern/lib/"  # registry.sh sources lock.sh
  cp "$DIR/../../worktree/lib/base-ref.sh" "$t/scripts/worktree/lib/base-ref.sh"
  cat > "$t/scripts/lib/workspace.sh" <<EOF2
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
EOF2
  printf '%s' "$TICKETS_BODY" > "$t/queue/tickets.md"
  git -C "$t" init -q -b main
  git -C "$t" config user.email t@t; git -C "$t" config user.name t
  echo root > "$t/root.txt"; git -C "$t" add -A; git -C "$t" commit -qm init >/dev/null
  git -C "$t/alpha" init -q -b main
  git -C "$t/alpha" config user.email t@t; git -C "$t/alpha" config user.name t
  echo "retry = 5" > "$t/alpha/retry.conf"; git -C "$t/alpha" add -A; git -C "$t/alpha" commit -qm init >/dev/null
  export GOVERN_WS_ROOT="$t"
  export WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10 GOVERN_MIN_FREE_GB=0
}
run_ds() { ( cd "$CASE_T" && bash "$DS" "$@" ) 2>/dev/null; }

# 1. proceeding ticket, default model
setup_case
out="$(run_ds 7)"; rc=$?
assert_eq "$rc" "0" "1. dispatch exits 0"
assert_contains "$out" "cap it at three." "1. the Proposed solution is printed"
assert_contains "$out" "Edit retry.conf only." "1. a multi-line Proposed solution is printed whole"
assert_not_contains "$out" "Precision:" "1. the Proposed solution block stops at the next field"
assert_contains "$out" "the ladder stops at three, and a test pins it." "1. the Done when block is printed"
assert_contains "$out" "If the ladder file is missing, create it without asking." "1. the ticket's Pre-approvals field is printed"
assert_not_contains "$out" "Wall-clock cap" "1. dispatch prints no wall-clock cap"
assert_contains "$out" 'subagent_type: "shiploop:worker"' "1. the Agent call names the plugin-served worker type"
assert_contains "$out" 'name: "worker-7"' "1. the Agent call names worker-<N>"
assert_contains "$out" "Resolve #7. Read your packet at $CASE_T/wt/t7/.dispatch-packet.md first and follow it." "1. the prompt is the packet line"
assert_not_contains "$out" "model:" "1. sonnet is the default: no model param in the call"
rm -rf "$CASE_T"

# 2. --model opus
setup_case
out="$(run_ds 7 --model opus)"; rc=$?
assert_eq "$rc" "0" "2. dispatch --model opus exits 0"
assert_contains "$out" 'model: "opus",' "2. the printed call carries the opus model param"
rm -rf "$CASE_T"

# 3. skip passes through, no packet written
setup_case
out="$(run_ds 9)"; rc=$?
assert_eq "$rc" "0" "3. a skip verdict is not an error"
assert_contains "$out" "skip: body marked" "3. the pre-dispatch skip line is passed through"
assert_not_contains "$out" 'subagent_type' "3. no Agent call is printed for a skipped ticket"
assert_eq "$([ -e "$CASE_T/wt/t9" ] && echo y || echo n)" "n" "3. no worktree or packet is created for a skipped ticket"
rm -rf "$CASE_T"

# 4. bad alias
setup_case
out="$(run_ds 7 --model gpt 2>&1)"; rc=$?
assert_eq "$([ "$rc" -ne 0 ] && echo y || echo n)" "y" "4. an unknown --model alias is refused"
rm -rf "$CASE_T"

# 5. group
setup_case
out="$(run_ds 7,8)"; rc=$?
assert_eq "$rc" "0" "5. a group dispatch exits 0"
assert_contains "$out" "cap it at three." "5. the first member's proposal is printed"
assert_contains "$out" "add one log line per retry." "5. the second member's proposal is printed"
assert_contains "$out" "a log line appears per retry." "5. a plain-text Done when line is printed too"
assert_contains "$out" 'name: "worker-7"' "5. the call is named for the primary"
assert_contains "$out" "Resolve #7, #8." "5. the prompt names both tickets"
rm -rf "$CASE_T"

# 6. picks are recorded from what happened
picks() { cat "$CASE_T/governor/picks.jsonl" 2>/dev/null; }
rows() { picks | wc -l | tr -d ' '; }
setup_case
out="$(run_ds 7)"
assert_eq "$(rows)" "1" "6. a printed call records one row"
assert_eq "$(picks | jq -c '[.basis, .over, .why, .left, (.tickets[0] | .n, .title, .severity)]')" \
  '[null,[],null,[8,9],7,"tighten the alpha retry ladder","Low"]' "6. a plain dispatch writes basis null, the ticket and what was left"
assert_contains "$(printf '%s\n' "$out" | tail -n 1)" "--over" "6. the output ends with the reminder that names --over"
run_ds 7 >/dev/null
assert_eq "$(rows)" "1" "6. the same batch again within the hour adds nothing"
run_ds 9 >/dev/null
assert_eq "$(rows)" "1" "6. a skipped ticket records nothing"
rm -rf "$CASE_T"

# 7. the flags
setup_case
yest="$(( $(date +%s) - 2 * 86400 ))"
yest="$(date -u -r "$yest" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$yest" +%Y-%m-%dT%H:%M:%SZ)"
out="$(run_ds 7 --over 8 --why 'find "misses" first')"
assert_eq "$(picks | jq -c '[.basis, .over, .why]')" '["override",[8],"find \"misses\" first"]' "7. --over and --why reach the row"
assert_not_contains "$out" "Overrides from earlier days" "7. an override made today is not shown as an earlier one"
assert_not_contains "$out" "run this again with --over" "7. no reminder when a pick flag was passed"
printf 'not json\n{"ts":"%s","tickets":[{"n":3,"title":"an older pick","severity":"High"}],"left":[],"basis":"override","over":[4],"why":"misses"}\n' "$yest" >> "$CASE_T/governor/picks.jsonl"
out="$(run_ds 8 --over 7)"
assert_contains "$out" "Overrides from earlier days" "7. a second override prints the earlier day's"
assert_contains "$out" '#3 (High) an older pick OVER #4: "misses"' "7. the earlier row is readable"
assert_not_contains "$out" "tighten the alpha retry ladder OVER" "7. today's row is left out"
rm -rf "$CASE_T"
setup_case
run_ds 7 >/dev/null; run_ds 7 --suggested >/dev/null; run_ds 7 --over 8 >/dev/null
assert_eq "$(picks | jq -c '[.basis, .over]')" '["suggested",[]]' "7. a forgotten flag fills the row once, and a stated basis is not replaced"
rm -rf "$CASE_T"

# 8. a wrong flag is refused before the gates: no verdict, no worktree, no row
setup_case
refused() { # <label> <args...>
  local label="$1" o r; shift
  o="$( ( cd "$CASE_T" && bash "$DS" "$@" ) 2>&1)"; r=$?
  assert_eq "$([ "$r" -ne 0 ] && echo refused)" "refused" "8. $label is refused"
  assert_not_contains "$o" "proceed" "8. $label is refused before any gate runs"
}
refused "--over with a word" 7 --over abc
refused "--over naming a ticket in the batch" 7,8 --over 8
refused "--over naming no open ticket" 7 --over 99
refused "--over together with --suggested" 7 --over 8 --suggested
refused "--why without --over" 7 --why "because"
assert_eq "$([ -e "$CASE_T/wt/t7" ] || [ -e "$CASE_T/governor/picks.jsonl" ] && echo y || echo n)" "n" "8. nothing was created"
rm -rf "$CASE_T"

# 9. an unwritable record
setup_case
mkdir -p "$CASE_T/governor/picks.jsonl"
out="$(run_ds 7)"; rc=$?
assert_eq "$rc" "0" "9. a failed write does not fail the dispatch"
assert_contains "$out" 'name: "worker-7"' "9. the call is still printed"
rm -rf "$CASE_T"

# 10. the focus
setup_case
printf 'Set: 2026-12-23\nArea: retries\nIn play:\nOut:\nLeanings:\n- [stated 2026-12-23] finding comes first\nDeclined:\n- [2026-12-23] cheap first\n' > "$CASE_T/queue/focus.md"
out="$(run_ds 7)"
assert_contains "$(printf '%s\n' "$out" | sed -n '1,2p')" "Focus area: retries" "10. the Area prints right under the verdict"
assert_contains "$out" "finding comes first" "10. the leanings print"
assert_not_contains "$out" "cheap first" "10. a declined lean does not"
rm -rf "$CASE_T"

# 11. --again, against a gate script that prints what it was called with
setup_case
S="$CASE_T/stub"; mkdir -p "$S"
cp -R "$DIR/../lib" "$S/lib"; cp "$DS" "$S/dispatch.sh"
printf '#!/usr/bin/env bash\necho "skip: gate got: $*"\n' > "$S/pre-dispatch-check.sh"
assert_contains "$(cd "$CASE_T" && bash "$S/dispatch.sh" 7 --again 8 2>/dev/null)" "gate got: --again 7 8" "11. --again reaches the gate"
assert_contains "$(cd "$CASE_T" && bash "$S/dispatch.sh" 7 8 2>/dev/null)" "gate got: 7 8" "11. without it the gate gets only the batches"
rm -rf "$CASE_T"

# 12. --again through the real gate
setup_case
export CLAUDE_CONFIG_DIR="$CASE_T/claude"
run_ds 7 >/dev/null
SUB="$CLAUDE_CONFIG_DIR/projects/$(printf '%s' "$CASE_T" | sed 's/[^A-Za-z0-9]/-/g')/sess/subagents"; mkdir -p "$SUB"
jq -nc --arg p "$CASE_T/wt/t7/.dispatch-packet.md" '{type: "user", message: {role: "user", content: "Resolve #7. Read your packet at \($p) first and follow it."}}' > "$SUB/agent-w7.jsonl"
rm "$CASE_T/governor/picks.jsonl"
out="$(run_ds 7)"
assert_contains "$out" "skip: a worker on #7 was active" "12. a ticket with a live worker is skipped"
assert_not_contains "$out" "subagent_type" "12. no call is printed for it"
assert_eq "$(rows)" "0" "12. and no pick is recorded"
out="$(run_ds 7 8)"
assert_not_contains "$out" 'name: "worker-7"' "12. a plan leaves the live ticket out"
assert_contains "$out" 'name: "worker-8"' "12. and still dispatches the other"
touch "$SUB/agent-w7.jsonl"
out="$(run_ds --again 7)"
assert_contains "$out" 'name: "worker-7"' "12. --again dispatches it alone"
sleep 1; touch "$SUB/agent-w7.jsonl"
out="$(run_ds 7 8)"
assert_not_contains "$out" 'name: "worker-7"' "12. fixture: the worker still reads as live after that dispatch"
out="$(run_ds 7 8 --again)"
assert_contains "$out" 'name: "worker-7"' "12. --again dispatches it in a plan"
assert_contains "$out" 'name: "worker-8"' "12. beside the other batch"
unset CLAUDE_CONFIG_DIR
rm -rf "$CASE_T"

assert_done
