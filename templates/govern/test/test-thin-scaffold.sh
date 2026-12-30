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
#   6. --autonomy writes each rung, pr-only when left out; a rewrite of workspace.sh keeps the org and
#      rung it has; a workspace.sh with no rung line gets none from the merge tier, and reads as auto.
#   7. The "This project" text: --project-file fills the marked section once; a second run never
#      overwrites it; a seed upgrade keeps it; a seed from before the markers is still upgraded; a
#      file edited anywhere else is left alone.
#   8. A folder with its own package.json, settings.json, .gitignore, CLAUDE.md and pre-commit hook keeps all of them;
#      --no-claude-section leaves CLAUDE.md byte-identical; a hook with nowhere to move stops the run
#      before anything is written.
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

# ── 6. the autonomy rung ────────────────────────────────────────────────────────────────────
rung() { env -u GOVERN_AUTONOMY bash -c '. "$1/scripts/lib/workspace.sh"; printf "%s" "${GOVERN_AUTONOMY-unset}"' _ "$1"; }
assert_eq "$(rung "$W")" "pr-only" "6. no --autonomy: pr-only"
for r in observe pr-only auto; do
  A="$T/rung-$r"; mkrepo "$A/api"
  scaf "$A" "api::" --autonomy "$r"
  assert_eq "$(rung "$A")" "$r" "6. --autonomy $r is written"
done
scaf "$T/rung-bad" "api::" --autonomy yolo; assert_eq "$?" "1" "6. an unknown rung is refused"
A="$T/rung-auto"
bash "$HUB/scaffold.sh" --workspace-dir "$A" --component workspace-sh --repos "api::,web::" --yes >"$T/rewrite.log" 2>&1
assert_eq "$(rung "$A")|$(sed -n 's/^GITHUB_ORG="\([^"]*\)".*/\1/p' "$A/scripts/lib/workspace.sh")" "auto|acme" "6. a rewrite keeps the rung and the org"
assert_contains "$(cat "$T/rewrite.log")" 'kept GITHUB_ORG="acme"' "6. ... and says it kept the org"
bash "$HUB/scaffold.sh" --workspace-dir "$A" --component workspace-sh --repos "api::" --org "" --yes >"$T/rewrite0.log" 2>&1
assert_eq "$(sed -n 's/^GITHUB_ORG="\([^"]*\)".*/[\1]/p' "$A/scripts/lib/workspace.sh")" "[]" "6. an explicit empty --org clears it"
sed -i.bak '/^export GOVERN_AUTONOMY=/d' "$A/scripts/lib/workspace.sh" && rm -f "$A/scripts/lib/workspace.sh.bak"
bash "$HUB/scaffold.sh" --workspace-dir "$A" --component workspace-sh-merge --yes >"$T/rmerge.log" 2>&1
assert_eq "$(rung "$A")" "unset" "6. the merge tier adds no rung to a workspace.sh without one"
bash "$HUB/scaffold.sh" --workspace-dir "$A" --component workspace-sh --repos "api::" --yes >"$T/rewrite2.log" 2>&1
assert_eq "$(rung "$A")" "auto" "6. a rewrite of such a file writes auto, how it was read"
doc() { ( cd "$1" && env -u GOVERN_AUTONOMY SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run doctor.sh 2>&1 ); }
sed -i.bak 's/^GOVERN_MERGE_REPOS=.*/GOVERN_MERGE_REPOS="api"/' "$A/scripts/lib/workspace.sh" "$T/rung-observe/scripts/lib/workspace.sh"
assert_not_contains "$(doc "$A")" "so nothing auto-merges" "6. doctor: an allowlist on auto is fine"
assert_contains "$(doc "$T/rung-observe")" "GOVERN_AUTONOMY is observe, so nothing auto-merges" "6. doctor warns on an allowlist without auto"

# ── 7. the "This project" section ───────────────────────────────────────────────────────────
S='<!-- This project: start. Text between these two lines survives upgrades. -->'; E='<!-- This project: end -->'
between() { awk -v s="$S" -v e="$E" '$0 == e { f = 0 } f { print } $0 == s { f = 1 }' "$1"; }
for seed in "$HUB/templates/seed/CLAUDE.md" "$HUB/templates/seed/thin/CLAUDE.md"; do
  assert_eq "$(grep -cFx -e "$S" "$seed")$(grep -cFx -e "$E" "$seed")[$(between "$seed")]" "11[]" "7. ${seed#"$HUB"/} ships both markers, empty"
done
printf -- '- Only the owner uses this: fix forward.\n' > "$T/p1"; printf -- '- something else\n' > "$T/p2"
P="$T/proj"; mkrepo "$P/api"
scaf "$P" "api::" --project-file "$T/p1"
want=$'## This project\n\n- Only the owner uses this: fix forward.'
assert_eq "$(between "$P/CLAUDE.md")" "$want" "7. --project-file fills the section, under its heading"
scaf "$P" "api::" --project-file "$T/p2"
assert_eq "$(between "$P/CLAUDE.md")" "$want" "7. a second run never overwrites it"
# An older plugin whose seeds differ, its hashes known to today's manifest, stands in for a workspace
# seeded by an earlier release.
OLD="$T/oldhub"; mkdir -p "$OLD"; cp -R "$HUB/templates" "$OLD/templates"; NEW="$T/newhub"; cp -R "$OLD" "$NEW"
upgrade_case() { # <label> <thin|full> <with markers: 1|0>
  local ws="$T/up-$1" rel=CLAUDE.md; [ "$2" = thin ] && rel=thin/CLAUDE.md
  sed 's/^## Working rules$/## Old rules/; s/^## Never answer from assumption$/## Old rules/' "$HUB/templates/seed/$rel" > "$OLD/templates/seed/$rel"
  [ "$3" = 1 ] || { grep -vFx -e "$S" -e "$E" "$OLD/templates/seed/$rel" > "$T/nomark"; cp "$T/nomark" "$OLD/templates/seed/$rel"; }
  printf '%s  %s\n' "$(shasum -a 256 "$OLD/templates/seed/$rel" | cut -d' ' -f1)" "$rel" >> "$NEW/templates/lib/seed-hashes.txt"
  mkrepo "$ws/api"
  bash "$HUB/scaffold.sh" --workspace-dir "$ws" --templates "$OLD/templates" --org acme --repos "api::" --profile "$2" --project-file "$T/p1" --yes >"$T/up.log" 2>&1
  cp "$ws/CLAUDE.md" "$T/up-$1.before"
}
up() { bash "$HUB/scaffold.sh" --workspace-dir "$1" --templates "$NEW/templates" --component seeds --yes >"$T/up2.log" 2>&1; }
for prof in thin full; do
  upgrade_case "keep-$prof" "$prof" 1; U="$T/up-keep-$prof"
  assert_contains "$(cat "$U/CLAUDE.md")" "## Old rules" "7. $prof fixture: the older seed is installed"
  up "$U"
  assert_not_contains "$(cat "$U/CLAUDE.md")" "## Old rules" "7. $prof: an older seed is upgraded"
  assert_eq "$(between "$U/CLAUDE.md")" "$want" "7. $prof: ... and the section is carried over"
  cp "$T/up-keep-$prof.before" "$U/CLAUDE.md"; echo "- my own rule" >> "$U/CLAUDE.md"; cp "$U/CLAUDE.md" "$T/edited"
  up "$U"
  cmp -s "$U/CLAUDE.md" "$T/edited"; assert_eq "$?" "0" "7. $prof: a file edited outside the section is left alone"
  upgrade_case "pre-$prof" "$prof" 0; U="$T/up-pre-$prof"
  assert_eq "$(grep -cF "$S" "$U/CLAUDE.md")" "0" "7. $prof fixture: a seed from before the markers"
  up "$U"
  assert_not_contains "$(cat "$U/CLAUDE.md")" "## Old rules" "7. $prof: a seed from before the markers is upgraded"
  assert_eq "$(grep -cFx "$S" "$U/CLAUDE.md")" "1" "7. $prof: ... and now has the markers"
done

# ── 8. a folder that already has its own setup ──────────────────────────────────────────────
own() { # <dir>: a folder with a repo in it and a setup of its own
  mkrepo "$1/api"; mkdir -p "$1/.claude"
  printf '{ "permissions": { "allow": ["Bash(ls)"] }, "env": { "MINE": "1" }, "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "bash mine.sh" } ] }, { "hooks": [ { "type": "command", "command": "bash two.sh" } ] } ] } }\n' > "$1/.claude/settings.json"
  printf 'mine/\n' > "$1/.gitignore"
  printf '# My rules\n\n- never deploy on Friday' > "$1/CLAUDE.md"      # no trailing newline
}
cp_pkg() { # <dir>: a package.json with a life of its own, one script under a shiploop name
  printf '{ "name": "mine", "version": "3.1.0", "type": "module", "scripts": { "dev": "node my-dev.js", "deploy": "./deploy.sh", "test": "my-test" }, "dependencies": { "left-pad": "1.3.0" } }\n' > "$1/package.json"
}
K="$T/own"; own "$K"; cp_pkg "$K"; hooks_was="$(jq -c .hooks "$K/.claude/settings.json")"
scaf "$K" "api::" --project-file "$T/p1"; assert_eq "$?" "0" "8. setup over an existing setup exits 0"
assert_eq "$(jq -c .hooks "$K/.claude/settings.json")" "$hooks_was" "8. both of the owner's hooks stay"
assert_eq "$(jq -r '[.env.MINE, .permissions.allow[0], .env.BASH_MAX_TIMEOUT_MS] | join(",")' "$K/.claude/settings.json")" "1,Bash(ls),3600000" \
  "8. the owner's settings stay and the missing env is added"
assert_eq "$(head -1 "$K/.gitignore")" "mine/" "8. the owner's .gitignore line stays"
assert_eq "$(grep -cFx 'governor/agents/' "$K/.gitignore")" "1" "8. ... and the runtime lines are added"
assert_eq "$(head -3 "$K/CLAUDE.md")" $'# My rules\n\n- never deploy on Friday' "8. the owner's CLAUDE.md text stays, unbroken"
assert_contains "$(between "$K/CLAUDE.md")" "Only the owner uses this" "8. the section at its end holds the project lines"
assert_contains "$(between "$K/CLAUDE.md")" "## Working rules" "8. ... and the working rules"
assert_contains "$(between "$K/CLAUDE.md")" '| `api/` |' "8. ... and the repo table"
assert_eq "$(tail -1 "$K/CLAUDE.md")" "$E" "8. the section is the end of the file"
assert_eq "$(jq -c '[.name, .version, .type, .dependencies["left-pad"], .scripts.dev, .scripts.deploy, .scripts.test]' "$K/package.json")" \
  '["mine","3.1.0","module","1.3.0","node my-dev.js","./deploy.sh","my-test"]' "8. the owner's package.json fields and scripts survive setup with --yes"
assert_eq "$(jq -r '.scripts.doctor' "$K/package.json")" "bash scripts/lib/hub-resolve.sh --run doctor.sh" "8. ... and shiploop's missing scripts are added"
assert_contains "$(cat "$T/scaf.log")" "under these names, kept: dev." "8. ... and the one clashing name is reported, a test script is not"
kept="$(cat "$K/CLAUDE.md")"; pkg_was="$(cat "$K/package.json")"
scaf "$K" "api::" --project-file "$T/p2"
assert_eq "$(cat "$K/CLAUDE.md")" "$kept" "8. a second run adds nothing"
assert_eq "$(cat "$K/package.json")" "$pkg_was" "8. ... to package.json either"
printf '{ "name": "mine", oops\n' > "$K/package.json"; cp "$K/package.json" "$T/bad.json"
scaf "$K" "api::"; assert_eq "$?" "0" "8. an invalid package.json does not stop setup"
cmp -s "$K/package.json" "$T/bad.json"; assert_eq "$?" "0" "8. ... and is left alone"
assert_contains "$(cat "$T/scaf.log")" "package.json is not valid JSON" "8. ... and named"
cp_pkg "$K"
bash "$HUB/scaffold.sh" --workspace-dir "$K" --component package-json --yes >"$T/force.log" 2>&1
assert_eq "$(jq -r '[.scripts.dev, (.dependencies | tostring)] | join(" ")' "$K/package.json")" "bash scripts/lib/hub-resolve.sh --run dev.sh null" \
  "8. --component package-json --yes is still the forced rewrite"
# The same folder set up with no option at all: nothing of the owner's is lost by default.
K5="$T/own5"; own "$K5"; cp_pkg "$K5"
scaf "$K5" "api::"; assert_eq "$?" "0" "8. a plain setup run over an existing setup exits 0"
assert_eq "$(jq -c '[.name, .dependencies["left-pad"], .scripts.dev, .scripts.deploy]' "$K5/package.json")" \
  '["mine","1.3.0","node my-dev.js","./deploy.sh"]' "8. plain run: the owner's package.json survives"
assert_eq "$(jq -c .hooks "$K5/.claude/settings.json")" "$hooks_was" "8. plain run: the owner's settings hooks survive"
K2="$T/own2"; own "$K2"; cp "$K2/CLAUDE.md" "$T/own2.md"
scaf "$K2" "api::" --project-file "$T/p1" --no-claude-section
cmp -s "$K2/CLAUDE.md" "$T/own2.md"; assert_eq "$?" "0" "8. --no-claude-section leaves CLAUDE.md byte-identical"

K3="$T/own3"; own "$K3"; git init -q "$K3"
printf '#!/bin/sh\necho ran >> "$(git rev-parse --git-dir)/precommit-ran"\n' > "$K3/.git/hooks/pre-commit"; chmod +x "$K3/.git/hooks/pre-commit"
scaf "$K3" "api::"; assert_eq "$?" "0" "8. setup over a repo with a pre-commit hook exits 0"
assert_eq "$(git -C "$K3" config core.hooksPath)" ".githooks" "8. shiploop's hooks are active"
[ -x "$K3/.githooks/pre-commit.d/existing-pre-commit" ]; assert_eq "$?" "0" "8. the owner's pre-commit moved into the seam"
( cd "$K3" && git add .gitignore && SHIPLOOP_PLUGIN_ROOT="$HUB" git -c user.email=t@t -c user.name=t commit -qm x ) >"$T/k3.log" 2>&1
assert_eq "$(cat "$K3/.git/precommit-ran" 2>/dev/null)" "ran" "8. ... and still runs on a commit"
K4="$T/own4"; own "$K4"; git init -q "$K4"
printf '#!/bin/sh\nexit 0\n' > "$K4/.git/hooks/commit-msg"; chmod +x "$K4/.git/hooks/commit-msg"
was="$(cd "$K4" && find . -path ./.git -prune -o -path ./api -prune -o -type f -print | LC_ALL=C sort | xargs shasum)"
scaf "$K4" "api::"; assert_eq "$?" "1" "8. a hook with no seam to move into stops the run"
assert_contains "$(cat "$T/scaf.log")" ".git/hooks/commit-msg" "8. ... which names it"
assert_eq "$(cd "$K4" && find . -path ./.git -prune -o -path ./api -prune -o -type f -print | LC_ALL=C sort | xargs shasum)|$(git -C "$K4" config core.hooksPath)" "$was|" \
  "8. ... before anything is written"

assert_done
