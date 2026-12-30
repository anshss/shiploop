#!/usr/bin/env bash
# Installing beside an existing repo (wrap.sh --beside): the repo keeps its path, .git and history,
# and the workspace next to it runs the whole pipeline through the link.
#
# Contract:
#   1. --preflight prints the workspace folder and worktree base and writes nothing.
#   2. The install: <parent>/<name>-workspace holds the scaffold, <name> in it is a symlink to the
#      repo, gitignored and untracked; the repo's HEAD, branch, status, log and .git directory are
#      unchanged; the pointer in the repo's .git names the workspace.
#   2b. Claude Code resolves symlinks before its working-directory check, so the untracked
#      .claude/settings.local.json grants the repo's physical path in permissions.additionalDirectories;
#      settings-merge moves it there from settings.json, adds it back when missing, and never removes
#      or reorders an operator's entries.
#   3. `npm test` at the workspace root runs the repo's tests (test:<repo>, and test with one repo).
#   4. An operator's test key is never overwritten: not by a fresh scaffold over an existing
#      package.json, not by the merge tier.
#   5. The pipeline: file a ticket (a local commit in the workspace root, which has no remote), set
#      its proposal, dispatch (the worktree's <repo> is a linked worktree of the real repo), ship (the
#      branch reaches the repo's own origin and a PR is opened against it), resolve (the ticket
#      lands); afterwards the repo's main, HEAD, branch and status are unchanged.
#   6. A session opened inside the repo gets one SessionStart line naming the workspace; every other
#      hook stays silent there, and a stale pointer is silent too.
#   7. A second beside install on the same repo refuses and names the existing workspace.
#   8. A failure after scaffold rolls back: the workspace folder and pointer are gone, the repo is
#      unchanged. A non-empty workspace folder is a collision (exit 4), nothing written.
#   9. setup's finalization block installs both sub-repo hooks when the Bash tool's shell is zsh
#      (and under bash); with `git config shiploop.hooks false` in the repo it installs neither, and a
#      new worktree and doctor respect that too. Its install block commits the root lockfile the install
#      made, and only that; a pnpm root commits none.
#  10. Wrapping is still an explicit choice that works: wrap.sh without --beside moves the repo into
#      its subfolder and gitignores it, and its settings grant no sub-repo directory (it is real).
#  11. A repo with no remote and no port installs: empty org, no port; doctor notes that a worker cannot
#      open a PR yet and does not fail on it. --autonomy and --project-file reach the workspace.
# Asserts on the hub's wrap.sh, scaffold.sh and commands/setup.md, so it runs from a hub checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/lib/wrap.sh" ] && [ -f "$HUB/commands/setup.md" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
for _n in $(env | sed -n 's/^\(SHIPLOOP_[A-Z0-9_]*\)=.*/\1/p'); do unset "$_n"; done
export SHIPLOOP_PLUGIN_ROOT="$HUB"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

T="$(mktemp -d)"; T="$(cd -P "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
WRAP="$HUB/templates/lib/wrap.sh"

mkrepo() { # <dir> <origin-bare>: a node repo whose test prints a marker, pushed to a bare origin
  git init -q --bare "$2"
  mkdir -p "$1"
  ( cd "$1" && git init -q -b main \
    && printf '{"name":"app","scripts":{"dev":"vite","test":"node -e \\"console.log(1+41)\\""},"devDependencies":{"vite":"5"}}\n' > package.json \
    && echo hi > README.md && git add -A && git commit -qm init \
    && git remote add origin "$2" && git push -q origin main \
    && echo local > scratch.txt ) >/dev/null 2>&1
}
snapshot() { # <repo>: what must never change: HEAD, branch, main's log, status (untracked included)
  printf '%s\n%s\n%s\n%s\n' "$(git -C "$1" rev-parse HEAD)" "$(git -C "$1" rev-parse --abbrev-ref HEAD)" \
    "$(git -C "$1" log --format=%H main)" "$(git -C "$1" status --porcelain)"
}
beside() { # <repo> [extra args]: install beside <repo> as "app"
  local repo="$1"; shift
  ( cd "$repo" && bash "$WRAP" --beside --workspace-dir "$repo" --name app --pm npm --org acme \
      --repos "app:5173:npm run dev" --merge-allowlist "" --yes "$@" )
}

R="$T/code/app"; mkrepo "$R" "$T/origin-app.git"
WS="$T/code/app-workspace"
pre="$(snapshot "$R")"

# ── 1. preflight ─────────────────────────────────────────────────────────────────────────────
out="$( (cd "$R" && bash "$WRAP" --beside --preflight --workspace-dir "$R" --name app) 2>/dev/null)"; rc=$?
assert_eq "$rc" "0" "1. the beside preflight exits 0"
assert_contains "$out" "beside_dir=$WS" "1. it prints the workspace folder"
assert_contains "$out" "worktree_base=$WS/.wt" "1. it prints the worktree base"
[ ! -e "$WS" ]; assert_eq "$?" "0" "1. the preflight creates nothing"
[ ! -e "$R/.git/shiploop-workspace" ]; assert_eq "$?" "0" "1. the preflight writes no pointer"

# ── 2. the install ───────────────────────────────────────────────────────────────────────────
beside "$R" >"$T/beside.log" 2>&1; rc=$?
assert_eq "$rc" "0" "2. the beside install exits 0"
[ -f "$WS/scripts/lib/workspace.sh" ]; assert_eq "$?" "0" "2. the workspace is scaffolded beside the repo"
[ -L "$WS/app" ] && [ "$(readlink "$WS/app")" = "$R" ]; assert_eq "$?" "0" "2. <ws>/app is an absolute symlink to the repo"
assert_contains "$(cat "$WS/.gitignore")" $'\n/app\n' "2. the root .gitignore names /app with no trailing slash"
git -C "$WS" check-ignore -q app; assert_eq "$?" "0" "2. the link is gitignored at the workspace root"
assert_eq "$(git -C "$WS" ls-files -- app)" "" "2. the link is not tracked"
assert_eq "$(git -C "$WS" status --porcelain)" "" "2. the workspace root is clean after its initial commit"
[ -d "$R/.git" ]; assert_eq "$?" "0" "2. the repo's .git is still a directory at its path"
assert_eq "$(snapshot "$R")" "$pre" "2. the repo's HEAD, branch, main log and status are unchanged"
assert_eq "$(cat "$R/.git/shiploop-workspace" 2>/dev/null)" "$WS" "2. the pointer in the repo's .git names the workspace"
assert_eq "$(git -C "$R" remote get-url origin)" "$T/origin-app.git" "2. the repo's origin is untouched"

# ── 2b. the working-directory grant for the linked repo ──────────────────────────────────────
SET="$WS/.claude/settings.local.json"; cp "$SET" "$T/settings.orig"
TSET="$WS/.claude/settings.json"; cp "$TSET" "$T/settings.tracked"
assert_eq "$(jq -c '.permissions.additionalDirectories' "$SET")" "[\"$R\"]" "2b. the fresh local settings grant the repo's physical path"
assert_not_contains "$(cat "$TSET")" "$T" "2b. the tracked settings.json holds no path of this machine"
assert_eq "$(git -C "$WS" ls-files -- .claude/settings.local.json)" "" "2b. the local settings file is not tracked"
jq '.permissions.additionalDirectories = ["/operator/one", "/operator/two"]' "$SET" > "$T/s.json" && mv "$T/s.json" "$SET"
jq --arg r "$R" '.permissions.additionalDirectories = [$r, "/operator/three"]' "$TSET" > "$T/s.json" && mv "$T/s.json" "$TSET"
bash "$HUB/scaffold.sh" --workspace-dir "$WS" --templates "$HUB/templates" --component settings-merge --yes >"$T/smerge.log" 2>&1
assert_eq "$?" "0" "2b. settings-merge exits 0"
assert_eq "$(jq -c '.permissions.additionalDirectories' "$SET")" "[\"/operator/one\",\"/operator/two\",\"$R\"]" \
  "2b. settings-merge adds the missing grant after the operator's entries, in their order"
assert_eq "$(jq -c '.permissions.additionalDirectories' "$TSET")" '["/operator/three"]' \
  "2b. ... and takes the linked repo's grant, and nothing else, out of the tracked file"
bash "$HUB/scaffold.sh" --workspace-dir "$WS" --templates "$HUB/templates" --component settings-merge --yes >"$T/smerge2.log" 2>&1
assert_eq "$(jq -c '.permissions.additionalDirectories' "$SET")" "[\"/operator/one\",\"/operator/two\",\"$R\"]" \
  "2b. a second settings-merge changes nothing"
cp "$T/settings.orig" "$SET"; cp "$T/settings.tracked" "$TSET"

# ── 3. npm test at the root ──────────────────────────────────────────────────────────────────
assert_eq "$(jq -r '.scripts["test:app"]' "$WS/package.json")" "cd app && npm test" "3. test:app runs the repo's detected test command"
assert_eq "$(jq -r '.scripts.test' "$WS/package.json")" "npm run test:app" "3. with one repo, test runs test:app"
if command -v npm >/dev/null 2>&1; then
  tout="$( (cd "$WS" && npm test 2>&1) )"; rc=$?
  assert_eq "$rc" "0" "3. npm test at the workspace root exits 0"
  assert_contains "$tout" "42" "3. npm test at the workspace root ran the repo's own test"
else
  printf 'ok   - 3. npm absent: the package.json keys above are the contract\n'
fi

# ── 4. an operator's test key is never overwritten ───────────────────────────────────────────
F="$T/fresh"; mkrepo "$F/svc" "$T/origin-svc.git"
printf '{"name":"mine","scripts":{"test":"operator-test","test:svc":"operator-svc-test"}}\n' > "$F/package.json"
bash "$HUB/scaffold.sh" --workspace-dir "$F" --templates "$HUB/templates" --pm npm --org acme --repos "svc::" \
  --worktree-base "$F/.wt" --yes >"$T/scaf4.log" 2>&1
assert_eq "$(jq -r '.scripts.test' "$F/package.json")" "operator-test" "4. a scaffold over an existing package.json keeps the operator's test"
assert_eq "$(jq -r '.scripts["test:svc"]' "$F/package.json")" "operator-svc-test" "4. ... and the operator's test:<repo>"
assert_eq "$(jq -r '.scripts.doctor' "$F/package.json")" "bash scripts/lib/hub-resolve.sh --run doctor.sh" "4. the harness keys are still written"
jq '.scripts.test = "operator-again" | del(.scripts["test:svc"])' "$F/package.json" > "$T/p.json" && mv "$T/p.json" "$F/package.json"
bash "$HUB/scaffold.sh" --workspace-dir "$F" --templates "$HUB/templates" --component package-json-merge --yes >"$T/merge4.log" 2>&1
assert_eq "$(jq -r '.scripts.test' "$F/package.json")" "operator-again" "4. the merge tier never overwrites the operator's test"
assert_eq "$(jq -r '.scripts["test:svc"]' "$F/package.json")" "cd svc && npm test" "4. the merge tier adds an absent test:<repo>"
M="$T/multi"; mkrepo "$M/a" "$T/origin-a.git"; mkrepo "$M/b" "$T/origin-b.git"
bash "$HUB/scaffold.sh" --workspace-dir "$M" --templates "$HUB/templates" --pm npm --org acme --repos "a::,b::" \
  --worktree-base "$M/.wt" --yes >"$T/scaf4m.log" 2>&1
assert_eq "$(jq -r '.scripts | has("test:a") and has("test:b")' "$M/package.json")" "true" "4. each repo with a test command gets test:<repo>"
assert_eq "$(jq -r '.scripts | has("test")' "$M/package.json")" "false" "4. with two repos there is no root test"

# ── 5. the pipeline through the link ─────────────────────────────────────────────────────────
GH_PRS="$T/gh-prs.json"; echo '[]' > "$GH_PRS"; export GH_PRS
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
LOG="$GH_PRS"
case "$*" in
  *"repo view"*) echo private; exit 0 ;;
  *"api user"*) echo acme; exit 0 ;;
  *"pr list"*)
    if [[ "$*" == *" --state merged "* ]]; then jq '[.[] | select(.state == "MERGED")]' "$LOG"; else cat "$LOG"; fi
    exit 0 ;;
  *"pr create"*)
    title=""; head=""; repo=""; base=""; args=("$@")
    for ((i=0; i<${#args[@]}; i++)); do
      case "${args[i]}" in
        --title) title="${args[i+1]}" ;; --head) head="${args[i+1]}" ;;
        --repo) repo="${args[i+1]}" ;; --base) base="${args[i+1]}" ;;
      esac
    done
    num=$(( $(jq 'length' "$LOG") + 100 )); url="https://github.com/$repo/pull/$num"
    jq --arg t "$title" --arg h "$head" --arg u "$url" --arg b "$base" --arg r "$repo" --argjson n "$num" \
      '. + [{number:$n, url:$u, headRefName:$h, baseRefName:$b, repo:$r, title:$t, state:"OPEN", isDraft:false}]' \
      "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    echo "$url"; exit 0 ;;
  *"pr view"*)
    num=""; for a in "$@"; do [[ "$a" =~ ^[0-9]+$ ]] && num="$a"; done
    jq --argjson n "${num:-0}" '.[] | select(.number == $n)' "$LOG"; exit 0 ;;
  *) echo '[]'; exit 0 ;;
esac
EOF
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
run_ws() { # <dir> <mechanism path> [args]: a workspace npm script, the way package.json runs it
  local d="$1"; shift
  ( cd "$d" && bash scripts/lib/hub-resolve.sh --run "$@" )
}

printf 'Where: app/README.md\nObserved: it says hi\nFix direction: say hello\nDone when: README says hello\n' \
  | run_ws "$WS" govern/file-ticket.sh "README greeting" Low >"$T/file.log" 2>&1
assert_eq "$?" "0" "5. file-ticket exits 0 in a workspace with no remote"
assert_contains "$(git -C "$WS" log -1 --format=%s)" "file #1" "5. the filing is a local commit in the workspace root"
printf 'Change README.md to say hello.\n' | run_ws "$WS" govern/ticket-set.sh 1 'Proposed solution' >"$T/set.log" 2>&1
assert_eq "$?" "0" "5. ticket-set records the proposal"
run_ws "$WS" govern/dispatch.sh 1 >"$T/dispatch.log" 2>&1
assert_eq "$?" "0" "5. dispatch exits 0"
WT="$WS/.wt/t1"
assert_contains "$(cat "$T/dispatch.log")" "shiploop:worker" "5. dispatch prints the worker spawn"
[ -f "$WT/.dispatch-packet.md" ]; assert_eq "$?" "0" "5. dispatch cut the packet in the worktree"
assert_contains "$(cat "$WT/app/.git" 2>/dev/null)" "gitdir: $R/.git/worktrees/" "5. the worktree's app is a linked worktree of the real repo"
echo hello > "$WT/app/README.md"
( cd "$WT" && bash scripts/lib/hub-resolve.sh --run govern/ship.sh 1 >"$T/ship.json" 2>"$T/ship.err" )
assert_eq "$?" "0" "5. ship exits 0 from the worktree"
assert_eq "$(jq -r '.prs[0].repo + "#" + (.prs[0].number|tostring)' "$T/ship.json" 2>/dev/null)" "app#100" "5. ship's report names the PR"
assert_eq "$(jq -r '.[0].repo + " " + .[0].baseRefName + " " + .[0].headRefName' "$GH_PRS")" "acme/app main ticket-1" \
  "5. the PR is opened against the repo's own GitHub slug, base main"
assert_eq "$(git -C "$T/origin-app.git" show ticket-1:README.md 2>/dev/null)" "hello" "5. the branch reached the repo's own origin"
run_ws "$WS" govern/resolve-ticket.sh 1 <"$T/ship.json" >"$T/resolve.log" 2>&1
assert_eq "$?" "0" "5. resolve exits 0"
assert_contains "$(cat "$T/resolve.log")" "landed" "5. resolve lands the ticket"
assert_eq "$(grep -c '^## #1 ' "$WS/queue/tickets.md")" "0" "5. the ticket block is gone from the queue"
assert_contains "$(git -C "$WS" log -1 --format=%s)" "resolve #1" "5. the resolution is a local commit in the workspace root"
[ -d "$R/.git" ]; assert_eq "$?" "0" "5. the repo's .git is still a directory at its path"
assert_eq "$(snapshot "$R")" "$pre" "5. after the whole pipeline the repo's HEAD, branch, main log and status are unchanged"

# ── 6. a session opened inside the repo ──────────────────────────────────────────────────────
hook() { ( cd "$1" && bash "$HUB/templates/lib/hub-resolve.sh" --hook "$2" 2>/dev/null ) }
line="$(hook "$R" hooks/learnings-digest.sh)"
assert_contains "$line" "workspace at $WS" "6. SessionStart inside the repo names the workspace"
assert_eq "$(printf '%s\n' "$line" | grep -c .)" "1" "6. ... in exactly one line"
mkdir -p "$R/src"
assert_contains "$(hook "$R/src" hooks/learnings-digest.sh)" "workspace at $WS" "6. ... from a subfolder of the repo too"
rmdir "$R/src"
assert_eq "$(hook "$R" hooks/check-main-on-main.sh)$(hook "$R" hooks/model-family-line.sh)" "" "6. every other hook stays silent in the repo"
assert_eq "$(hook "$T/code" hooks/learnings-digest.sh)" "" "6. outside the repo and the workspace: silent"

# ── 7. a second install on the same repo refuses ─────────────────────────────────────────────
( cd "$R" && bash "$WRAP" --beside --preflight --workspace-dir "$R" --name app --beside-dir "$T/code/other" ) >"$T/again.log" 2>&1
assert_eq "$?" "3" "7. a second beside install refuses (exit 3)"
assert_contains "$(cat "$T/again.log")" "already has a shiploop workspace at $WS" "7. ... and names the existing workspace"

# ── 8. rollback and collision ────────────────────────────────────────────────────────────────
R2="$T/code2/app"; mkrepo "$R2" "$T/origin-app2.git"; pre2="$(snapshot "$R2")"
WRAP_TEST_FAIL_AT=beside-scaffolded beside "$R2" >"$T/rb.log" 2>&1
assert_eq "$?" "1" "8. a failure after scaffold exits 1"
[ ! -e "$T/code2/app-workspace" ]; assert_eq "$?" "0" "8. the workspace folder is removed"
[ ! -e "$R2/.git/shiploop-workspace" ]; assert_eq "$?" "0" "8. no pointer is left"
assert_eq "$(snapshot "$R2")" "$pre2" "8. the repo is unchanged"
mkdir -p "$T/code2/app-workspace" && echo x > "$T/code2/app-workspace/keep"
beside "$R2" >"$T/coll.log" 2>&1
assert_eq "$?" "4" "8. a non-empty workspace folder is a collision (exit 4)"
assert_eq "$(ls "$T/code2/app-workspace")" "keep" "8. the collision writes nothing into the existing folder"

# ── 9. setup's finalization block, from zsh and from bash ────────────────────────────────────
block="$(awk '/^PLUGIN_ROOT="\$PLUGIN_ROOT" bash -c '\''$/ {f=1} f {print} f && /^'\''$/ {exit}' "$HUB/commands/setup.md")"
assert_contains "$block" "install_subrepo_pre_commit_hook" "9. setup.md carries the finalization block"
hooks_of() { # <repo>: the two managed hooks, byte-compared with the plugin's sources
  local hd="$1/.git/hooks"
  cmp -s "$hd/prepare-commit-msg" "$HUB/templates/githooks/prepare-commit-msg" && printf 'attribution ' || printf 'no-attribution '
  cmp -s "$hd/pre-commit" "$HUB/templates/githooks/pre-commit" && printf 'pre-commit' || printf 'no-pre-commit'
}
for sh in zsh bash; do
  if ! command -v "$sh" >/dev/null 2>&1; then
    printf 'ok   - 9. %s absent here: its run is not exercised on this host\n' "$sh"
    continue
  fi
  rm -f "$R/.git/hooks/prepare-commit-msg" "$R/.git/hooks/pre-commit"
  ( cd "$WS" && PLUGIN_ROOT="$HUB" "$sh" -c "$block" ) >"$T/final-$sh.log" 2>&1
  assert_eq "$?" "0" "9. the finalization block exits 0 under $sh"
  assert_eq "$(hooks_of "$R")" "attribution pre-commit" "9. under $sh it installs both sub-repo hooks into the repo"
done

rm -f "$R/.git/hooks/prepare-commit-msg" "$R/.git/hooks/pre-commit"
git -C "$R" config shiploop.hooks false
( cd "$WS" && PLUGIN_ROOT="$HUB" bash -c "$block" ) >"$T/final-off.log" 2>&1
assert_eq "$?" "0" "9. with shiploop.hooks false the block still exits 0"
assert_eq "$(hooks_of "$R")" "no-attribution no-pre-commit" "9. ... and installs neither hook"
run_ws "$WS" worktree/new.sh hooks-off >"$T/wt-off.log" 2>&1
assert_eq "$?" "0" "9. a new worktree is created with the hooks off"
assert_eq "$(hooks_of "$R")" "no-attribution no-pre-commit" "9. ... and installs neither hook"
assert_not_contains "$(run_ws "$WS" doctor.sh 2>&1)" "attribution hook missing" "9. doctor does not ask for hooks the owner turned off"
git -C "$R" config --unset shiploop.hooks
assert_contains "$(run_ws "$WS" doctor.sh 2>&1)" "attribution hook missing" "9. control: without the setting doctor reports the missing hook"

iblock="$(awk '/^PM="\$ROOT_PM" bash -c '\''$/ {f=1} f {print} f && /^'\''$/ {exit}' "$HUB/commands/setup.md")"
assert_contains "$iblock" "root lockfile" "9. setup.md carries the install block"
mkdir -p "$T/pmbin"
for pm in npm pnpm; do
  lock=package-lock.json; [ "$pm" = pnpm ] && lock=pnpm-lock.yaml
  printf '#!/bin/sh\n[ "$1" = install ] && echo made > %s\nexit 0\n' "$lock" > "$T/pmbin/$pm"; chmod +x "$T/pmbin/$pm"
done
echo note > "$WS/operator-note.txt"
( cd "$WS" && PATH="$T/pmbin:$PATH" ROOT_PM=npm bash -c "$iblock" ) >"$T/inst.log" 2>&1
assert_eq "$?" "0" "9. the install block exits 0"
assert_eq "$(git -C "$WS" show --name-only --format= HEAD)" "package-lock.json" "9. it commits the root lockfile, and only that"
heads="$(git -C "$WS" rev-parse HEAD)"
( cd "$WS" && PATH="$T/pmbin:$PATH" ROOT_PM=npm bash -c "$iblock" ) >"$T/inst2.log" 2>&1
( cd "$WS" && PATH="$T/pmbin:$PATH" ROOT_PM=pnpm bash -c "$iblock" ) >"$T/inst3.log" 2>&1
assert_eq "$(git -C "$WS" rev-parse HEAD)" "$heads" "9. an unchanged lockfile, or a pnpm root, makes no commit"
rm -f "$WS/operator-note.txt" "$WS/pnpm-lock.yaml"

# ── 6 (end). a stale pointer is silent ───────────────────────────────────────────────────────
mv "$WS" "$WS.moved"
assert_eq "$(hook "$R" hooks/learnings-digest.sh)" "" "6. a pointer naming a workspace that is gone stays silent"
mv "$WS.moved" "$WS"

# ── 10. wrapping stays an explicit choice that works ─────────────────────────────────────────
W="$T/wrapme"; mkrepo "$W" "$T/origin-wrapme.git"; ( cd "$W" && rm -f scratch.txt )
out="$(bash "$WRAP" --workspace-dir "$W" --name wrapme --pm npm --org acme --repos "wrapme::" \
  --merge-allowlist "" --confirm-live-writer --yes 2>&1)"; rc=$?
assert_eq "$rc" "0" "10. wrap.sh without --beside exits 0"
[ -d "$W/wrapme/.git" ] && [ ! -L "$W/wrapme" ]; assert_eq "$?" "0" "10. the repo moved into its subfolder with its .git"
git -C "$W" check-ignore -q wrapme; assert_eq "$?" "0" "10. the wrapped subfolder is gitignored"
[ ! -e "$W/.git/shiploop-workspace" ] && [ ! -e "$W/wrapme/.git/shiploop-workspace" ]; assert_eq "$?" "0" "10. wrap writes no beside pointer"
assert_eq "$(jq -c '.permissions.additionalDirectories // []' "$W/.claude/settings.local.json")" "[]" \
  "10. the wrapped (real directory) sub-repo gets no directory grant"
bash "$HUB/scaffold.sh" --workspace-dir "$W" --templates "$HUB/templates" --component settings-merge --yes >"$T/wmerge.log" 2>&1
assert_eq "$(jq -c '.permissions.additionalDirectories // []' "$W/.claude/settings.local.json")" "[]" \
  "10. settings-merge adds none to the wrap layout either"

# ── 11. a repo with no remote and no port ────────────────────────────────────────────────────
N="$T/noremote/tool"; mkdir -p "$N"
( cd "$N" && git init -q -b main && echo hi > README.md && git add -A && git commit -qm init ) >/dev/null 2>&1
printf -- '- Only the owner uses this: fix forward. (from README.md)\n' > "$T/project.txt"
( cd "$N" && bash "$WRAP" --beside --workspace-dir "$N" --name tool --pm npm --org "" --repos "tool::" \
    --merge-allowlist "" --autonomy observe --project-file "$T/project.txt" --yes ) >"$T/noremote.log" 2>&1
assert_eq "$?" "0" "11. a repo with no remote and no port installs"
NW="$T/noremote/tool-workspace"
assert_eq "$(bash -c '. "$1/scripts/lib/workspace.sh"; printf "%s|%s|%s" "$GITHUB_ORG" "${REPO_PORTS[0]}" "$GOVERN_AUTONOMY"' _ "$NW")" "||observe" \
  "11. the org and port are empty, and --autonomy reached workspace.sh"
assert_contains "$(cat "$NW/CLAUDE.md")" "Only the owner uses this: fix forward." "11. --project-file reached CLAUDE.md"
assert_eq "$(git -C "$NW" status --porcelain)" "" "11. ... inside the initial commit"
dout="$(run_ws "$NW" doctor.sh 2>&1)"
assert_contains "$dout" "a worker cannot open a PR until the repo has a remote" "11. doctor notes what the missing remote means"
assert_not_contains "$dout" "'GITHUB_ORG' is empty" "11. ... and does not fail on it"
assert_contains "$dout" "autonomy: observe" "11. doctor prints the rung"

assert_done
