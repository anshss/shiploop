#!/usr/bin/env bash
# worktree/rm.sh --sweep removes an ORPHANED packet-created worktree (govern:dispatch-packet
# died before a worker ever picked it up): the packet's own creation timestamp is older than
# GOVERN_SWEEP_MIN_AGE (default 86400s), AND every sub-repo plus the meta root is clean, AND none has a commit
# beyond its base. Anything else is REPORTED, never removed.
#
#   1. an old, clean, no-commits packet-created worktree is swept.
#   2. an old but DIRTY packet-created worktree is kept, not removed.
#   3. a YOUNG packet-created worktree (packet newer than GOVERN_SWEEP_MIN_AGE) is kept.
#   4. an old, clean worktree holding a real commit beyond its base is kept (real work, not orphan).
#   5. a worktree with NO packet at all is outside --sweep's scope: untouched either way.
#   6. an old, clean worktree whose commit is already on its upstream (a pushed PR branch) is kept.
#   8. an old, clean worktree whose commit beyond base landed through a squash merge (its dispatch
#      record's PR MERGED carrying exactly that HEAD) is swept: GitHub's merge record, not ancestry.
#   9. an old, clean worktree with a process running inside it is kept, the process named: the shape
#      govern:resolve leaves behind when it keeps a busy worktree.
#  10. an old worktree whose HEAD is clean but whose branch holds a commit neither pushed nor landed
#      is kept, with or without --force: the sweep deletes that branch.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

mkdir -p "$T/scripts/worktree/lib" "$T/scripts/lib" "$T/alpha"
cp "$DIR/../../worktree/new.sh" "$T/scripts/worktree/new.sh"
cp "$DIR/../../worktree/rm.sh" "$T/scripts/worktree/rm.sh"
cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/registry.sh"
mkdir -p "$T/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"  # registry.sh sources lock.sh
cp "$DIR/../../worktree/lib/base-ref.sh" "$T/scripts/worktree/lib/base-ref.sh"
cat > "$T/scripts/lib/workspace.sh" <<EOF
ROOT_PM=npm
WORKTREE_BASE="$T/wt"
REPOS=(alpha)
REPO_PORTS=("")
SLOT_PORT_STEP=10
wsp_repos_csv() { echo alpha; }
wsp_repo_port() { :; }
wsp_repo_slug() { printf 'acme/%s' "\$1"; }
EOF

git -C "$T" init -q -b main
git -C "$T" config user.email t@t; git -C "$T" config user.name t
echo root > "$T/root.txt"
# A real workspace's .gitignore (templates/gitignore) keeps the packet, the per-worktree env file,
# and every sub-repo dir out of the meta root's own `git status` (worktree/new.sh's
# __SUBREPO_IGNORES__); replicate that here or the fixture's OWN scaffolding makes every worktree
# look "dirty" regardless of the scenario under test.
printf '.dispatch-packet.md\nworktree.env\n/alpha/\n' > "$T/.gitignore"
git -C "$T" add -A; git -C "$T" commit -qm init >/dev/null

git -C "$T/alpha" init -q -b main
git -C "$T/alpha" config user.email t@t; git -C "$T/alpha" config user.name t
echo x > "$T/alpha/file.txt"; git -C "$T/alpha" add -A; git -C "$T/alpha" commit -qm init >/dev/null

NEW="$T/scripts/worktree/new.sh"
RM="$T/scripts/worktree/rm.sh"
export WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10

stamp_packet() { # <worktree-name> <age-seconds-ago>
  local wt="$1" ago="$2" epoch
  epoch=$(( $(date +%s) - ago ))
  printf '<!-- GOVERN:PACKET-CREATED %s -->\n# Dispatch packet for #%s\n' "$epoch" "$wt" > "$T/wt/$wt/.dispatch-packet.md"
}

# ══════════════════════════════════════════════════════════════════════════════════════════════
# setup: five worktrees, one per scenario
# ══════════════════════════════════════════════════════════════════════════════════════════════
for n in t1 t2 t3 t4 t5 t6 t7 t8 t9 t10; do
  ( cd "$T" && bash "$NEW" "$n" --skip-bootstrap >/dev/null 2>&1 )
done

# t1: old (2h), clean, no commits beyond base -> SWEEP
stamp_packet t1 7200

# t2: old, DIRTY -> KEEP
stamp_packet t2 7200
echo dirty > "$T/wt/t2/alpha/uncommitted.txt"

# t3: YOUNG (10s old) -> KEEP
stamp_packet t3 10

# t4: old, clean, but holds a real commit beyond base -> KEEP (real work, not an orphan)
stamp_packet t4 7200
( cd "$T/wt/t4/alpha" && echo real-work >> file.txt && git commit -qam "real work in progress" )

# t6: old, clean, commit present on its upstream (pushed) -> KEEP: pushed work is still work
stamp_packet t6 7200
( cd "$T/wt/t6/alpha" && echo pushed-work >> file.txt && git commit -qam "pushed work" \
    && git branch -q t6-upstream && git branch -q --set-upstream-to=t6-upstream )

# t7: clean, 4000s old, past the 3600s minimum age; a leftover cap line in its header is ignored -> SWEPT
stamp_packet t7 4000
printf 'Wall-clock cap: 7200\n' >> "$T/wt/t7/.dispatch-packet.md"

# t5: no packet at all -> outside --sweep's scope
rm -f "$T/wt/t5/.dispatch-packet.md" 2>/dev/null

# t8: old, clean, a commit beyond base that a squash merge landed: ticket 8's record names PR 81,
# which GitHub reports merged carrying exactly that HEAD -> SWEPT
stamp_packet t8 7200
( cd "$T/wt/t8/alpha" && echo landed-work >> file.txt && git commit -qam "landed by squash" )
head8="$(git -C "$T/wt/t8/alpha" rev-parse HEAD)"
jq --arg p "$T/wt/t8" '.tickets = {"8": {ticket: 8, primary: 8, worktree: "t8", path: $p, branch: "t8", base: "",
    prs: [{repo: "alpha", number: 81, url: "u"}]}}' "$T/.worktrees/registry.json" > "$T/reg.tmp" && mv "$T/reg.tmp" "$T/.worktrees/registry.json"
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view 81"*) printf '%s' '{"number":81,"state":"CLOSED","mergedAt":"2026-12-01T00:00:00Z","headRefOid":"$head8","baseRefName":"main"}' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"

# t9: old, clean, a process running inside -> KEEP, naming it
stamp_packet t9 7200
busy_pid=""
if command -v lsof >/dev/null 2>&1; then
  ( cd "$T/wt/t9" && exec sleep 60 ) & busy_pid=$!
  bg_reap "$busy_pid"
  sleep 0.3
fi

# t10: old, HEAD clean at base, the commit only on branch t10 -> KEEP
stamp_packet t10 7200
( cd "$T/wt/t10/alpha" && echo branch-work >> file.txt && git commit -qam "only on the branch" && git checkout -q --detach main )

out="$( cd "$T" && PATH="$T/bin:$PATH" GOVERN_SWEEP_MIN_AGE=3600 bash "$RM" --sweep 2>&1 )"

assert_eq "$([ -e "$T/wt/t1" ] && echo present || echo gone)" "gone" "1. an old, clean, orphaned worktree is swept"
assert_contains "$out" "sweeping orphaned worktree 't1'" "1. the sweep announces t1 by name"

assert_eq "$([ -e "$T/wt/t2" ] && echo present || echo gone)" "present" "2. an old but DIRTY worktree is kept, not removed"
assert_contains "$out" "kept 't2'" "2. the sweep reports t2 as kept"
assert_contains "$out" "uncommitted changes" "2. ...and names why (uncommitted changes)"

assert_eq "$([ -e "$T/wt/t3" ] && echo present || echo gone)" "present" "3. a YOUNG packet-created worktree is kept"
assert_contains "$out" "kept 't3'" "3. the sweep reports t3 as kept"
assert_contains "$out" "old (<" "3. ...and names why (too young for the minimum age)"

assert_eq "$([ -e "$T/wt/t4" ] && echo present || echo gone)" "present" "4. a clean worktree holding a real commit beyond base is kept"
assert_contains "$out" "kept 't4'" "4. the sweep reports t4 as kept"
assert_contains "$out" "commit(s) beyond its base" "4. ...and names why (real work sitting there)"

assert_eq "$([ -e "$T/wt/t5" ] && echo present || echo gone)" "present" "5. a worktree with no packet at all is untouched"
assert_not_contains "$out" "'t5'" "5. ...and never even mentioned (outside --sweep's scope)"

assert_eq "$([ -e "$T/wt/t7" ] && echo present || echo gone)" "gone" "7. a packet header's own cap line does not keep a worktree past GOVERN_SWEEP_MIN_AGE"
assert_contains "$out" "minimum age" "3. ...and a kept young worktree is told the minimum age"

assert_eq "$([ -e "$T/wt/t6" ] && echo present || echo gone)" "present" "6. a clean worktree whose commit is already pushed is kept"
assert_contains "$out" "kept 't6'" "6. the sweep reports t6 as kept"

assert_eq "$([ -e "$T/wt/t8" ] && echo present || echo gone)" "gone" "8. a commit beyond base that landed through the record's squash-merged PR does not keep the worktree"

assert_eq "$([ -e "$T/wt/t10" ] && echo present || echo gone)" "present" "10. a commit only the branch holds keeps the worktree"
assert_contains "$out" "'alpha' branch 't10' has 1 commit(s) neither pushed nor landed" "10. ...and names why"
( cd "$T" && PATH="$T/bin:$PATH" GOVERN_SWEEP_MIN_AGE=3600 bash "$RM" --sweep --force >/dev/null 2>&1 )
assert_eq "$(git -C "$T/alpha" log -1 --format=%s t10 2>/dev/null)" "only on the branch" "10. --sweep --force does not delete it either"

if [ -n "$busy_pid" ]; then
  assert_eq "$([ -e "$T/wt/t9" ] && echo present || echo gone)" "present" "9. a worktree with a process running inside is kept"
  assert_contains "$out" "kept 't9'" "9. the sweep reports t9 as kept"
  assert_contains "$out" "live process inside: pid $busy_pid (sleep)" "9. ...naming the process"
  kill "$busy_pid" 2>/dev/null; wait "$busy_pid" 2>/dev/null
else
  echo "ok   - 9. SKIPPED (lsof unavailable)"
fi

assert_done
