#!/usr/bin/env bash
# The one-time migration off copied mechanism files (templates/migration/migrate.sh), on a fixture
# shaped like a workspace scaffolded through 1.20.53, and the fresh-scaffold half of the same move.
#
# Contract:
#   1. --dry-run prints the full plan and writes nothing; --check exits 3 while there is work.
#   2. The real run deletes a pristine copy (bytes a shipped version), parks an edited copy in
#      .shiploop/overrides-pending/<path> where nothing serves it (the plugin's file runs), and
#      records each parked file's diff in .shiploop/migrated (first line: the hub version).
#   3. Shiploop's hook entries leave settings.json, a workspace-local entry stays, nothing is
#      registered twice, and the plugin's hooks stop deferring to the removed copies.
#   4. A `bash scripts/govern/ticket-proposal.sh` npm key runs through the resolver, a workspace-owned key is
#      untouched, and a harness key whose script the hub retired is removed.
#   5. A workspace.sh helper that matches a shipped version is stripped; an extra function and an
#      edited helper stay, and workspace.sh still sources.
#   6. .githooks become one-line stubs; a git commit runs the plugin's hook through them.
#   7. Cleanups: governor/index/, a flows.md with no flow, the old update records.
#   8. A second run is a no-op that says so and writes nothing; --check exits 0.
#   9. A fresh scaffold holds no copied mechanism file, registers no shiploop hook, and its
#      `npm run govern:status` and git commit hook run through the resolver.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
MIGRATE="$HUB/templates/migration/migrate.sh"
[ -f "$HUB/scaffold.sh" ] && [ -f "$MIGRATE" ] || { echo "SKIP: not a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required" >&2; exit 77; }
unset CLAUDE_PLUGIN_ROOT SHIPLOOP_PLUGIN_ROOT GOVERN_WS_ROOT CLAUDE_PROJECT_DIR 2>/dev/null || true
V="$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$HUB/VERSION")"

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
export TMPDIR="$ROOT/tmp"; mkdir -p "$TMPDIR"
exists() { [ -e "$1" ] && echo present || echo absent; }
tree_sum() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256); }

scaffold_ws() { # <ws>
  mkdir -p "$1/api"
  ( cd "$1/api" && git init -q && git config user.email t@t && git config user.name t \
      && echo a > a && git add a && git commit -qm init )
  bash "$HUB/scaffold.sh" --workspace-dir "$1" --pm npm --org acme --repos "api:3080:echo api" \
    --merge-allowlist "" --worktree-base "$1.wt" --git-init --yes >"$ROOT/scaffold.log" 2>&1
  git -C "$1" config user.email t@t; git -C "$1" config user.name t
}

# ── fixture: a copy-era workspace ─────────────────────────────────────────────────────────────
W="$ROOT/ws"; scaffold_ws "$W"
T="$HUB/templates"
# The pristine copy has to be a file whose current bytes are in the frozen list, since CI checks out
# without tags and cannot read an older release. When the next edit to it trips the check below,
# point the fixture at another file that is still unchanged.
h="$(shasum -a 256 "$T/govern/ticket-proposal.sh" | cut -d' ' -f1)"
grep -qF "$h  govern/ticket-proposal.sh" "$T/migration/mechanism-hashes.txt" \
  || { echo "FAIL: fixture assumption broken: govern/ticket-proposal.sh's bytes are not a frozen shipped version"; exit 1; }
mkdir -p "$W/scripts/govern/lib"
cp "$T/govern/ticket-proposal.sh" "$W/scripts/govern/ticket-proposal.sh"   # pristine
cp "$T/hooks/learnings-digest.sh" "$W/scripts/learnings-digest.sh"          # pristine
{ cat "$T/govern/lib/common.sh"; printf 'echo EDITED-COMMON-MARK >&2\n'; } > "$W/scripts/govern/lib/common.sh"   # edited
for hk in pre-commit pre-push prepare-commit-msg; do cp "$T/githooks/$hk" "$W/.githooks/$hk"; done   # pristine full hooks
printf '#!/usr/bin/env bash\necho my-guard\n' > "$W/scripts/my-guard.sh"     # workspace-owned
printf '#!/usr/bin/env bash\necho my-tool "$@"\n' > "$W/scripts/my-tool.sh"  # workspace-owned
if git -C "$HUB" cat-file -e v1.20.53:templates/.claude/commands/validated.md 2>/dev/null; then
  mkdir -p "$W/.claude/commands"
  git -C "$HUB" cat-file blob v1.20.53:templates/.claude/commands/validated.md > "$W/.claude/commands/validated.md"
  RETIRED_COPY=1
fi
jq --arg ws "$W" '.hooks = {
    SessionStart: [{matcher: "*", hooks: [
      {type: "command", command: ("bash " + $ws + "/scripts/session-snapshot.sh 2>/dev/null || true"), timeout: 10},
      {type: "command", command: ("bash " + $ws + "/scripts/learnings-digest.sh 2>/dev/null || true"), timeout: 10}]}],
    PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: ("bash " + $ws + "/scripts/my-guard.sh")}]}],
    Stop: [{matcher: "*", hooks: [{type: "command", command: ("bash " + $ws + "/scripts/ticket-sweep-reminder.sh"), timeout: 15}]}]
  }' "$W/.claude/settings.json" > "$ROOT/s.json" && mv "$ROOT/s.json" "$W/.claude/settings.json"
jq '.scripts["govern:proposal"] = "bash scripts/govern/ticket-proposal.sh"
    | .scripts["dev"] = "bash scripts/dev.sh"
    | .scripts["tail"] = "bash scripts/tail.sh"
    | .scripts["mine"] = "bash scripts/my-tool.sh --x"' "$W/package.json" > "$ROOT/p.json" && mv "$ROOT/p.json" "$W/package.json"
cat >> "$W/scripts/lib/workspace.sh" <<'EOF'

# ── Derived helpers (bash 3.2 safe — index lookups, no associative arrays) ───
# Index of <repo> in REPOS, or non-zero exit if absent.
wsp_repo_index() {
  local r="$1" i
  for i in "${!REPOS[@]}"; do [ "${REPOS[$i]}" = "$r" ] && { echo "$i"; return 0; }; done
  return 1
}

# Dev command for <repo> (empty if unknown).
wsp_repo_cmd() {
  local i
  i=$(wsp_repo_index "$1") || return 0
  echo "LOCAL-${REPO_CMDS[$i]:-}"
}

wsp_my_extra() { echo extra; }
EOF
mkdir -p "$W/governor/index" "$W/.claude/shiploop/validation"
printf 'old index\n' > "$W/governor/index/files.txt"
printf '# Flow registry\n\n## Block grammar\n- **Kind** (required)\n\n## deploy.example\n- **Kind:** correctness\n' > "$W/.claude/shiploop/validation/flows.md"
printf 'node_modules/\n' > "$W/scripts/lib/.gitignore-applied"
git -C "$W" add -A >/dev/null 2>&1; git -C "$W" commit -qm "copy-era fixture" --no-verify >/dev/null 2>&1

# ── 1. dry run writes nothing ────────────────────────────────────────────────────────────────
before="$(tree_sum "$W")"
plan="$(bash "$MIGRATE" --workspace-dir "$W" --dry-run 2>&1)"; rc=$?
assert_eq "$rc" "0" "1. --dry-run exits 0"
assert_eq "$(tree_sum "$W")" "$before" "1. --dry-run writes nothing"
assert_contains "$plan" "nothing is written" "1. the plan says it is a dry run"
assert_contains "$plan" "delete  scripts/govern/ticket-proposal.sh" "1. the plan lists the pristine copy for deletion"
assert_contains "$plan" "park    scripts/govern/lib/common.sh -> .shiploop/overrides-pending/govern/lib/common.sh" "1. the plan lists the edited copy for parking"
assert_contains "$plan" "rewrite govern:proposal: bash scripts/govern/ticket-proposal.sh  ->  bash scripts/lib/hub-resolve.sh --run govern/ticket-proposal.sh" "1. the plan lists the npm key rewrite"
assert_contains "$plan" "remove  tail: bash scripts/tail.sh" "1. the plan lists the retired npm key"
assert_contains "$plan" "strip   wsp_repo_index" "1. the plan lists the helper strip"
assert_contains "$plan" "keep    wsp_my_extra" "1. the plan lists the extra function as kept"
assert_contains "$plan" "scripts/my-guard.sh" "1. the plan lists the workspace-local hook entry as kept"
bash "$MIGRATE" --workspace-dir "$W" --check >/dev/null 2>&1
assert_eq "$?" "3" "1. --check exits 3 while there is work"

# ── 2-7. the real run ────────────────────────────────────────────────────────────────────────
out="$(bash "$MIGRATE" --workspace-dir "$W" 2>&1)"; rc=$?
assert_eq "$rc" "0" "2. the migration exits 0"
assert_eq "$(exists "$W/scripts/govern/ticket-proposal.sh")" "absent" "2. the pristine copy is deleted"
assert_eq "$(exists "$W/scripts/learnings-digest.sh")" "absent" "2. the pristine hook copy is deleted"
[ -n "${RETIRED_COPY:-}" ] && assert_eq "$(exists "$W/.claude/commands/validated.md")" "absent" "2. a pristine copy of a retired command is deleted"
assert_eq "$(exists "$W/scripts/govern/lib/common.sh")" "absent" "2. the edited copy leaves scripts/"
assert_contains "$(cat "$W/.shiploop/overrides-pending/govern/lib/common.sh" 2>/dev/null)" "EDITED-COMMON-MARK" "2. the edited copy is parked whole"
assert_eq "$(exists "$W/.shiploop/overrides/govern/lib/common.sh")" "absent" "2. nothing is promoted to overrides"
assert_eq "$(sed -n 1p "$W/.shiploop/migrated")" "$V" "2. the record's first line is the hub version"
assert_contains "$(cat "$W/.shiploop/migrated")" "### govern/lib/common.sh" "2. the record holds the parked file's diff"
assert_contains "$(cat "$W/.shiploop/migrated")" "+echo EDITED-COMMON-MARK" "2. ...showing the local edit"
st="$(cd "$W" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run govern/status.sh 2>&1)"; rc=$?
assert_eq "$rc" "0" "2. govern:status runs after the migration"
assert_not_contains "$st" "EDITED-COMMON-MARK" "2. the parked copy is not served: the plugin's common.sh runs"

S="$W/.claude/settings.json"
assert_eq "$(jq -r '[.hooks[][].hooks[].command | select(test("learnings-digest|session-snapshot|ticket-sweep-reminder"))] | length' "$S")" "0" "3. shiploop's hook entries are gone"
assert_eq "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$S")" "bash $W/scripts/my-guard.sh" "3. the workspace-local entry stays"
assert_eq "$(jq -r '.hooks | keys | join(",")' "$S")" "PreToolUse" "3. emptied events are dropped, nothing registered twice"
assert_eq "$(jq -r '.env.GOVERN_BG_WAIT_GUARD' "$S")" "1" "3. the rest of settings.json stays"
( source "$HUB/templates/lib/hub-resolve.sh"; shiploop_hook_registered "$W" hooks/learnings-digest.sh ) && r=defers || r=runs
assert_eq "$r" "runs" "3. the plugin's hook no longer defers to a removed copy"
assert_eq "$(exists "$W/scripts/my-guard.sh")" "present" "3. the local hook's script stays"

P="$W/package.json"
assert_eq "$(jq -r '.scripts["govern:proposal"]' "$P")" "bash scripts/lib/hub-resolve.sh --run govern/ticket-proposal.sh" "4. the govern:proposal key runs through the resolver"
assert_eq "$(jq -r '.scripts["mine"]' "$P")" "bash scripts/my-tool.sh --x" "4. a workspace-owned key is untouched"
assert_eq "$(jq -r '.scripts | has("tail")' "$P")" "false" "4. a retired harness key whose script is gone is removed"

WSF="$W/scripts/lib/workspace.sh"
assert_eq "$(grep -c '^wsp_repo_index()' "$WSF")" "0" "5. the shipped-version helper is stripped"
assert_eq "$(grep -c 'Derived helpers' "$WSF")" "0" "5. its shipped doc comment goes with it"
assert_eq "$(grep -c '^wsp_my_extra()' "$WSF")" "1" "5. the extra function stays"
assert_eq "$(grep -c '^wsp_repo_cmd()' "$WSF")" "1" "5. the edited helper stays"
o="$(cd "$W" && GOVERN_WS_ROOT="$W" bash -c 'source "$1/templates/lib/workspace-lib.sh" "$2"; echo "idx=$(wsp_repo_index api) cmd=$(wsp_repo_cmd api) x=$(wsp_my_extra)"' _ "$HUB" "$W" 2>&1)"
assert_eq "$o" "idx=0 cmd=LOCAL-echo api x=extra" "5. workspace.sh sources; the plugin supplies the stripped helper, the edited one still overrides"

for hk in pre-commit pre-push prepare-commit-msg; do
  assert_eq "$(sed -n 2p "$W/.githooks/$hk")" "exec bash \"\$(dirname \"\$0\")/../scripts/lib/hub-resolve.sh\" --run githooks/$hk \"\$@\"" "6. .githooks/$hk is a one-line stub"
done
echo change > "$W/f.txt"; git -C "$W" add f.txt
( cd "$W" && CLAUDECODE=1 SHIPLOOP_PLUGIN_ROOT="$HUB" git commit -qm "after migration" ) >/dev/null 2>&1
assert_contains "$(git -C "$W" log -1 --format=%B)" "Co-Authored-By:" "6. a commit runs the plugin's prepare-commit-msg through the stub"

assert_eq "$(exists "$W/governor/index")" "absent" "7. governor/index/ is removed"
assert_eq "$(exists "$W/.claude/shiploop/validation/flows.md")" "absent" "7. a flows.md registering no flow is removed"
assert_eq "$(exists "$W/scripts/lib/.gitignore-applied")" "absent" "7. the old gitignore record is removed"
assert_eq "$(exists "$W/scripts/lib/workspace.sh")" "present" "7. workspace.sh stays"

# ── 8. a second run is a no-op ───────────────────────────────────────────────────────────────
git -C "$W" add -A >/dev/null 2>&1; git -C "$W" commit -qm migrated --no-verify >/dev/null 2>&1
before="$(tree_sum "$W")"
out="$(bash "$MIGRATE" --workspace-dir "$W" 2>&1)"; rc=$?
assert_eq "$rc" "0" "8. the second run exits 0"
assert_contains "$out" "nothing to migrate" "8. the second run says there is nothing to do"
assert_contains "$out" "migrated on" "8. ...and names the earlier run"
assert_eq "$(tree_sum "$W")" "$before" "8. the second run writes nothing"
bash "$MIGRATE" --workspace-dir "$W" --check >/dev/null 2>&1
assert_eq "$?" "0" "8. --check exits 0 once migrated"

# ── 9. a fresh scaffold ──────────────────────────────────────────────────────────────────────
F="$ROOT/fresh"; scaffold_ws "$F"
extra="$(cd "$F" && find scripts .claude -type f ! -path scripts/lib/workspace.sh ! -path scripts/lib/hub-resolve.sh \
  ! -path scripts/lib/.harness-version ! -path .claude/settings.json ! -path .claude/settings.local.json ! -path '.claude/workflows/*' ! -path '.claude/skills/*' \
  ! -path '.claude/rules/shiploop-*.md' | LC_ALL=C sort | tr '\n' ' ')"
# (.claude/rules/shiploop-*.md are copies on purpose: Claude Code loads a path-scoped rule only from
# a file inside the project, never through a link to the plugin, so a thin install carries them.)
assert_eq "$extra" "" "9. a fresh scaffold holds no copied mechanism file"
assert_eq "$(jq -r '.hooks // {} | length' "$F/.claude/settings.json")" "0" "9. a fresh settings.json registers no shiploop hook"
bash "$MIGRATE" --workspace-dir "$F" --check >/dev/null 2>&1
assert_eq "$?" "0" "9. a fresh scaffold needs no migration"
assert_eq "$(jq -r '.scripts["govern:status"]' "$F/package.json")" "bash scripts/lib/hub-resolve.sh --run govern/status.sh" "9. govern:status runs through the resolver"
if command -v npm >/dev/null 2>&1; then
  ( cd "$F" && SHIPLOOP_PLUGIN_ROOT="$HUB" npm run --silent govern:status >"$ROOT/npm.out" 2>&1 ); rc=$?
  assert_eq "$rc" "0" "9. npm run govern:status succeeds through the resolver"
fi
echo change > "$F/f.txt"; git -C "$F" add f.txt
( cd "$F" && CLAUDECODE=1 SHIPLOOP_PLUGIN_ROOT="$HUB" git commit -qm "fresh commit" ) >/dev/null 2>&1
assert_contains "$(git -C "$F" log -1 --format=%B)" "Co-Authored-By:" "9. a fresh scaffold's commit hook runs through the resolver"

# ── 10. a resolver from an older release is not an edit ──────────────────────────────────────
cur="$(shasum -a 256 "$T/lib/hub-resolve.sh" | cut -d' ' -f1)"
grep -Fxq "$cur  lib/hub-resolve.sh" "$T/migration/resolver-hashes.txt"
assert_eq "$?" "0" "10. templates/lib/hub-resolve.sh is in resolver-hashes.txt; append the line: $cur  lib/hub-resolve.sh"
if old="$(git -C "$HUB" show v1.20.56:templates/lib/hub-resolve.sh 2>/dev/null)" && [ -n "$old" ]; then
  G="$ROOT/ws-resolver"; scaffold_ws "$G"
  printf '%s\n' "$old" > "$G/scripts/lib/hub-resolve.sh"
  out="$(bash "$MIGRATE" --workspace-dir "$G" --check 2>&1)"; rc=$?
  assert_eq "$rc" "0" "10. --check exits 0 for a v1.20.56 resolver"
  assert_contains "$out" "no copied mechanism files" "10. ...and says there is nothing to migrate"
  plan="$(bash "$MIGRATE" --workspace-dir "$G" --dry-run 2>&1)"
  assert_not_contains "$plan" "park " "10. a dry run parks nothing for a v1.20.56 resolver"
  printf '# local edit\n' >> "$G/scripts/lib/hub-resolve.sh"
  plan="$(bash "$MIGRATE" --workspace-dir "$G" --dry-run 2>&1)"
  assert_contains "$plan" "park    scripts/lib/hub-resolve.sh" "10. an edited resolver still parks"
fi

# ── 11. a copy that cannot be parked stays exactly as it is ──────────────────────────────────
C="$ROOT/conflict"; scaffold_ws "$C"
mkdir -p "$C/scripts/govern" "$C/.shiploop/overrides-pending/githooks" "$C/.shiploop/overrides-pending/govern"
{ cat "$T/githooks/pre-commit"; printf '# MY-CUSTOM-HOOK-LINE\n'; } > "$C/.githooks/pre-commit"
{ cat "$T/govern/status.sh"; printf '# MY-CUSTOM-SCRIPT-LINE\n'; } > "$C/scripts/govern/status.sh"
echo "an earlier parked copy" > "$C/.shiploop/overrides-pending/githooks/pre-commit"
echo "an earlier parked copy" > "$C/.shiploop/overrides-pending/govern/status.sh"
jq '.scripts["govern:status"] = "bash scripts/govern/status.sh"' "$C/package.json" > "$ROOT/c.json" && mv "$ROOT/c.json" "$C/package.json"
jq --arg ws "$C" '.hooks = {SessionStart: [{hooks: [{type: "command", command: ("bash " + $ws + "/scripts/learnings-digest.sh")}]}]}' \
  "$C/.claude/settings.json" > "$ROOT/cs.json" && mv "$ROOT/cs.json" "$C/.claude/settings.json"
plan="$(bash "$MIGRATE" --workspace-dir "$C" --dry-run 2>&1)"
assert_contains "$plan" "conflict  .githooks/pre-commit" "11. the dry run names the conflict"
assert_not_contains "$plan" "stub    .githooks/pre-commit" "11. ...and plans no stub over it"
assert_contains "$plan" "SessionStart [-]  scripts/learnings-digest.sh" "11. an empty matcher keeps the columns of the table"
bash "$MIGRATE" --workspace-dir "$C" >/dev/null 2>&1
assert_eq "$?" "0" "11. the run exits 0"
assert_contains "$(cat "$C/.githooks/pre-commit")" "MY-CUSTOM-HOOK-LINE" "11. the edited hook in conflict keeps its custom line"
assert_contains "$(cat "$C/scripts/govern/status.sh")" "MY-CUSTOM-SCRIPT-LINE" "11. the edited script in conflict stays"
assert_eq "$(jq -r '.scripts["govern:status"]' "$C/package.json")" "bash scripts/govern/status.sh" "11. ...and keeps its npm key"

assert_done
