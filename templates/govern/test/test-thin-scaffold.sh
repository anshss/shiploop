#!/usr/bin/env bash
# What a new workspace gets, per install profile, and what an existing one keeps.
#
# Contract:
#   1. A fresh scaffold of one repo held in an outer folder of another name: no placeholder survives
#      in CLAUDE.md, README.md, package.json or a live workspace.sh line, and nothing is named after
#      the outer folder (the workspace takes the repo's name).
#   2. Thin (the default): the thin seed carries the ability habit, lists each repo's detected dev,
#      test and run commands, and holds no advisor-posture prohibition; the native path rules are
#      in .claude/rules; package.json leaves out the escalation and externalize entry points; no
#      appendix; the first-session marker is in .git.
#   3. Full (--profile full): today's seed with its repo table filled, the appendix, no native rules,
#      every entry point.
#   4. An existing workspace with no profile line stays full through /shiploop:update's merge tier:
#      no native rules, no thin seed, no profile line appended.
#   5. The wrap path still works and passes --profile through to scaffold.sh.
# Asserts on the hub's scaffold.sh and wrap.sh, so it runs from a hub checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/seed/thin/CLAUDE.md" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
for _n in $(env | sed -n 's/^\(SHIPLOOP_[A-Z0-9_]*\)=.*/\1/p'); do unset "$_n"; done

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkrepo() { # <dir>: a node repo with dev, test and start scripts, on vite
  mkdir -p "$1"
  ( cd "$1" && git init -q \
    && printf '{"name":"x","scripts":{"dev":"vite","test":"node --test","start":"node server.js"},"devDependencies":{"vite":"5"}}\n' > package.json \
    && git -c user.email=t@t -c user.name=t add -A && git -c user.email=t@t -c user.name=t commit -qm init ) >/dev/null 2>&1
}
scaf() { # <ws> <repos-spec> [extra args...]
  local ws="$1" spec="$2"; shift 2
  bash "$HUB/scaffold.sh" --workspace-dir "$ws" --templates "$HUB/templates" --pm npm --org acme \
    --repos "$spec" --worktree-base "$ws/.wt" --git-init --yes "$@" >"$T/scaf.log" 2>&1
}
placeholders() { # <file>... -> any placeholder left in them
  grep -nE '<(repo|workspace|org|stack|port)>|__[A-Z][A-Z_]*__' "$@" 2>/dev/null || true
}

# ── 1./2. thin, one repo inside an outer folder ──────────────────────────────────────────────
W="$T/outer-folder-xyz"; mkrepo "$W/myapp"
scaf "$W" "myapp:5173:npm run dev"; assert_eq "$?" "0" "1. a fresh scaffold exits 0"
live_ws="$(grep -vE '^[[:space:]]*#' "$W/scripts/lib/workspace.sh" | sed 's/#.*$//')"
assert_eq "$(placeholders "$W/CLAUDE.md" "$W/README.md" "$W/package.json")" "" "1. no placeholder in CLAUDE.md, README.md or package.json"
assert_eq "$(printf '%s\n' "$live_ws" | grep -E '__[A-Z][A-Z_]*__')" "" "1. no placeholder in a live workspace.sh line"
assert_eq "$(grep -l 'outer-folder-xyz' "$W/CLAUDE.md" "$W/README.md" "$W/package.json" 2>/dev/null)" "" \
  "1. CLAUDE.md, README.md and package.json are not named after the outer folder"
assert_eq "$(jq -r .name "$W/package.json")" "myapp-workspace" "1. package.json is named after the repo"
assert_contains "$(head -1 "$W/CLAUDE.md")" "# myapp" "1. CLAUDE.md's title is the repo's name"
assert_contains "$(head -1 "$W/README.md")" "# myapp on shiploop" "1. README's title is the repo's name"
assert_contains "$live_ws" 'META_NAME="myapp"' "1. META_NAME is the repo's name"

assert_contains "$live_ws" 'SHIPLOOP_PROFILE="thin"' "2. the default profile is thin"
C="$(cat "$W/CLAUDE.md")"
assert_contains "$C" "## The ability habit" "2. the thin seed carries the ability habit"
assert_contains "$C" "A need met twice becomes an ability" "2. ... the need-met-twice rule"
assert_contains "$C" "A recurring mistake becomes a rule" "2. ... the recurring-mistake rule"
assert_contains "$C" '| `myapp/` | `npm run dev` | `npm test` | `npm start` | `5173` |' "2. the repo table lists the detected dev, test and run commands"
assert_not_contains "$C" "Never read or edit product source" "2. no advisor-posture prohibition"
assert_not_contains "$C" "This session is the advisor" "2. no advisor posture at all"
assert_contains "$C" "SHIPLOOP_ROUTER_POSTURE=1" "2. the seed says how to switch a component on"
assert_eq "$(ls "$W/.claude/rules" 2>/dev/null | tr '\n' ' ')" "shiploop-govern.md shiploop-shell.md shiploop-worklist.md " "2. the native path rules are installed"
assert_eq "$(jq -r '.scripts | has("govern:escalations-emit") or has("govern:externalize")' "$W/package.json")" "false" \
  "2. thin package.json leaves out the escalation and externalize entry points"
assert_eq "$(jq -r '.scripts | has("govern:dispatch") and has("worktree:new") and has("doctor")' "$W/package.json")" "true" \
  "2. thin package.json keeps the worker, worktree and doctor entry points"
[ ! -f "$W/CLAUDE-APPENDIX.md" ]; assert_eq "$?" "0" "2. a thin install has no appendix"
[ -f "$W/.git/shiploop-first-session" ]; assert_eq "$?" "0" "2. the first-session marker is in .git"

# The initial commit runs the .githooks stubs, which resolve the plugin: it must land even where no
# plugin resolves from the environment (an empty HOME: no installed plugin, no skills link).
G="$T/no-plugin-home"; mkrepo "$G/svc"
( export HOME="$T/empty-home"; mkdir -p "$HOME"; unset SHIPLOOP_PLUGIN_ROOT CLAUDE_PLUGIN_ROOT
  bash "$HUB/scaffold.sh" --workspace-dir "$G" --pm npm --org acme --repos "svc::" --worktree-base "$G/.wt" \
    --git-init --yes >"$T/scaf-nohome.log" 2>&1 )
assert_eq "$(git -C "$G" rev-list --count HEAD 2>/dev/null)" "1" "2. the initial commit lands with no plugin resolvable from the environment"
assert_eq "$(git -C "$W" status --porcelain -- .git 2>/dev/null)" "" "2. the marker is never a tracked file"

# ── 3. full ──────────────────────────────────────────────────────────────────────────────────
F="$T/full"; mkrepo "$F/api"
scaf "$F" "api:3000:npm run dev" --profile full; assert_eq "$?" "0" "3. a full scaffold exits 0"
assert_contains "$(cat "$F/scripts/lib/workspace.sh")" 'SHIPLOOP_PROFILE="full"' "3. --profile full is written"
assert_contains "$(cat "$F/CLAUDE.md")" "This session is the advisor" "3. full gets today's seed"
assert_contains "$(cat "$F/CLAUDE.md")" '| `api/` | `acme/api` | `npm run dev` | `3000` |' "3. its repo table is filled from the workspace"
assert_eq "$(placeholders "$F/CLAUDE.md" "$F/README.md" "$F/package.json")" "" "3. no placeholder in the full seed either"
[ -f "$F/CLAUDE-APPENDIX.md" ]; assert_eq "$?" "0" "3. full gets the appendix"
[ ! -d "$F/.claude/rules" ]; assert_eq "$?" "0" "3. full gets no native rules (rules-on-touch delivers the packs)"
assert_eq "$(jq -r '.scripts | has("govern:escalations-emit") and has("govern:externalize")' "$F/package.json")" "true" \
  "3. full package.json keeps every entry point"

# ── 4. an existing workspace with no profile line stays full ────────────────────────────────
sed -i.bak '/^SHIPLOOP_PROFILE=/d' "$F/scripts/lib/workspace.sh" && rm -f "$F/scripts/lib/workspace.sh.bak"
before_claude="$(cat "$F/CLAUDE.md")"
bash "$HUB/scaffold.sh" --workspace-dir "$F" --templates "$HUB/templates" --component config-merge --yes >"$T/merge.log" 2>&1
assert_eq "$?" "0" "4. the merge tier exits 0"
[ ! -d "$F/.claude/rules" ]; assert_eq "$?" "0" "4. no native rules appear"
assert_eq "$(cat "$F/CLAUDE.md")" "$before_claude" "4. CLAUDE.md is untouched"
assert_eq "$(grep -cE '^[[:space:]]*(export[[:space:]]+)?SHIPLOOP_PROFILE=' "$F/scripts/lib/workspace.sh")" "0" "4. no profile line is appended"
assert_eq "$(jq -r '.scripts | has("govern:escalations-emit")' "$F/package.json")" "true" "4. full entry points stay"

# ── 5. wrap still works, and passes --profile through ───────────────────────────────────────
R="$T/wrapme"; mkrepo "$R"
out="$(/bin/bash "$HUB/templates/lib/wrap.sh" --workspace-dir "$R" --name wrapme --pm npm --org acme --repos "wrapme::" \
  --merge-allowlist "" --scaffold "$HUB/scaffold.sh" --profile full --confirm-live-writer --yes 2>&1)"; rc=$?
assert_eq "$rc" "0" "5. wrap.sh exits 0"
[ -d "$R/wrapme/.git" ]; assert_eq "$?" "0" "5. the repo moved into its subfolder with its .git"
assert_contains "$(cat "$R/scripts/lib/workspace.sh" 2>/dev/null)" 'SHIPLOOP_PROFILE="full"' "5. --profile full reaches scaffold.sh"

assert_done
