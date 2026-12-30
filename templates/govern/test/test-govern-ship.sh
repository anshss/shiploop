#!/usr/bin/env bash
# ship.sh: the one command a worker runs to land its changes, from inside its own worktree.
#
#   1. a sub-repo change: staged, committed, pushed, PR opened; the report skeleton names it.
#   2. idempotency: a second run with no new changes reuses the same PR (no duplicate `gh pr create`).
#   3. unnamed-untracked refusal: an untracked file not named via --add aborts BEFORE anything is
#      staged or committed anywhere.
#   4. rootScope: a root-level change commits on the worktree's own HEAD, never pushed, never a PR,
#      and the commit sha is named in the report.
#   5. PR hygiene: a PUBLIC repo's branch is the neutral sl-<hex> scheme and the PR carries no
#      ticket id; a private repo's branch is ticket-<N> and the PR does.
#   6. .dispatch-packet.md is never staged, even when named explicitly via --add, and an untracked
#      packet left un-named never blocks the ship either.
#   7. squash-merge awareness: a re-run against a repo whose work already landed (tree
#      byte-identical to origin/main, or a merged PR holding HEAD) pushes nothing and opens no PR
#      for it; a tree that still differs with the PR still open ships as usual.
#   8. a commit made after the merge gets its own PR; a re-run with nothing new opens none; a merged
#      head this clone lacks is fetched; an old merged PR on a reused branch name stops nothing.
#   9. a new file with a space in its name ships with --add.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

SHIP="$DIR/../ship.sh"
[[ -f "$SHIP" ]] || { echo "SKIP: ship.sh not found"; exit 77; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }
command -v jq  >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 77; }

# ── a stateful `gh` stub: pr create/list/repo-view backed by one JSON log file (states spelled the
#    way gh's JSON spells them: OPEN, MERGED) ────────────────────────────────────────────────────
mk_gh_stub() { # <bindir> <logfile>
  local bindir="$1" log="$2"
  mkdir -p "$bindir"
  : > "$log"; echo '[]' > "$log"
  cat > "$bindir/gh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
LOG="$log"
[[ -s "\$LOG" ]] || echo '[]' > "\$LOG"
case "\$*" in
  *"repo view"*) echo private; exit 0 ;;
  *"pr list"*)
    if [[ "\$*" == *" --state merged "* ]]; then
      jq '[.[] | select(.state == "MERGED")]' "\$LOG"
    else
      cat "\$LOG"
    fi
    exit 0 ;;
  *"pr create"*)
    title=""; body=""; head=""; repo=""
    args=("\$@")
    for ((i=0; i<\${#args[@]}; i++)); do
      case "\${args[i]}" in
        --title) title="\${args[i+1]}" ;;
        --body) body="\${args[i+1]}" ;;
        --head) head="\${args[i+1]}" ;;
        --repo) repo="\${args[i+1]}" ;;
      esac
    done
    num=\$(( \$(jq 'length' "\$LOG") + 100 ))
    url="https://github.com/\$repo/pull/\$num"
    jq --arg t "\$title" --arg b "\$body" --arg h "\$head" --arg u "\$url" --argjson n "\$num" --arg o "\$(git rev-parse HEAD)" \\
      '. + [{number:\$n, url:\$u, headRefName:\$h, headRefOid:\$o, title:\$t, body:\$b, state:"OPEN"}]' "\$LOG" > "\$LOG.tmp" && mv "\$LOG.tmp" "\$LOG"
    echo "\$url"
    exit 0
    ;;
  *"api user"*) echo acme; exit 0 ;;
  *) echo '[]'; exit 0 ;;
esac
EOF
  chmod +x "$bindir/gh"
}

setup_case() { # -> sets CASE_T, CASE_LOG; alpha is a real repo with a real bare origin
  CASE_T="$(mktemp -d)"
  local t="$CASE_T"
  mk_ws_stub "$t" "alpha"
  mkdir -p "$t/queue" "$t/governor"
  CASE_LOG="$t/gh-prs.json"
  mk_gh_stub "$t/bin" "$CASE_LOG"
  export PATH="$t/bin:$PATH"

  cat > "$t/queue/tickets.md" <<'TIX'
# Tickets

## #7 — tighten the alpha retry ladder

**Severity:** Low

Done when: the ladder stops at three.
TIX

  # root (the worktree's own detached-at-main checkout). Sub-repo dirs, the gh stub and test
  # scaffolding are gitignored here the same way a real workspace's .gitignore keeps them out of
  # the meta repo's own status (worktree/new.sh's __SUBREPO_IGNORES__) -- otherwise ship's own
  # untracked-file refusal (case 3 below) would trip on the test's OWN fixtures, not the case
  # under test.
  printf '/alpha/\n/web/\n/origin-alpha.git/\n/origin-meta.git/\n/bin/\n/gh-prs.json\n/.vis\n/governor/\n' > "$t/.gitignore"
  git init -q --bare "$t/origin-meta.git"
  # Detached at main, exactly like worktree/new.sh's real `git worktree add --detach ... main` --
  # a root commit must advance ONLY HEAD, never the main ref itself, or ship's own
  # `origin/main..HEAD` ahead-count (how it finds root commits to report) reads zero forever.
  ( cd "$t" && git init -q && git checkout -q -b main \
      && git config user.email t@t && git config user.name t \
      && git add -A && git commit -qm init \
      && git remote add origin "$t/origin-meta.git" && git push -q origin main \
      && git checkout -q --detach HEAD )

  # alpha: a real bare origin + a real working clone, one tracked file to modify later.
  git init -q --bare "$t/origin-alpha.git"
  mkdir -p "$t/alpha"
  ( cd "$t/alpha" && git init -q && git config user.email t@t && git config user.name t \
      && git remote add origin "$t/origin-alpha.git" \
      && echo "retry = 5" > retry.conf && git add -A && git commit -qm base \
      && git branch -M main && git push -q origin main )
}
# Separate streams, deliberately: the report skeleton on stdout must stay pure JSON for jq, while
# a refusal's reason is govern::die text on stderr. Both capture files live OUTSIDE $CASE_T -- inside
# it, they'd show up as untracked files in the very repo ship.sh is inspecting. Sets $SHIP_OUT /
# $SHIP_ERR as side effects -- MUST be called un-subshelled (`run_ship 7; x="$SHIP_OUT"`, never
# `x="$(run_ship 7)"`): a command-substitution subshell would swallow both assignments silently,
# the same reasoning setup_case's own header comment gives for mk_ws_stub's exports.
run_ship() {
  local outfile errfile
  outfile="$(mktemp)"; errfile="$(mktemp)"
  ( cd "$CASE_T" && bash "$SHIP" "$@" ) >"$outfile" 2>"$errfile"
  SHIP_RC=$?
  SHIP_OUT="$(cat "$outfile" 2>/dev/null)"
  SHIP_ERR="$(cat "$errfile" 2>/dev/null)"
  rm -f "$outfile" "$errfile"
  return "$SHIP_RC"
}

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 1. a sub-repo change ships: commit, push, PR opened, skeleton names it
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
sed -i.bak 's/5/3/' "$CASE_T/alpha/retry.conf" 2>/dev/null || sed -i '' 's/5/3/' "$CASE_T/alpha/retry.conf"
rm -f "$CASE_T/alpha/retry.conf.bak"
run_ship 7; rc1=$SHIP_RC; out1="$SHIP_OUT"
assert_eq "$rc1" "0" "1. ship exits 0 on a clean sub-repo change"
assert_eq "$(jq -r '.prs[0].repo' <<<"$out1" 2>/dev/null)" "alpha" "1. the report names the repo"
assert_eq "$(jq -r '.prs | length' <<<"$out1" 2>/dev/null)" "1" "1. exactly one PR in .prs"
assert_eq "$(git -C "$CASE_T/alpha" log -1 --format=%s)" "tighten the alpha retry ladder" "1. commit subject is the ticket's own heading"
pushed_branch1="$(jq -r '.[0].headRefName' "$CASE_LOG")"
assert_eq "$pushed_branch1" "ticket-7" "1. a PRIVATE repo pushes to the classic ticket-<N> branch"
assert_contains "$(jq -r '.[0].title' "$CASE_LOG")" "(#7)" "1. a PRIVATE repo's PR title carries the ticket ref"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 2. idempotency: a second run with nothing new reuses the SAME pr, no duplicate gh pr create
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; out2a="$SHIP_OUT"
n_after_first="$(jq 'length' "$CASE_LOG")"
run_ship 7; rc2b=$SHIP_RC; out2b="$SHIP_OUT"
n_after_second="$(jq 'length' "$CASE_LOG")"
assert_eq "$rc2b" "0" "2. a re-run with nothing new still exits 0"
assert_eq "$n_after_second" "$n_after_first" "2. no duplicate PR was opened"
assert_eq "$(jq -r '.prs[0].number' <<<"$out2a")" "$(jq -r '.prs[0].number' <<<"$out2b")" "2. the SAME pr number is reported both times"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 3. unnamed-untracked refusal: nothing staged or committed anywhere
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
echo "stray" > "$CASE_T/alpha/unnamed-new-file.txt"
head_before="$(git -C "$CASE_T/alpha" rev-parse HEAD)"
run_ship 7; rc3=$SHIP_RC
assert_eq "$([ "$rc3" -ne 0 ] && echo nonzero || echo 0)" "nonzero" "3. an unnamed untracked file refuses (nonzero exit)"
assert_contains "$SHIP_ERR" "unnamed-new-file.txt" "3. the refusal names the offending file"
assert_eq "$(git -C "$CASE_T/alpha" rev-parse HEAD)" "$head_before" "3. no commit was made"
assert_eq "$(git -C "$CASE_T/alpha" diff --cached --name-only)" "" "3. nothing was staged either"
rm -rf "$CASE_T"

# an --add'ed untracked file is accepted, and does NOT trip the refusal
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
echo "new" > "$CASE_T/alpha/added.txt"
run_ship --add alpha/added.txt 7; rc3b=$SHIP_RC
assert_eq "$rc3b" "0" "3b. a file named via --add is accepted, not refused"
assert_contains "$(git -C "$CASE_T/alpha" show --stat HEAD)" "added.txt" "3b. the named file is part of the commit"
rm -rf "$CASE_T"

# a named file inside a brand-new directory stages without a `git add -N` workaround, and an
# unnamed sibling in that same new directory is still refused by its own path
setup_case
mkdir -p "$CASE_T/alpha/newdir/sub"
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
echo "new" > "$CASE_T/alpha/newdir/sub/added.txt"
run_ship --add alpha/newdir/sub/added.txt 7; rc3c=$SHIP_RC
assert_eq "$rc3c" "0" "3c. a named file under a brand-new directory is accepted"
assert_contains "$(git -C "$CASE_T/alpha" show --stat HEAD)" "newdir/sub/added.txt" "3c. the named file is part of the commit"
rm -rf "$CASE_T"

setup_case
mkdir -p "$CASE_T/alpha/newdir"
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
echo "new" > "$CASE_T/alpha/newdir/added.txt"
echo "stray" > "$CASE_T/alpha/newdir/stray.txt"
head_before="$(git -C "$CASE_T/alpha" rev-parse HEAD)"
run_ship --add alpha/newdir/added.txt 7; rc3d=$SHIP_RC
assert_eq "$([ "$rc3d" -ne 0 ] && echo nonzero || echo 0)" "nonzero" "3d. an unnamed sibling in a new directory refuses"
assert_contains "$SHIP_ERR" "newdir/stray.txt" "3d. the refusal names the sibling file, not the directory"
assert_eq "$(git -C "$CASE_T/alpha" rev-parse HEAD)" "$head_before" "3d. no commit was made"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 4. rootScope: a root-level change commits on the worktree's own HEAD, never pushed, never a PR
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
mkdir -p "$CASE_T/scripts"
echo "root work" > "$CASE_T/scripts/rootwork.txt"
run_ship --add scripts/rootwork.txt 7; rc4=$SHIP_RC; out4="$SHIP_OUT"
assert_eq "$rc4" "0" "4. a root-only change ships cleanly"
assert_eq "$(jq -r '.prs[0]' <<<"$out4")" "null" "4. no PR for a root-only change"
assert_eq "$(jq -r '.prs | length' <<<"$out4")" "0" "4. .prs is empty for a root-only change"
root_worktree_name="$(jq -r '.rootScope.worktree' <<<"$out4")"
assert_eq "$root_worktree_name" "$(basename "$CASE_T")" "4. rootScope.worktree names the worktree"
n_root_commits="$(jq -r '.rootScope.commits | length' <<<"$out4")"
assert_eq "$([ "${n_root_commits:-0}" -gt 0 ] && echo yes || echo no)" "yes" "4. rootScope.commits is non-empty"
sha4="$(jq -r '.rootScope.commits[0]' <<<"$out4")"
assert_eq "$(git -C "$CASE_T" cat-file -t "$sha4" 2>/dev/null)" "commit" "4. the named sha is a real commit on the worktree"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 5. PR hygiene: a PUBLIC repo's branch is the neutral sl-<hex> scheme, no ticket id on the PR
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
# alpha is PUBLIC: seed the repo-visibility cache at its derived location (governor/).
mkdir -p "$CASE_T/governor"
printf "alpha public\n" > "$CASE_T/governor/.repo-visibility"
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; rc5=$SHIP_RC
assert_eq "$rc5" "0" "5. a public-repo ship still exits 0"
pushed_branch5="$(jq -r '.[0].headRefName' "$CASE_LOG")"
if [[ "$pushed_branch5" =~ ^sl-[0-9a-f]{12}$ ]]; then assert_eq ok ok "5. a PUBLIC repo pushes the neutral sl-<hex> branch"
else assert_eq "$pushed_branch5" "sl-<12hex>" "5. a PUBLIC repo pushes the neutral sl-<hex> branch"; fi
case "$pushed_branch5" in *ticket*|*-7*) assert_eq leak no-leak "5. the branch hides the ticket number";; *) assert_eq ok ok "5. the branch hides the ticket number";; esac
title5="$(jq -r '.[0].title' "$CASE_LOG")"
case "$title5" in *"#7"*) assert_eq leak no-leak "5. a PUBLIC repo's PR title carries no ticket id";; *) assert_eq ok ok "5. a PUBLIC repo's PR title carries no ticket id";; esac
rm -f "$CASE_T/governor/.repo-visibility"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 6. .dispatch-packet.md is never staged, even named explicitly via --add
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
echo "packet content" > "$CASE_T/.dispatch-packet.md"
mkdir -p "$CASE_T/scripts"
echo "root work" > "$CASE_T/scripts/rootwork2.txt"
run_ship --add .dispatch-packet.md 7; rc6=$SHIP_RC
assert_eq "$([ "$rc6" -ne 0 ] && echo refused || echo shipped)" "refused" "6. --add .dispatch-packet.md is refused outright"
assert_eq "$(git -C "$CASE_T" status --porcelain -- .dispatch-packet.md)" "?? .dispatch-packet.md" "6. it is left untracked, never staged"
rm -rf "$CASE_T"

setup_case
echo "packet content" > "$CASE_T/.dispatch-packet.md"
mkdir -p "$CASE_T/scripts"
echo "root work" > "$CASE_T/scripts/rootwork3.txt"
run_ship --add scripts/rootwork3.txt 7; rc6b=$SHIP_RC
assert_eq "$rc6b" "0" "6b. an un-named untracked packet does not block the ship"
assert_eq "$(git -C "$CASE_T" status --porcelain -- .dispatch-packet.md)" "?? .dispatch-packet.md" "6b. the packet is still untracked after the ship"
case "$(git -C "$CASE_T" show --stat --format= HEAD)" in
  *dispatch-packet*) assert_eq staged never-staged "6b. the packet is not in the commit" ;;
  *) assert_eq ok ok "6b. the packet is not in the commit" ;;
esac
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 7. squash-merge awareness: a landed branch pushes nothing and opens no PR on a re-run
# ══════════════════════════════════════════════════════════════════════════════════════════════
mark_pr_merged() { # <number> -- flip one stub PR's state to merged, its head as pushed to origin
  local head oid
  head="$(jq -r --argjson n "$1" '.[] | select(.number == $n) | .headRefName' "$CASE_LOG")"
  oid="$(git -C "$CASE_T/origin-alpha.git" rev-parse "refs/heads/$head")"
  jq --argjson n "$1" --arg o "$oid" 'map(if .number == $n then . + {state:"MERGED", mergedAt:"2026-12-01T00:00:00Z", headRefOid:$o} else . end)' "$CASE_LOG" \
    > "$CASE_LOG.tmp" && mv "$CASE_LOG.tmp" "$CASE_LOG"
}

setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; rc7a=$SHIP_RC; out7a="$SHIP_OUT"
assert_eq "$rc7a" "0" "7. first ship opens the PR"
pr7="$(jq -r '.prs[0].number' <<<"$out7a")"
# Squash-land the branch: origin/main gains a DIFFERENT commit whose tree is byte-identical to
# the branch tip. Ancestry is severed but the content landed; the PR is merged. Plumbing only
# (commit-tree against the bare-side ref) so the working clone never moves off its branch.
git -C "$CASE_T/alpha" fetch -q origin
tree7="$(git -C "$CASE_T/alpha" rev-parse 'HEAD^{tree}')"
parent7="$(git -C "$CASE_T/alpha" rev-parse origin/main)"
s7="$(git -C "$CASE_T/alpha" commit-tree "$tree7" -p "$parent7" -m squash)"
git -C "$CASE_T/alpha" push -q origin "$s7:refs/heads/main"
git -C "$CASE_T/alpha" fetch -q origin
mark_pr_merged "$pr7"
run_ship 7; rc7b=$SHIP_RC; out7b="$SHIP_OUT"
assert_eq "$rc7b" "0" "7. the re-run against the squash-landed repo still exits 0"
assert_eq "$(jq -r '.prs[0]' <<<"$out7b")" "null" "7. no PR for the squash-landed repo"
assert_eq "$(jq -r '.prs | length' <<<"$out7b")" "0" "7. .prs is empty for the squash-landed repo"
assert_eq "$(jq 'length' "$CASE_LOG")" "1" "7. no duplicate PR was opened"
assert_contains "$SHIP_ERR" "skipping push and PR" "7. the skip is logged with its reason"
rm -rf "$CASE_T"

# ── 7b. a merged PR carries the branch even when the tree still differs (main moved past it) ──
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; rc7ba=$SHIP_RC; out7ba="$SHIP_OUT"
assert_eq "$rc7ba" "0" "7b. first ship opens the PR"
pr7b="$(jq -r '.prs[0].number' <<<"$out7ba")"
mark_pr_merged "$pr7b"
# main gains a human-EDITED version of the change (retry = 4): the branch's tree now differs
# from origin/main, but the merged PR already carries the branch's work.
git -C "$CASE_T/alpha" fetch -q origin
blob4="$(printf 'retry = 4\n' | git -C "$CASE_T/alpha" hash-object -w --stdin)"
tree4="$(printf '100644 blob %s\tretry.conf\n' "$blob4" | git -C "$CASE_T/alpha" mktree)"
parent4="$(git -C "$CASE_T/alpha" rev-parse origin/main)"
d7="$(git -C "$CASE_T/alpha" commit-tree "$tree4" -p "$parent4" -m 'merged with edits')"
git -C "$CASE_T/alpha" push -q origin "$d7:refs/heads/main"
git -C "$CASE_T/alpha" fetch -q origin
run_ship 7; rc7bb=$SHIP_RC; out7bb="$SHIP_OUT"
assert_eq "$rc7bb" "0" "7b. the re-run still exits 0"
assert_eq "$(jq -r '.prs[0]' <<<"$out7bb")" "null" "7b. no PR when a merged PR already carries the branch"
assert_eq "$(jq 'length' "$CASE_LOG")" "1" "7b. no duplicate PR was opened"
assert_contains "$SHIP_ERR" "merged PR" "7b. the skip is logged with its reason"
rm -rf "$CASE_T"

# ── 7c. negative control: tree differs and the PR is still open → real work, ship as usual ──
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; rc7ca=$SHIP_RC; out7ca="$SHIP_OUT"
assert_eq "$rc7ca" "0" "7c. first ship opens the PR"
pr7c="$(jq -r '.prs[0].number' <<<"$out7ca")"
git -C "$CASE_T/alpha" fetch -q origin
blob4c="$(printf 'retry = 4\n' | git -C "$CASE_T/alpha" hash-object -w --stdin)"
tree4c="$(printf '100644 blob %s\tretry.conf\n' "$blob4c" | git -C "$CASE_T/alpha" mktree)"
parent4c="$(git -C "$CASE_T/alpha" rev-parse origin/main)"
d7c="$(git -C "$CASE_T/alpha" commit-tree "$tree4c" -p "$parent4c" -m 'main moved past the branch')"
git -C "$CASE_T/alpha" push -q origin "$d7c:refs/heads/main"
git -C "$CASE_T/alpha" fetch -q origin
run_ship 7; rc7cb=$SHIP_RC; out7cb="$SHIP_OUT"
assert_eq "$rc7cb" "0" "7c. the re-run still exits 0"
assert_eq "$(jq -r '.prs[0].number' <<<"$out7cb")" "$pr7c" "7c. the open PR is reused, not duplicated"
assert_eq "$(jq 'length' "$CASE_LOG")" "1" "7c. no duplicate PR was opened"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 8. a commit made after the merge is not in the merged PR: it gets a PR of its own
# ══════════════════════════════════════════════════════════════════════════════════════════════
# What GitHub leaves behind after `gh pr merge --squash --delete-branch`: main holds the branch
# tree as a new commit, the branch is gone, the PR's own ref still reaches its head.
squash_merge_and_delete() { # <pr> <branch>
  local o="$CASE_T/origin-alpha.git" sq
  mark_pr_merged "$1"
  sq="$(git -C "$o" -c user.email=t@t -c user.name=t commit-tree "refs/heads/$2^{tree}" -p refs/heads/main -m squash)"
  git -C "$o" update-ref refs/heads/main "$sq"
  git -C "$o" update-ref "refs/pull/$1/head" "refs/heads/$2"
  git -C "$o" update-ref -d "refs/heads/$2"
  git -C "$CASE_T/alpha" fetch -q --prune origin
}

setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; pr8="$(jq -r '.prs[0].number' <<<"$SHIP_OUT")"
squash_merge_and_delete "$pr8" ticket-7
echo "backoff = 2" >> "$CASE_T/alpha/retry.conf"
run_ship 7; rc8=$SHIP_RC; out8="$SHIP_OUT"
pr8b="$(jq -r '.prs[0].number' <<<"$out8")"
assert_eq "$rc8" "0" "8. the follow-up ship exits 0"
assert_eq "$(jq 'length' "$CASE_LOG")" "2" "8. a commit made after the merge opens its own PR"
assert_eq "$([ "$pr8b" != "$pr8" ] && [ "$pr8b" != "null" ] && echo new || echo "$pr8b")" "new" "8. the report names the new PR"
assert_eq "$(git -C "$CASE_T/origin-alpha.git" rev-parse refs/heads/ticket-7 2>/dev/null)" "$(git -C "$CASE_T/alpha" rev-parse HEAD)" \
  "8. the follow-up commit is pushed"
run_ship 7
assert_eq "$(jq -r '.prs[0].number' <<<"$SHIP_OUT")" "$pr8b" "8. a re-run while it is open reuses it"
squash_merge_and_delete "$pr8b" ticket-7
run_ship 7
assert_eq "$(jq -r '.prs | length' <<<"$SHIP_OUT")" "0" "8. a re-run with nothing new after that merge reports no PR"
assert_eq "$(jq 'length' "$CASE_LOG")" "2" "8. ...and opens none"
assert_eq "$(git -C "$CASE_T/origin-alpha.git" rev-parse -q --verify refs/heads/ticket-7 || echo gone)" "gone" "8. ...and pushes nothing"
rm -rf "$CASE_T"

# ── 8b. the merged head moved on GitHub (a commit this clone never saw): HEAD is its ancestor ──
setup_case
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; pr8c="$(jq -r '.prs[0].number' <<<"$SHIP_OUT")"
o8="$CASE_T/origin-alpha.git"
blob8="$(printf 'retry = 4\n' | git -C "$o8" hash-object -w --stdin)"
tree8="$(printf '100644 blob %s\tretry.conf\n' "$blob8" | git -C "$o8" mktree)"
up8="$(git -C "$o8" -c user.email=t@t -c user.name=t commit-tree "$tree8" -p refs/heads/ticket-7 -m 'edited on GitHub')"
git -C "$o8" update-ref refs/heads/ticket-7 "$up8"
squash_merge_and_delete "$pr8c" ticket-7
assert_eq "$(git -C "$CASE_T/alpha" cat-file -e "$up8" 2>/dev/null && echo present || echo absent)" "absent" "8b. the clone lacks the merged head"
run_ship 7; rc8c=$SHIP_RC
assert_eq "$rc8c" "0" "8b. the re-run exits 0"
assert_eq "$(jq 'length' "$CASE_LOG")" "1" "8b. HEAD behind the merged head opens no PR"
rm -rf "$CASE_T"

# ── 8c. an old merged PR on a reused branch name stops nothing ──
setup_case
jq -n '[{number:5, url:"https://github.com/acme/alpha/pull/5", headRefName:"ticket-7",
         headRefOid:"1111111111111111111111111111111111111111", state:"MERGED", mergedAt:"2026-01-01T00:00:00Z"}]' > "$CASE_LOG"
echo "retry = 3" > "$CASE_T/alpha/retry.conf"
run_ship 7; rc8d=$SHIP_RC; out8d="$SHIP_OUT"
assert_eq "$rc8d" "0" "8c. ship exits 0 beside an old merged PR"
assert_eq "$(jq 'length' "$CASE_LOG")" "2" "8c. the new work gets a new PR"
assert_eq "$(jq -r '.prs | length' <<<"$out8d")" "1" "8c. the report names it"
rm -rf "$CASE_T"

# ══════════════════════════════════════════════════════════════════════════════════════════════
# 9. a new file with a space in its name ships with --add
# ══════════════════════════════════════════════════════════════════════════════════════════════
setup_case
echo "spaced" > "$CASE_T/alpha/a b.txt"
run_ship --add "alpha/a b.txt" 7; rc9=$SHIP_RC
assert_eq "$rc9" "0" "9. --add accepts a file name with a space"
assert_contains "$(git -C "$CASE_T/alpha" show --stat HEAD)" "a b.txt" "9. the file is part of the commit"
rm -rf "$CASE_T"

assert_done
