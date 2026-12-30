#!/usr/bin/env bash
# Regression: the reaper's squash-merge downgrade. A squash-merge severs SHA ancestry
# forever; the commit `worktree:new` branched off is never an ancestor of the squashed
# merge commit origin/main gains, so a resolved ticket's worktree shows "unmerged" forever
# even though its content landed byte-for-byte. The worktree's tickets come from its
# dispatch record (never its name), and the unmerged blocker is downgraded ONLY on a fact:
#   · every recorded ticket is resolved on origin/main (govern::ticket_resolved: the heading
#     is gone from the queue there, and that ref once carried it) AND the repo's committed tree
#     is byte-identical to origin/main, OR
#   · the record's PR for that repo MERGED carrying exactly the repo's HEAD (govern::record_pr_landed).
# A slug alone, an open ticket, or a tree with real unlanded work still blocks the reap.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

command -v jq >/dev/null 2>&1 || { echo "SKIP - jq unavailable"; exit 0; }

T="$(mktemp -d)"
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

# ── Sandbox: meta repo + sub-repo "alpha", each with a local bare origin so the reaper's
# once-per-repo fetch and its origin/main ancestry checks resolve. ──
mkdir -p "$T/scripts/worktree/lib" "$T/scripts/lib" "$T/scripts/govern/lib" "$T/alpha" "$T/queue"
cp "$DIR/../../worktree/reap.sh" "$DIR/../../worktree/rm.sh" "$T/scripts/worktree/"
cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/registry.sh"
cp "$DIR/../lib/landed.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$DIR/../lib/lock.sh" "$T/scripts/govern/lib/"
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
printf '.worktrees/\nwt/\nalpha/\norigin-*/\nbin/\n' > "$T/.gitignore"
# The queue as origin/main carries it: #7 filed in the first commit (resolution needs that history).
printf '# tickets\n\n## #7 - the t7 ticket\n\n## #8 - unrelated ticket\n' > "$T/queue/tickets.md"
echo root > "$T/root.txt"; git -C "$T" add -A; git -C "$T" commit -qm init
git -C "$T" init -q --bare "$T/origin-root.git"
git -C "$T" remote add origin "$T/origin-root.git"
git -C "$T" push -q origin main; git -C "$T" fetch -q origin

git -C "$T/alpha" init -q -b main
git -C "$T/alpha" config user.email t@t; git -C "$T/alpha" config user.name t
echo x > "$T/alpha/file.txt"; git -C "$T/alpha" add -A; git -C "$T/alpha" commit -qm a   # A
git -C "$T/alpha" init -q --bare "$T/origin-alpha.git"
git -C "$T/alpha" remote add origin "$T/origin-alpha.git"
git -C "$T/alpha" push -q origin main; git -C "$T/alpha" fetch -q origin

# Squash-merge shape: the ticket branch t7 commits B on top of A; origin/main gains a
# DIFFERENT commit S with the SAME tree (a squash of B); ancestry severed, content landed.
git -C "$T/alpha" branch t7
git -C "$T/alpha" worktree add "$T/wt/t7/alpha" t7 >/dev/null 2>&1
git -C "$T" worktree add --detach "$T/wt/t7" main >/dev/null 2>&1
echo b > "$T/wt/t7/alpha/file.txt"; git -C "$T/wt/t7/alpha" add -A; git -C "$T/wt/t7/alpha" commit -qm b   # B (tree: file=b)
git -C "$T/alpha" rm -q file.txt >/dev/null 2>&1 || true
echo b > "$T/alpha/file.txt"; git -C "$T/alpha" add -A; git -C "$T/alpha" commit -qm s   # S: same tree as B, different SHA, parent A
git -C "$T/alpha" push -q origin main; git -C "$T/alpha" fetch -q origin

# Sanity: the shape really is "unmerged but tree-identical".
ahead="$(git -C "$T/wt/t7/alpha" rev-list --count origin/main..HEAD)"
assert_eq "$ahead" "1" "setup: t7 is 1 commit ahead of origin/main (ancestry severed)"
git -C "$T/wt/t7/alpha" diff --quiet origin/main HEAD --
assert_eq "$?" "0" "setup: t7 tree is byte-identical to origin/main"

# The dispatch record ties ticket 7 to worktree t7 (the PR list is filled in for case 5).
seed_record() { # [prs-json]
  jq -n --arg root "$T" --argjson prs "${1:-[]}" \
    '{slots: {"0": {name: "__main__", path: $root}, "1": {name: "t7", path: ($root + "/wt/t7")}}, nextSlot: 2,
      tickets: {"7": {ticket: 7, primary: 7, worktree: "t7", path: ($root + "/wt/t7"), branch: "t7", base: "", prs: $prs}}}' \
    > "$T/.worktrees/registry.json"
}
mkdir -p "$T/.worktrees"; seed_record
queue_on_origin() { # <tickets.md content>: commit it and push, so origin/main is where it is read
  printf '%s' "$1" > "$T/queue/tickets.md"
  git -C "$T" commit -qam "queue" && git -C "$T" push -q origin main
}
# #7 resolved: gone from the queue on origin/main.
queue_on_origin $'# tickets\n\n## #8 - unrelated ticket\n'

# ── 1. Ticket resolved + tree identical → downgrade fires, the worktree is REAPABLE ──
out1="$(bash "$T/scripts/worktree/reap.sh" 2>&1)"; rc1=$?
assert_eq "$rc1" "0" "reap dry run succeeds"
assert_contains "$out1" "REAPABLE (1)" "ticket resolved + tree identical: t7 is reapable"
assert_not_contains "$out1" "unmerged(alpha:1)" "ticket resolved + tree identical: no unmerged blocker"

# ── 2. Helper module missing: the downgrade degrades to BLOCKING (fail closed) ──
mv "$T/scripts/govern/lib/landed.sh" "$T/scripts/govern/lib/landed.sh.away"
out2a="$(bash "$T/scripts/worktree/reap.sh" 2>&1)"
assert_contains "$out2a" "unmerged(alpha:1)" "helper missing: squash-landed shape stays blocked"
assert_contains "$out2a" "REAPABLE (0)" "helper missing: nothing is reapable"
mv "$T/scripts/govern/lib/landed.sh.away" "$T/scripts/govern/lib/landed.sh"

# ── 2b. No dispatch record: the t7 slug alone names no ticket, so nothing downgrades ──
mv "$T/.worktrees/registry.json" "$T/.worktrees/registry.json.away"
out2b="$(bash "$T/scripts/worktree/reap.sh" 2>&1)"
assert_contains "$out2b" "unmerged(alpha:1)" "no record: a t<N> slug is never read as a ticket"
mv "$T/.worktrees/registry.json.away" "$T/.worktrees/registry.json"

# ── 3. Ticket STILL OPEN on origin/main: the same tree keeps the blocker ──
queue_on_origin $'# tickets\n\n## #7 - the t7 ticket\n\n## #8 - unrelated ticket\n'
out2="$(bash "$T/scripts/worktree/reap.sh" 2>&1)"; rc2=$?
assert_contains "$out2" "unmerged(alpha:1)" "ticket still open: unmerged blocker kept"
assert_contains "$out2" "REAPABLE (0)" "ticket still open: not reapable"

# ── 4. Ticket resolved but REAL unlanded work (tree differs): still blocked ──
queue_on_origin $'# tickets\n\n## #8 - unrelated ticket\n'
echo c > "$T/wt/t7/alpha/extra.txt"; git -C "$T/wt/t7/alpha" add -A; git -C "$T/wt/t7/alpha" commit -qm c
out3="$(bash "$T/scripts/worktree/reap.sh" 2>&1)"; rc3=$?
assert_contains "$out3" "unmerged(alpha:2)" "ticket resolved but tree differs: unmerged blocker kept"
assert_contains "$out3" "REAPABLE (0)" "ticket resolved but tree differs: not reapable"

# ── 5. The record's PR merged (squash) carrying exactly this HEAD: landed, whatever the tree says ──
head7="$(git -C "$T/wt/t7/alpha" rev-parse HEAD)"
seed_record '[{"repo":"alpha","number":31,"url":"u"}]'
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view 31"*) printf '%s' '{"number":31,"state":"MERGED","mergedAt":"2026-12-01T00:00:00Z","headRefOid":"$head7","baseRefName":"main"}' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"
out5="$(PATH="$T/bin:$PATH" bash "$T/scripts/worktree/reap.sh" 2>&1)"
assert_not_contains "$out5" "unmerged(alpha" "record PR merged at this HEAD: the ancestry gap is not unlanded work"
assert_contains "$out5" "REAPABLE (1)" "record PR merged at this HEAD: t7 is reapable"
# The same PR merged at a DIFFERENT head proves nothing about the commits sitting here.
sed -i.bak "s/$head7/0000000000000000000000000000000000000000/" "$T/bin/gh" && rm -f "$T/bin/gh.bak"
out5b="$(PATH="$T/bin:$PATH" bash "$T/scripts/worktree/reap.sh" 2>&1)"
assert_contains "$out5b" "unmerged(alpha:2)" "record PR merged at another head: still blocked"

# ── 6. HEAD landed, but the branch removal would delete holds a commit HEAD does not ──
git -C "$T/wt/t7/alpha" checkout -q --detach origin/main
out6="$(PATH="$T/bin:$PATH" bash "$T/scripts/worktree/reap.sh" --yes 2>&1)"
assert_contains "$out6" "unsaved-branch(alpha:2)" "commits only on the branch: blocked and named"
assert_contains "$out6" "REAPABLE (0)" "commits only on the branch: not reapable"
assert_eq "$(git -C "$T/alpha" rev-parse -q --verify refs/heads/t7)" "$head7" "commits only on the branch: the branch still holds them"
# The record's PR merged carrying exactly that branch tip: landed.
sed -i.bak "s/0000000000000000000000000000000000000000/$head7/" "$T/bin/gh" && rm -f "$T/bin/gh.bak"
out6b="$(PATH="$T/bin:$PATH" bash "$T/scripts/worktree/reap.sh" 2>&1)"
assert_contains "$out6b" "REAPABLE (1)" "record PR merged at the branch tip: t7 is reapable"

assert_done
