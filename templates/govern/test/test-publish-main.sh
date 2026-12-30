#!/usr/bin/env bash
# The one way a govern script publishes to main (lib/common.sh), and which checkout it publishes from:
#   1. on a branch, or a detached HEAD, publish_main, push_main and publish_guard return 18,
#      nothing is committed, and origin/main does not move;
#   2. on main it commits exactly the named paths: what else is staged stays staged and uncommitted;
#      a deletion and a new file count, an ignored or absent path is no error;
#   3. a commit that git refuses returns 19 with git's own message, and so does a call with no path;
#   4. a push that origin rejects returns 10, and the next call publishes the commit left behind;
#   5. a push origin rejects because it moved is rebased and retried;
#   6. no git repo, no origin and GOVERN_NO_PUSH=1 are not failures;
#   7. commit_meta_to_main always returns 0, and says when it published nothing;
#   8. GOVERN_USE_MAIN_CHECKOUT=1 makes a script run in a linked worktree edit the main checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

T="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T"' EXIT
unset GOVERN_NO_PUSH
W="$T/ws"; O="$T/origin.git"
mkdir -p "$W/queue" "$W/governor"
mk_ws_stub "$W"
git init -q --bare "$O"; git -C "$O" symbolic-ref HEAD refs/heads/main
git -C "$W" init -q
git -C "$W" symbolic-ref HEAD refs/heads/main
git -C "$W" config user.email t@t; git -C "$W" config user.name t
git -C "$W" config core.hooksPath "$W/.git/hooks"; mkdir -p "$W/.git/hooks"
printf 'one\n' > "$W/queue/tickets.md"; printf 'x\n' > "$W/other.md"; printf 'gone\n' > "$W/old.md"
printf 'governor/ignored\n' > "$W/.gitignore"
git -C "$W" add -A; git -C "$W" commit -qm init
git -C "$W" remote add origin "$O"; git -C "$W" push -q origin main 2>/dev/null
source "$DIR/../lib/common.sh"
set +e

origin_main() { git -C "$O" rev-parse main; }
head_of() { git -C "$W" rev-parse HEAD; }
edit() { printf '%s\n' "$1" >> "$W/queue/tickets.md"; }
run() { OUT="$("$@" 2>&1)"; RC=$?; }

# ── 1. any HEAD but main ─────────────────────────────────────────────────────────────────────────
base="$(origin_main)"
git -C "$W" checkout -q -b feature
printf 'unmerged\n' > "$W/feature.md"; git -C "$W" add feature.md; git -C "$W" commit -qm "feature work"
for where in "on branch 'feature'" "detached at"; do
  [[ "$where" == detached* ]] && git -C "$W" checkout -q --detach
  h="$(head_of)"; edit "edit $where"
  run govern::publish_guard "$W";                       assert_eq "$RC" "18" "1. guard, $where: 18"
  assert_contains "$OUT" "$where" "1. ...naming the HEAD"
  assert_contains "$OUT" "switch main" "1. ...and the way out"
  run govern::publish_main "$W" "m" queue/tickets.md;   assert_eq "$RC" "18" "1. publish_main, $where: 18"
  run govern::push_main "$W";                           assert_eq "$RC" "18" "1. push_main, $where: 18"
  run govern::commit_meta_to_main "$W" queue/tickets.md "m"
  assert_eq "$RC" "0" "7. commit_meta_to_main, $where: still 0"
  assert_contains "$OUT" "was not published (rc 18)" "7. ...and logs it"
  assert_eq "$(head_of)" "$h" "1. $where: nothing was committed"
  assert_eq "$(origin_main)" "$base" "1. $where: origin/main did not move"
done
git -C "$W" checkout -q main 2>/dev/null
git -C "$W" show HEAD:queue/tickets.md > "$W/queue/tickets.md"

# ── 2. only the named paths ──────────────────────────────────────────────────────────────────────
edit two; printf 'staged by someone else\n' >> "$W/other.md"; git -C "$W" add other.md
rm "$W/old.md"; printf 'n\n' > "$W/new file.md"; printf 'i\n' > "$W/governor/ignored"
run govern::publish_main "$W" "publish these" queue/tickets.md old.md "new file.md" governor/ignored absent.md "$T/outside"
assert_eq "$RC" "0" "2. publish on main: 0 ($OUT)"
assert_eq "$(git -C "$O" show --name-only --format=%s main | sed '/^$/d' | sort | tr '\n' '|')" "new file.md|old.md|publish these|queue/tickets.md|" \
  "2. origin/main carries the edit, the deletion and the new file, and nothing else"
assert_eq "$(git -C "$W" diff --cached --name-only)" "other.md" "2. the unrelated staged file is still staged, uncommitted"

# ── 3. git refuses the commit ────────────────────────────────────────────────────────────────────
printf '#!/bin/sh\necho "HOOK SAYS NO" >&2\nexit 1\n' > "$W/.git/hooks/pre-commit"; chmod +x "$W/.git/hooks/pre-commit"
base="$(origin_main)"; edit three
run govern::publish_main "$W" "m" queue/tickets.md
assert_eq "$RC" "19" "3. a failing pre-commit hook: 19"
assert_contains "$OUT" "HOOK SAYS NO" "3. ...with git's message"
assert_contains "$(cat "$W/queue/tickets.md")" "three" "3. ...and the edit still in the tree"
assert_eq "$(origin_main)" "$base" "3. ...and origin/main where it was"
rm "$W/.git/hooks/pre-commit"
: > "$W/.git/index.lock"
run govern::publish_main "$W" "m" queue/tickets.md
assert_eq "$RC" "19" "3. a locked index is a failure, not 'nothing to commit'"
rm "$W/.git/index.lock"
run govern::publish_main "$W" "m";                      assert_eq "$RC" "19" "3. no path given: 19"

# ── 4. origin refuses the push ───────────────────────────────────────────────────────────────────
printf '#!/bin/sh\nexit 1\n' > "$O/hooks/pre-receive"; chmod +x "$O/hooks/pre-receive"
run govern::publish_main "$W" "left behind" queue/tickets.md
assert_eq "$RC" "10" "4. a rejected push: 10"
assert_contains "$OUT" "push to origin/main failed" "4. ...saying so"
assert_eq "$(git -C "$W" log -1 --format=%s)" "left behind" "4. ...with the commit on local main"
assert_eq "$(origin_main)" "$base" "4. ...and origin/main where it was"
rm "$O/hooks/pre-receive"
run govern::publish_main "$W" "m" queue/tickets.md
assert_eq "$RC" "0" "4. the next call, with nothing to commit: 0"
assert_eq "$(origin_main)" "$(head_of)" "4. ...published the commit left behind"

# ── 5. origin moved ──────────────────────────────────────────────────────────────────────────────
git clone -q "$O" "$T/peer" 2>/dev/null
( cd "$T/peer" && git config user.email p@p && git config user.name p && echo p > peer.md && git add peer.md && git commit -qm peer && git push -q origin main 2>/dev/null )
edit five
run govern::publish_main "$W" "after the peer" queue/tickets.md
assert_eq "$RC" "0" "5. origin moved: rebased and pushed"
assert_eq "$(git -C "$O" log -2 --format=%s main | tr '\n' '|')" "after the peer|peer|" "5. ...on top of the peer's commit"
assert_eq "$(git -C "$W" diff HEAD --name-only)" "other.md" "5. ...with the unrelated edit still there"

# ── 6. nothing to publish to ─────────────────────────────────────────────────────────────────────
base="$(origin_main)"; edit six
GOVERN_NO_PUSH=1 run govern::publish_main "$W" "held" queue/tickets.md
assert_eq "$RC $(git -C "$W" log -1 --format=%s)" "0 held" "6. GOVERN_NO_PUSH=1 commits"
assert_eq "$(origin_main)" "$base" "6. ...and does not push"
mkdir "$T/plain"; run govern::publish_main "$T/plain" "m" f; assert_eq "$RC" "0" "6. not a git repo: 0"
git -C "$W" remote remove origin; edit seven
run govern::publish_main "$W" "local" queue/tickets.md
assert_eq "$RC $(git -C "$W" log -1 --format=%s)" "0 local" "6. no origin: committed, 0"

# ── 8. a script run in a linked worktree ─────────────────────────────────────────────────────────
git -C "$W" worktree add -q --detach "$T/linked" HEAD 2>/dev/null
mkdir -p "$T/linked/scripts/lib"; cp "$W/scripts/lib/workspace.sh" "$T/linked/scripts/lib/"
cat > "$T/writer.sh" <<SH
#!/usr/bin/env bash
[[ "\$1" == main ]] && GOVERN_USE_MAIN_CHECKOUT=1
source "$DIR/../lib/common.sh"
echo "written by \$1" >> "\$TICKETS_FILE"
printf '%s %s %s' "\$WS_ROOT" "\$META_ROOT" "\$(bash -c 'printf %s "\$GOVERN_WS_ROOT"')"
SH
where="$(cd "$T/linked" && GOVERN_WS_ROOT="$T/linked" bash "$T/writer.sh" main 2>&1)"
assert_eq "$where" "$W $W $W" "8. every root, a child script's included, is the main checkout"
assert_contains "$(cat "$W/queue/tickets.md")" "written by main" "8. the main checkout's file is edited"
assert_not_contains "$(cat "$T/linked/queue/tickets.md")" "written by main" "8. ...not the worktree's"
where="$(cd "$T/linked" && GOVERN_WS_ROOT="$T/linked" bash "$T/writer.sh" off 2>&1)"
assert_eq "$where" "$T/linked $T/linked $T/linked" "8. without the switch the worktree stays the root"
where="$(cd "$W" && GOVERN_WS_ROOT="$W" bash "$T/writer.sh" main 2>&1)"
assert_eq "$where" "$W $W $W" "8. in the main checkout the switch changes nothing"
printf 'gitdir: ../ws/.git/worktrees/linked\n' > "$T/linked/.git"
where="$(GOVERN_WS_ROOT="$T/linked" bash "$T/writer.sh" main 2>&1)"
assert_eq "$where" "$W $W $W" "8. a relative gitdir resolves too"

assert_done
