#!/usr/bin/env bash
# HIGH-sev regression (#B1): `worktree:rm` without --force must REFUSE when a sub-repo (or the meta
# worktree) has commits that aren't on its remote yet. The old guard only checked `git status
# --porcelain` (uncommitted changes), so a CLEAN worktree whose branch was N commits ahead of
# origin passed straight through and got `git worktree remove --force` + `git branch -D`'d — making
# those commits reflog-only (silently lost to a normal `worktree:rm`).
#
# Extracts the SHIPPED unpushed_count() + check_worktree_dir() from rm.sh (no drifting copy, exactly
# like test-worktree-rm-stack-kill.sh) and exercises them against a real git fixture:
#   - clean + fully pushed        → 0 unpushed, guard does NOT trip (rm proceeds)
#   - committed-but-unpushed       → counted via @{upstream}, guard trips (rm REFUSES)
#   - detached HEAD ahead of origin/main (no upstream) → counted via the origin/main fallback
# Plus a source-level assertion that rm.sh gates the whole precheck on `--force` (so --force
# bypasses it and rm proceeds), and the whole script run against a sandbox workspace: what `--landed`
# keeps, removes and names, and that a commit held only by the worktree's branch is never deleted.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
RM="$DIR/../../worktree/rm.sh"

command -v git >/dev/null 2>&1 || { echo "SKIP - git unavailable"; exit 0; }

# Extract the two shipped functions and source them (runs the real implementation, not a copy).
FN="$(mktemp)"; trap 'rm -f "$FN"' EXIT
awk '/^unpushed_count\(\) \{/{f=1} f{print} f&&/^}$/{exit}'      "$RM" >  "$FN"
awk '/^check_worktree_dir\(\) \{/{f=1} f{print} f&&/^}$/{exit}'  "$RM" >> "$FN"
grep -q 'unpushed_count'     "$FN" || { echo "FAIL - could not extract unpushed_count() from $RM"; exit 1; }
grep -q 'check_worktree_dir' "$FN" || { echo "FAIL - could not extract check_worktree_dir() from $RM"; exit 1; }
# shellcheck disable=SC1090
source "$FN"

# ── git fixture: bare origin + a clone that tracks origin/main ──
T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -f "$FN"; rm -rf "$T"' EXIT
git init -q --bare "$T/origin.git"
git -C "$T" clone -q "$T/origin.git" repo
R="$T/repo"
git -C "$R" config user.email t@t; git -C "$R" config user.name t
git -C "$R" checkout -q -b main
echo one > "$R/a.txt"; git -C "$R" add a.txt; git -C "$R" commit -qm one
git -C "$R" push -q -u origin main            # main pushed → upstream set, 0 ahead

# clean + fully pushed → 0, guard does not trip.
assert_eq "$(unpushed_count "$R")" "0" "fully-pushed repo has 0 unpushed commits"
had_problem=0; check_worktree_dir "$R" repo >/dev/null 2>&1
assert_eq "$had_problem" "0" "clean+pushed worktree does NOT trip the guard (rm proceeds)"

# committed-but-unpushed → 1, guard trips (refuse) with the right cause.
echo two > "$R/b.txt"; git -C "$R" add b.txt; git -C "$R" commit -qm two
assert_eq "$(unpushed_count "$R")" "1" "committed-but-unpushed commit is counted via @{upstream}"
# NB: call directly (NOT in $(...)) — check_worktree_dir sets the shared `had_problem`, which a
# command-substitution subshell would swallow. Capture the message via a stderr redirect instead.
had_problem=0; check_worktree_dir "$R" repo 2>"$T/err.txt"
assert_eq "$had_problem" "1" "unpushed commit trips the guard (rm without --force REFUSES) [#B1]"
assert_contains "$(cat "$T/err.txt")" "not pushed to its remote" "refusal message names the unpushed-commit cause"

# origin/main fallback: a DETACHED HEAD (no upstream) ahead of origin/main is still caught.
git -C "$R" push -q origin main               # advance origin/main to include commit two
git -C "$R" checkout -q --detach
echo three > "$R/c.txt"; git -C "$R" add c.txt; git -C "$R" commit -qm three
assert_eq "$(git -C "$R" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo none)" "none" \
  "detached HEAD has no upstream (exercises the origin/main fallback)"
assert_eq "$(unpushed_count "$R")" "1" "detached HEAD ahead of origin/main is counted (fallback path)"

# local-main fallback: a remote-less root (NO origin at all — git remote -v empty, the operator's
# binding "detect an upstream, never impose one" state) still catches an unreported commit, via
# local `main` instead of `origin/main`. The missing remote changes WHICH ref we compare against,
# never whether we check — a root-scope worktree with no remote must not report 0 unpushed just
# because there's no remote to compare against at all.
RL="$T/remoteless"; mkdir -p "$RL"
( cd "$RL" && git init -q && git config user.email t@t && git config user.name t \
    && git checkout -q -b main && echo one > a.txt && git add a.txt && git commit -qm one )
assert_eq "$(git -C "$RL" remote 2>/dev/null)" "" "remote-less fixture genuinely has no origin"
git -C "$RL" checkout -q --detach
echo two > "$RL/b.txt"; git -C "$RL" add b.txt; git -C "$RL" commit -qm two
assert_eq "$(unpushed_count "$RL")" "1" "remote-less root: detached HEAD ahead of local main is counted (no remote needed)"
had_problem=0; check_worktree_dir "$RL" remoteless 2>"$T/err2.txt"
assert_eq "$had_problem" "1" "remote-less root with an uncounted commit trips the guard [rootScope teardown safety net]"
assert_contains "$(cat "$T/err2.txt")" "not pushed to its remote" "remote-less refusal message is the same as the remote-backed one"

# a non-git dir is skipped, never a spurious refusal.
mkdir -p "$T/plain"
had_problem=0; check_worktree_dir "$T/plain" plain >/dev/null 2>&1
assert_eq "$had_problem" "0" "a non-git dir is skipped by the guard"

# rm.sh wires the precheck under the --force gate (so --force bypasses it → rm proceeds) and checks meta too.
rmsrc="$(cat "$RM")"
assert_contains "$rmsrc" 'if [ "$FORCE" -ne 1 ]; then'              "precheck is gated on --force (so --force bypasses it)"
assert_contains "$rmsrc" 'check_worktree_dir "$WORKTREE_PATH" "meta"' "the meta worktree is checked, not just sub-repos"

# ── The whole script against a sandbox workspace: `--landed` removes only what holds nothing to lose,
#    and a commit held only by the branch keeps the worktree in every mode that is not --force. ──
W="$T/ws"
mkdir -p "$W/scripts/worktree/lib" "$W/scripts/lib" "$W/scripts/govern/lib" "$W/alpha" "$W/bin"
cp "$DIR/../../worktree/new.sh" "$RM" "$W/scripts/worktree/"
cp "$DIR/../../worktree/lib/registry.sh" "$DIR/../../worktree/lib/base-ref.sh" "$W/scripts/worktree/lib/"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$W/scripts/govern/lib/"
cat > "$W/scripts/lib/workspace.sh" <<EOF
ROOT_PM=npm
WORKTREE_BASE="$T/wt"
REPOS=(alpha)
REPO_PORTS=("")
SLOT_PORT_STEP=10
wsp_repos_csv() { echo alpha; }
wsp_repo_port() { :; }
wsp_repo_slug() { printf 'acme/%s' "\$1"; }
EOF
# The three files shiploop writes at the root are deliberately NOT gitignored here, so ignoring them
# is rm.sh's own doing.
printf '/alpha/\n/bin/\n.worktrees/\n' > "$W/.gitignore"
for r in "$W" "$W/alpha"; do
  git -C "$r" init -q -b main
  git -C "$r" config user.email t@t; git -C "$r" config user.name t
  echo x > "$r/file.txt"; git -C "$r" add -A; git -C "$r" commit -qm init
done
git init -q --bare "$T/alpha.git"
git -C "$W/alpha" remote add origin "$T/alpha.git"
git -C "$W/alpha" push -q -u origin main
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/gh"; chmod +x "$W/bin/gh"
export WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10
mk() { ( cd "$W" && bash scripts/worktree/new.sh "$1" --skip-bootstrap >/dev/null 2>&1 ); [ -e "$T/wt/$1/alpha/.git" ] || { echo "FAIL - setup: worktree $1"; exit 1; }; }
rmwt() { rc=0; ( cd "$W" && PATH="$W/bin:$PATH" bash scripts/worktree/rm.sh "$@" >"$T/out.txt" 2>"$T/err.txt" ) || rc=$?; err="$(cat "$T/err.txt")"; }
there() { [ -e "$T/wt/$1" ] && echo kept || echo gone; }
commit_in() { echo "$2" > "$1/$2.txt"; git -C "$1" add -A; git -C "$1" commit -qm "$2"; }

mk l1; echo d > "$T/wt/l1/alpha/dirty.txt"
rmwt --landed l1
assert_eq "$rc/$(there l1)" "1/kept" "--landed: a dirty sub-repo keeps the worktree"
assert_contains "$err" "'alpha' has uncommitted changes" "--landed: ...and the sub-repo is named"
assert_contains "$err" "dirty.txt" "--landed: ...and so is the file"

mk l2; commit_in "$T/wt/l2/alpha" unpushed; echo n > "$T/wt/l2/rootfile.txt"
rmwt --landed l2
assert_eq "$rc/$(there l2)" "1/kept" "--landed: an unpushed commit keeps the worktree"
assert_contains "$err" "'alpha' has 1 commit(s) not pushed" "--landed: ...and is named"
assert_contains "$err" "'meta' has uncommitted changes" "--landed: every reason is given, not only the first"

mk l3; echo n > "$T/wt/l3/rootfile.txt"
rmwt --landed l3
assert_eq "$rc/$(there l3)" "1/kept" "--landed: an uncommitted root file keeps the worktree"
assert_contains "$err" "rootfile.txt" "--landed: ...and is named"

mk l4; echo p > "$T/wt/l4/.dispatch-packet.md"; echo g > "$T/wt/l4/.governor-notes.md"
( cd "$T/wt/l4" && echo r > rootwork.txt && git add rootwork.txt && git commit -qm "root work" )
rmwt --landed l4
assert_eq "$rc/$(there l4)" "0/gone" "--landed: a clean worktree goes; shiploop's own root files and root commits do not keep it"

mk l5; git -C "$T/wt/l5" commit -q --allow-empty -m "root work"
rm -f "$T/wt/l5/worktree.env"
rmwt l5
assert_eq "$rc/$(there l5)" "1/kept" "a plain removal still counts root commits"
assert_contains "$err" "'meta' has 1 commit(s) not pushed" "...and names them"

# A commit only the branch holds: the checkout moved off it, so HEAD looks clean.
mk b1; commit_in "$T/wt/b1/alpha" only-on-branch
tip="$(git -C "$W/alpha" rev-parse refs/heads/b1)"
git -C "$T/wt/b1/alpha" checkout -q --detach origin/main
rm -f "$T/wt/b1/worktree.env"
for flag in "" --landed; do
  rmwt $flag b1
  assert_eq "$rc/$(there b1)" "1/kept" "${flag:-plain}: a commit only on the branch keeps the worktree"
  assert_contains "$err" "'alpha' branch 'b1' has 1 commit(s) neither pushed nor landed" "${flag:-plain}: ...and is named"
  assert_eq "$(git -C "$W/alpha" rev-parse -q --verify refs/heads/b1)" "$tip" "${flag:-plain}: ...and the branch still holds it"
done
rmwt --keep-branch b1
assert_eq "$rc/$(there b1)" "0/gone" "--keep-branch: nothing is deleted, so the branch commit does not keep the worktree"
assert_eq "$(git -C "$W/alpha" rev-parse -q --verify refs/heads/b1)" "$tip" "--keep-branch: the branch still holds the commit"

mk b2; commit_in "$T/wt/b2/alpha" discarded
git -C "$T/wt/b2/alpha" checkout -q --detach origin/main
rmwt --force b2
assert_eq "$rc/$(there b2)" "0/gone" "--force still discards a branch-only commit"

# The same shape with the tip carried by the ticket's merged PR has landed.
mk b3; commit_in "$T/wt/b3/alpha" squashed
tip="$(git -C "$W/alpha" rev-parse refs/heads/b3)"
git -C "$T/wt/b3/alpha" checkout -q --detach origin/main
jq --arg p "$T/wt/b3" '.tickets = {"3": {ticket: 3, primary: 3, worktree: "b3", path: $p, branch: "b3", base: "",
  prs: [{repo: "alpha", number: 31, url: "u"}]}}' "$W/.worktrees/registry.json" > "$T/reg" && mv "$T/reg" "$W/.worktrees/registry.json"
cat > "$W/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view 31"*) printf '%s' '{"number":31,"state":"MERGED","mergedAt":"2026-12-01T00:00:00Z","headRefOid":"$tip","baseRefName":"main"}' ;;
  *) exit 1 ;;
esac
EOF
rmwt --landed b3
assert_eq "$rc/$(there b3)" "0/gone" "--landed: a branch tip the merged PR carried has landed"

mk k1; git -C "$W" worktree lock "$T/wt/k1"
rm -f "$T/wt/k1/worktree.env"
rmwt --landed k1
assert_eq "$rc/$(there k1)" "1/kept" "--landed: a directory git will not remove is reported kept, never removed"
assert_contains "$err" "still there" "--landed: ...with the reason on stderr"
rmwt --landed --force k1
assert_eq "$rc" "2" "--landed refuses to be combined with --force"

assert_done
