#!/usr/bin/env bash
# worktree:reap --strip reclaims build output from kept-but-idle worktrees and never touches one a
# live worker holds, a folder holding tracked files, or a checkout that happens to be named like a
# build folder. It runs even when no worktree is reapable, and only with --yes.
#
#   s1-idle     one unmerged commit, idle: node_modules goes; a tracked `dist` and an ignored `build`
#               holding its own git checkout stay
#   s2-live     same, with a live process inside from the start: untouched
#   s3-entered  same, a process moves in after the first check: untouched
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

command -v lsof >/dev/null 2>&1 || { echo "SKIP - lsof unavailable"; exit 0; }

T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/scripts/worktree/lib" "$T/scripts/lib" "$T/scripts/govern/lib" "$T/alpha" "$T/wt" "$T/bin"
cp "$DIR/../../worktree/reap.sh" "$DIR/../../worktree/rm.sh" "$T/scripts/worktree/"
cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/"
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

# Every checkout is a clone of one bare origin, as the meta root and as sub-repo alpha.
git -C "$T/alpha" init -q -b main
git -C "$T/alpha" config user.email t@t; git -C "$T/alpha" config user.name t
mkdir -p "$T/alpha/dist"
echo x > "$T/alpha/file.txt"; echo tracked > "$T/alpha/dist/kept.js"
printf 'node_modules/\n/build/\n/alpha/\n' > "$T/alpha/.gitignore"
git -C "$T/alpha" add -A; git -C "$T/alpha" commit -qm init
git init -q --bare -b main "$T/origin.git"
git -C "$T/alpha" remote add origin "$T/origin.git"
git -C "$T/alpha" push -q origin main

mk() { # <name>: a kept worktree (one unmerged commit) with build output at the root and in alpha
  local d="$T/wt/$1"
  git clone -q "$T/origin.git" "$d"
  git clone -q "$T/origin.git" "$d/alpha"
  git -C "$d/alpha" config user.email t@t; git -C "$d/alpha" config user.name t
  echo work >> "$d/alpha/file.txt"; git -C "$d/alpha" commit -qam "unmerged work"
  mkdir -p "$d/node_modules/.bin" "$d/alpha/node_modules/.bin"
  touch "$d/node_modules/.bin/marker" "$d/alpha/node_modules/.bin/marker"
}
mk s1-idle; mk s2-live; mk s3-entered
git clone -q "$T/origin.git" "$T/wt/s1-idle/build"

( cd "$T/wt/s2-live/alpha" && exec sleep 120 ) & live_pid=$!
bg_reap "$live_pid"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  cwd="$(lsof -a -d cwd -p "$live_pid" -Fn 2>/dev/null)"
  case "$cwd" in *s2-live*) break ;; esac
  sleep 0.3
done

# s3 reads idle in the first pass and busy after it: `lsof` reports a process inside s3 only once
# the reaper has started stripping (s1's node_modules is gone).
real_lsof="$(command -v lsof)"
cat > "$T/bin/lsof" <<EOF
#!/usr/bin/env bash
"$real_lsof" "\$@"
[ -e "$T/wt/s1-idle/node_modules" ] || printf 'p%s\nfcwd\nn%s\n' "$live_pid" "$T/wt/s3-entered/alpha"
EOF
chmod +x "$T/bin/lsof"

there() { [ -e "$1" ] && echo kept || echo gone; }
run() { PATH="$T/bin:$PATH" bash "$T/scripts/worktree/reap.sh" "$@" 2>/dev/null; }

out="$(run --strip)"
assert_contains "$out" "KEEPING (3)" "all three worktrees are kept"
assert_contains "$out" "REAPABLE (0)" "nothing is reapable"
assert_eq "$(there "$T/wt/s1-idle/node_modules")" "kept" "--strip without --yes deletes nothing"

out="$(run --yes --strip)"; rc=$?
assert_eq "$rc" "0" "--yes --strip succeeds"
assert_eq "$(there "$T/wt/s1-idle/node_modules")" "gone" "idle: root node_modules reclaimed with nothing reapable"
assert_eq "$(there "$T/wt/s1-idle/alpha/node_modules")" "gone" "idle: the sub-repo's node_modules reclaimed"
assert_eq "$(there "$T/wt/s1-idle/alpha/dist/kept.js")" "kept" "idle: a dist holding tracked files is skipped"
assert_contains "$out" "skipped alpha/dist" "idle: ...and named"
assert_eq "$(there "$T/wt/s1-idle/build/file.txt")" "kept" "idle: a checkout named build is skipped"
assert_eq "$(git -C "$T/wt/s1-idle/alpha" status --porcelain)" "" "idle: the checkout is still clean"

assert_contains "$out" "live-session(pids: $live_pid)" "live: kept on its live process"
assert_eq "$(there "$T/wt/s2-live/node_modules/.bin/marker")" "kept" "live: root node_modules untouched"
assert_eq "$(there "$T/wt/s2-live/alpha/node_modules/.bin/marker")" "kept" "live: the sub-repo's node_modules untouched"

assert_contains "$out" "stopped: a process is now running inside" "entered after the check: noticed before deleting"
assert_eq "$(there "$T/wt/s3-entered/node_modules/.bin/marker")" "kept" "entered after the check: root node_modules untouched"
assert_eq "$(there "$T/wt/s3-entered/alpha/node_modules/.bin/marker")" "kept" "entered after the check: the sub-repo's node_modules untouched"

kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
assert_done
