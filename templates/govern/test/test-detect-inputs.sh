#!/usr/bin/env bash
# Hermetic tests for templates/lib/detect-inputs.sh (the one-shot interview-
# defaults probe used by /shiploop:setup W0 / Phase 1).
#
# Like wrap.sh, detect-inputs.sh lives only in the hub/template checkout, so
# this test SKIPs when run from a scaffolded workspace where it is absent.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

DETECT="$(cd "$DIR/../../lib" 2>/dev/null && pwd)/detect-inputs.sh"
[ -f "$DETECT" ] || { echo "SKIP: detect-inputs.sh not found (installed workspace, not the hub) — $DETECT" >&2; exit 77; }

# Run with gh stripped from PATH so visibility is deterministic ("unknown").
run_detect() { PATH=/usr/bin:/bin /bin/bash "$DETECT" "$@"; }

mk_npm_repo() { # <dir> <origin-url> <dev-script> <lockfile>
  mkdir -p "$1"
  ( cd "$1"; git init -q; git config user.email t@t; git config user.name t
    [ -n "$2" ] && git remote add origin "$2"
    printf '{"scripts":{"dev":"%s"}}\n' "$3" > package.json
    [ -n "$4" ] && : > "$4" )
}

# ══════════════════════════════════════════════════════════════════════════════
# 1. fresh mode — multi-repo: ports, collisions, lockfile signals, org
# ══════════════════════════════════════════════════════════════════════════════
echo "── 1. fresh mode ──" >&2
W="$(mktemp -d)"
mk_npm_repo "$W/web" "git@github.com:acme/web.git" "next dev -p 3000" "pnpm-lock.yaml"
mk_npm_repo "$W/api" "https://github.com/acme/api.git" "PORT=3000 node server.js" "package-lock.json"
mkdir -p "$W/svc"; ( cd "$W/svc"; git init -q; printf 'module m\n' > go.mod )
mkdir -p "$W/not-a-repo"   # no .git — must be ignored

out="$(run_detect --workspace-dir "$W" --mode fresh)"; rc=$?
assert_eq "$rc" "0" "1. fresh detect exits 0"
assert_eq "$(grep -c '^repo=' <<<"$out")" "3" "1. three repos detected (non-repo dir ignored)"
assert_contains "$out" "org=acme" "1. org parsed from first origin"
assert_contains "$out" "root_pm=npm" "1. root PM defaults to npm (no root lockfile)"
WP="$(cd "$W" && pwd -P)"   # detect-inputs canonicalizes (macOS /var → /private/var)
assert_contains "$out" "worktree_base=$WP/.wt" "1. worktree base = \$WORKSPACE_DIR/.wt (inside the workspace root)"
assert_contains "$out" "|pnpm dev|" "1. pnpm lockfile → pnpm dev"
assert_contains "$out" "|npm run dev|" "1. package-lock → npm run dev"
assert_contains "$out" "|go run ./...|" "1. go.mod fallback"
assert_contains "$out" "repos_spec=" "1. repos_spec emitted"
# port collision: both claim 3000; exactly one must be bumped to 3001
p_web="$(sed -n 's/^repo=web|\([0-9]*\)|.*/\1/p' <<<"$out")"
p_api="$(sed -n 's/^repo=api|\([0-9]*\)|.*/\1/p' <<<"$out")"
[ "$p_web" != "$p_api" ] && printf 'ok   - 1. colliding ports resolved (%s vs %s)\n' "$p_api" "$p_web" \
  || { printf 'FAIL - 1. port collision unresolved (both %s)\n' "$p_web"; ASSERT_FAILS=$((ASSERT_FAILS+1)); }
case "$p_web$p_api" in *3000*) : ;; *) printf 'FAIL - 1. neither repo kept port 3000\n'; ASSERT_FAILS=$((ASSERT_FAILS+1)) ;; esac
assert_contains "$out" "|unknown" "1. visibility=unknown when gh is unavailable"

# ══════════════════════════════════════════════════════════════════════════════
# 2. wrap mode — single repo, name from origin, empty-port spec shape
# ══════════════════════════════════════════════════════════════════════════════
echo "── 2. wrap mode ──" >&2
R="$(mktemp -d)/proj-folder"
mk_npm_repo "$R" "https://github.com/anshss/vibelab.git" "next dev" "package-lock.json"
out="$(run_detect --workspace-dir "$R" --mode wrap)"; rc=$?
assert_eq "$rc" "0" "2. wrap detect exits 0"
assert_contains "$out" "repo=vibelab|" "2. NAME from origin (not the folder name)"
assert_contains "$out" "org=anshss" "2. org from https origin"
assert_contains "$out" "repos_spec=vibelab::npm run dev" "2. empty port → name::cmd spec"

# no origin → folder name
R2="$(mktemp -d)/bareproj"
mk_npm_repo "$R2" "" "vite" "yarn.lock"
out="$(run_detect --workspace-dir "$R2" --mode wrap)"
assert_contains "$out" "repo=bareproj|" "2. no origin → folder-name fallback"
assert_contains "$out" "|yarn dev|" "2. yarn lockfile signal"

# ══════════════════════════════════════════════════════════════════════════════
# 3. argument errors
# ══════════════════════════════════════════════════════════════════════════════
echo "── 3. argument errors ──" >&2
run_detect --workspace-dir "$R" >/dev/null 2>&1; assert_eq "$?" "2" "3. missing --mode → exit 2"
run_detect --workspace-dir "$R" --mode bogus >/dev/null 2>&1; assert_eq "$?" "2" "3. bad --mode → exit 2"

# ══════════════════════════════════════════════════════════════════════════════
# 4. test and run commands, port defaults, the workspace name
# ══════════════════════════════════════════════════════════════════════════════
echo "── 4. test/run commands, ports, workspace name ──" >&2
W4="$(mktemp -d)"
mkdir -p "$W4/app"; ( cd "$W4/app"; git init -q
  printf '{"scripts":{"dev":"vite","test":"vitest run","start":"node server.js"},"devDependencies":{"vite":"5"}}\n' > package.json
  : > pnpm-lock.yaml )
mkdir -p "$W4/svc"; ( cd "$W4/svc"; git init -q; printf 'module m\n' > go.mod )
mkdir -p "$W4/web"; ( cd "$W4/web"; git init -q
  printf '{"scripts":{"dev":"next dev","test":"echo \\"Error: no test specified\\" && exit 1"},"dependencies":{"next":"14"}}\n' > package.json )
mkdir -p "$W4/api"; ( cd "$W4/api"; git init -q; printf '{"scripts":{"dev":"node index.js"}}\n' > package.json; printf 'PORT=8080\n' > .env.example )
out="$(run_detect --workspace-dir "$W4" --mode fresh)"
assert_contains "$out" "repo_test=app|pnpm test" "4. the package.json test script under the repo's own package manager"
assert_contains "$out" "repo_run=app|pnpm start" "4. the start script is the run command"
assert_contains "$out" "repo=app|5173|pnpm dev|" "4. vite's default port when the dev script names none"
assert_contains "$out" "repo_test=svc|go test ./..." "4. go.mod gives go test"
assert_contains "$out" "repo_run=svc|go run ./..." "4. go.mod gives go run"
assert_contains "$out" "repo_test=web|" "4. a repo line is printed even with no test command"
assert_not_contains "$out" "repo_test=web|npm test" "4. npm's placeholder test script does not count"
assert_contains "$out" "repo=web|3000|" "4. next's default port"
assert_contains "$out" "repo=api|8080|" "4. PORT= in .env.example"
assert_contains "$out" "workspace_name=$(basename "$W4")" "4. several repos: the workspace is named after the folder"
out="$(run_detect --workspace-dir "$W4/app" --mode wrap)"
assert_contains "$out" "workspace_name=app" "4. one repo: the workspace is named after the repo"
out="$(run_detect --repo-dir "$W4/app")"
assert_eq "$out" $'dev=pnpm dev\ntest=pnpm test\nrun=pnpm start\nport=5173' "4. --repo-dir prints one repo's commands and port"

# ── SHIPLOOP_WORKTREE_HOME moves the default worktree base ──
echo "── worktree home ──" >&2
HW="$(mktemp -d)"; HW="$(cd "$HW" && pwd -P)"
mk_npm_repo "$HW/myws/web" "" "next dev" ""
out="$(SHIPLOOP_WORKTREE_HOME="$HW/trees/" /bin/bash "$DETECT" --workspace-dir "$HW/myws" --mode fresh)"
assert_contains "$out" "worktree_base=$HW/trees/myws.wt" "the base is <home>/<workspace folder>.wt"
out="$(env -u SHIPLOOP_WORKTREE_HOME /bin/bash "$DETECT" --workspace-dir "$HW/myws" --mode fresh)"
assert_contains "$out" "worktree_base=$HW/myws/.wt" "unset keeps .wt/"
rm -rf "$HW"

assert_done
