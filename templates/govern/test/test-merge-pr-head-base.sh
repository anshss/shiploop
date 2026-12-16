#!/usr/bin/env bash
# merge-pr.sh's last two gates and the account-side CI refusal:
#   1. with the ticket's dispatch record, a PR whose head is not the head of the record's branch in
#      the worker's checkout refuses with exit 7 (stale-pr-head), and a matching head merges
#   2. a PR whose base is not the expected branch refuses with exit 8 (wrong-base): the sub-repo's
#      default branch with no record base, the record's base when it names one
#   3. a base GitHub will not tell us refuses as unverifiable (exit 4), never merges
#   4. CI that GitHub refused for an account reason (await-ci `refused`) refuses with exit 9
#   5. no record (or no ticket argument): the head is not compared, the base still is
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 0; }
MERGE="$DIR/../merge-pr.sh"

T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/bin" "$T/jobs" "$T/scripts/worktree/lib" "$T/scripts/govern/lib" "$T/.worktrees"
cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/registry.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"

# The worker's checkout of alpha in its worktree, on the record's branch t5.
git init -q -b main "$T/wt/t5/alpha"
git -C "$T/wt/t5/alpha" config user.email t@t; git -C "$T/wt/t5/alpha" config user.name t
git -C "$T/wt/t5/alpha" commit -q --allow-empty -m base
git -C "$T/wt/t5/alpha" checkout -q -b t5
git -C "$T/wt/t5/alpha" commit -q --allow-empty -m "the fix"
WANT="$(git -C "$T/wt/t5/alpha" rev-parse HEAD)"
seed_record() { # [base]
  jq -n --arg root "$T" --arg base "${1:-}" '{slots: {"0": {name: "__main__", path: $root}, "1": {name: "t5", path: ($root + "/wt/t5")}}, nextSlot: 2,
    tickets: {"5": {ticket: 5, primary: 5, worktree: "t5", path: ($root + "/wt/t5"), branch: "t5", base: $base, prs: []}}}' \
    > "$T/.worktrees/registry.json"
}
seed_record

cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view"*"baseRefName"*) [[ "\${FAKE_VIEW_FAIL:-0}" == "1" ]] && exit 1
                             printf '{"number":42,"state":"OPEN","headRefOid":"%s","baseRefName":"%s"}' "\${FAKE_HEAD:-}" "\${FAKE_BASE:-main}" ;;
  *"pr view"*"--json title"*) echo "a title" ;;
  *"pr checks"*) if [[ -n "\${FAKE_CHECKS:-}" ]]; then printf '%s' "\$FAKE_CHECKS"; else echo '[{"name":"t","bucket":"pass"}]'; fi ;;
  *"actions/jobs/"*"/logs"*) exit 1 ;;
  *"actions/jobs/"*) a="\$*"; id="\${a##*actions/jobs/}"; cat "$T/jobs/\${id%% *}.json" 2>/dev/null || exit 1 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$T/bin/gh"
run() { # <ticket-or-empty> + env -> sets rc, out
  out="$(env PATH="$T/bin:$PATH" GOVERN_ECHO=1 GOVERN_CI_NONE_GRACE=0 GOVERN_CI_ERR_MAX=1 GOVERN_CI_MAX_TRIES=1 "${@:2}" "$MERGE" alpha 42 ${1:+"$1"} 2>&1)"; rc=$?
}

# ── 1. head ──────────────────────────────────────────────────────────────────────────────────────
run 5 FAKE_HEAD=0000000000000000000000000000000000000000
assert_eq "$rc" "7" "1. stale PR head: refused with exit 7"
assert_contains "$out" "stale-pr-head" "1. ...named stale-pr-head"
assert_not_contains "$out" "WOULD RUN" "1. ...and nothing merges"
run 5 FAKE_HEAD="$WANT"
assert_eq "$rc" "0" "1. the PR head is the worker's branch head: merges"
assert_contains "$out" "WOULD RUN: gh pr merge 42" "1. ...the merge runs"
git -C "$T/wt/t5/alpha" commit -q --allow-empty -m "committed after the last push"
run 5 FAKE_HEAD="$WANT"
assert_eq "$rc" "7" "1. a commit made after the push makes the same PR stale"
WANT="$(git -C "$T/wt/t5/alpha" rev-parse HEAD)"

# ── 2. base ──────────────────────────────────────────────────────────────────────────────────────
run 5 FAKE_HEAD="$WANT" FAKE_BASE=release
assert_eq "$rc" "8" "2. a PR targeting another branch than the default: refused with exit 8"
assert_contains "$out" "wrong-base" "2. ...named wrong-base"
assert_not_contains "$out" "WOULD RUN" "2. ...and nothing merges"
seed_record release
run 5 FAKE_HEAD="$WANT" FAKE_BASE=release
assert_eq "$rc" "0" "2. the record's own base is the expected one when it names one"
run 5 FAKE_HEAD="$WANT" FAKE_BASE=main
assert_eq "$rc" "8" "2. ...and a PR on main is then the wrong base"
seed_record

# ── 3. unverifiable base ─────────────────────────────────────────────────────────────────────────
run 5 FAKE_VIEW_FAIL=1
assert_eq "$rc" "4" "3. a base GitHub will not report: refused as unverifiable (exit 4)"
assert_not_contains "$out" "WOULD RUN" "3. ...never merged blind"

# ── 4. account-side CI refusal ───────────────────────────────────────────────────────────────────
printf '%s' '{"id":61,"conclusion":"failure","steps":[]}' > "$T/jobs/61.json"
run 5 FAKE_HEAD="$WANT" FAKE_CHECKS='[{"name":"t","bucket":"fail","link":"https://github.com/acme/alpha/actions/runs/9/job/61"}]'
assert_eq "$rc" "9" "4. CI refused before it ran (zero steps, no log): exit 9"
assert_not_contains "$out" "WOULD RUN" "4. ...and nothing merges"

# ── 5. no record ─────────────────────────────────────────────────────────────────────────────────
run "" FAKE_HEAD=0000000000000000000000000000000000000000
assert_eq "$rc" "0" "5. no ticket argument: the head is not compared"
run "" FAKE_HEAD="$WANT" FAKE_BASE=release
assert_eq "$rc" "8" "5. ...but the base still is"

assert_done
