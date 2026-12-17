#!/usr/bin/env bash
# Starter packs (templates/packs/<name>/): off in both profiles, each switched on by one line and
# working on a fresh sandbox install.
#
# Contract:
#   1. A fresh install (thin or full) installs no pack.
#   2. With SHIPLOOP_PACK_<NAME>=1 in workspace.sh, the merge tier installs the pack's files and its
#      npm script; a file the operator edited is never overwritten.
#   3. incident-response: the skill lands with valid frontmatter (name, description) and its cases file.
#   4. why-failed: `npm run why-failed` (through the resolver) finds the newest failed run, prints
#      the failed job and step, the FIRST error with the lines before it, and the commit's files.
#   5. deploy-drift: `npm run deploy-drift` reports a service on origin/main as in sync, one behind
#      main with the count and the missing commits (exit 1), and with nothing configured says so (exit 0).
#   6. Switched off again, a pack's unedited files and npm scripts leave; an edited file stays.
# Asserts on the hub's scaffold.sh and templates/packs, so it runs from a hub checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -d "$HUB/templates/packs" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
for _n in $(env | sed -n 's/^\(SHIPLOOP_[A-Z0-9_]*\)=.*/\1/p'); do unset "$_n"; done
unset CLAUDE_PLUGIN_ROOT GOVERN_WS_ROOT

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
gitc() { git -c user.email=t@t -c user.name=t "$@"; }

# A sandbox workspace with one repo `api` whose origin is a local bare repo.
W="$T/ws"; mkdir -p "$W"
gitc init -q --bare "$T/api.git"
mkdir -p "$W/api"; ( cd "$W/api" && gitc init -q -b main && echo one > a.txt && gitc add -A && gitc commit -qm one \
  && gitc remote add origin "$T/api.git" && gitc push -q origin main ) >/dev/null 2>&1
bash "$HUB/scaffold.sh" --workspace-dir "$W" --templates "$HUB/templates" --pm npm --org acme --repos "api::" \
  --worktree-base "$W/.wt" --git-init --yes >"$T/scaf.log" 2>&1
assert_eq "$?" "0" "fixture: the sandbox scaffolds"
merge() { bash "$HUB/scaffold.sh" --workspace-dir "$W" --templates "$HUB/templates" --component config-merge --yes >"$T/merge.log" 2>&1; }
run() { ( cd "$W" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run "$@" ); }

# ── 1. ──
[ ! -e "$W/.claude/skills/incident-response" ] && [ ! -e "$W/.claude/commands/why-failed.md" ] && [ ! -e "$W/scripts/deploy-drift.conf" ]
assert_eq "$?" "0" "1. a fresh install has no pack"
assert_eq "$(jq -r '.scripts | has("why-failed") or has("deploy-drift")' "$W/package.json")" "false" "1. ... and no pack npm script"

# ── 2./3. switch all three on ──
printf 'export SHIPLOOP_PACK_INCIDENT_RESPONSE=1\nexport SHIPLOOP_PACK_WHY_FAILED=1\nexport SHIPLOOP_PACK_DEPLOY_DRIFT=1\n' >> "$W/scripts/lib/workspace.sh"
merge; assert_eq "$?" "0" "2. the merge tier exits 0 with the packs on"
SK="$W/.claude/skills/incident-response/SKILL.md"
assert_contains "$(sed -n '1,4p' "$SK" 2>/dev/null)" "name: incident-response" "3. incident-response: the skill is installed with its name"
assert_contains "$(sed -n '1,4p' "$SK" 2>/dev/null)" "description: Use when" "3. incident-response: ... and a trigger description"
[ -f "$W/.claude/skills/incident-response/references/cases.md" ]; assert_eq "$?" "0" "3. incident-response: the cases file is installed"
[ -f "$W/.claude/commands/why-failed.md" ]; assert_eq "$?" "0" "2. why-failed: the command is installed"
[ -f "$W/scripts/deploy-drift.conf" ]; assert_eq "$?" "0" "2. deploy-drift: the example config is installed"
assert_eq "$(jq -r '.scripts["why-failed"] // ""' "$W/package.json")" "bash scripts/lib/hub-resolve.sh --run packs/why-failed/why-failed.sh" \
  "2. why-failed: its npm script runs the plugin's copy through the resolver"
echo "# my own notes" >> "$SK"; edited="$(cat "$SK")"
merge; assert_eq "$(cat "$SK")" "$edited" "2. an edited pack file is never overwritten"

# ── 4. why-failed against a stub gh ──
STUB="$T/gh"
cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "run list") echo 4242 ;;
  "run view")
    case " $* " in
      *" --log-failed "*)
        printf 'test\tRun tests\tinstalling deps\n'
        printf 'test\tRun tests\tok 1 - adds\n'
        printf 'test\tRun tests\tnot ok 2 - subtracts\n'
        printf 'test\tRun tests\t  expected 1, got 3\n'
        printf 'test\tRun tests\tProcess completed with exit code 1.\n' ;;
      *) printf '{"displayTitle":"break subtract","headSha":"%s","headBranch":"main","url":"https://x/runs/4242","conclusion":"failure","jobs":[{"name":"test","conclusion":"failure","steps":[{"name":"Run tests","conclusion":"failure"}]}]}\n' "$STUB_SHA" ;;
    esac ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$STUB"
sha="$(git -C "$W/api" rev-parse HEAD)"
o="$(cd "$W" && STUB_SHA="$sha" WHY_FAILED_GH="$STUB" SHIPLOOP_PLUGIN_ROOT="$HUB" npm run --silent why-failed 2>&1)"; rc=$?
assert_eq "$rc" "0" "4. why-failed exits 0 when it prints a cause"
assert_contains "$o" "acme/api run 4242" "4. why-failed names the repo and the run"
assert_contains "$o" "failed  test / Run tests" "4. ... the failed job and step"
assert_contains "$o" "not ok 2 - subtracts" "4. ... the first error"
assert_contains "$o" "ok 1 - adds" "4. ... with the lines before it"
assert_contains "$o" "a.txt" "4. ... and what the commit changed"

# ── 5. deploy-drift ──
o="$(run packs/deploy-drift/deploy-drift.sh 2>&1)"; rc=$?
assert_eq "$rc" "0" "5. nothing configured: exit 0"
assert_contains "$o" "no service configured" "5. nothing configured: says so"
printf 'api echo deployed %s\n' "$sha" >> "$W/scripts/deploy-drift.conf"
o="$(run packs/deploy-drift/deploy-drift.sh 2>&1)"; rc=$?
assert_eq "$rc" "0" "5. production on origin/main: exit 0"
assert_contains "$o" "production runs origin/main" "5. ... reported in sync"
( cd "$W/api" && echo two > b.txt && gitc add -A && gitc commit -qm "two: add b" && gitc push -q origin main ) >/dev/null 2>&1
o="$(run packs/deploy-drift/deploy-drift.sh 2>&1)"; rc=$?
assert_eq "$rc" "1" "5. production behind main: exit 1"
assert_contains "$o" "1 commit(s) behind origin/main" "5. ... with the count"
assert_contains "$o" "two: add b" "5. ... and the commit production lacks"
o="$(run packs/deploy-drift/deploy-drift.sh --quiet 2>&1)"; rc=$?
assert_eq "$rc" "0" "5. --quiet always exits 0"
assert_contains "$o" "not on main" "5. --quiet still prints drift"

# ── 6. switch them off ──
sed -i.bak 's/^export SHIPLOOP_PACK_WHY_FAILED=1$/export SHIPLOOP_PACK_WHY_FAILED=0/; s/^export SHIPLOOP_PACK_INCIDENT_RESPONSE=1$/export SHIPLOOP_PACK_INCIDENT_RESPONSE=0/' "$W/scripts/lib/workspace.sh"
rm -f "$W/scripts/lib/workspace.sh.bak"
merge
[ ! -e "$W/.claude/commands/why-failed.md" ]; assert_eq "$?" "0" "6. switched off: the unedited command leaves"
assert_eq "$(jq -r '.scripts | has("why-failed")' "$W/package.json")" "false" "6. switched off: its npm script leaves"
[ -f "$SK" ]; assert_eq "$?" "0" "6. switched off: an edited file stays"
[ ! -e "$W/.claude/skills/incident-response/references/cases.md" ]; assert_eq "$?" "0" "6. switched off: the unedited cases file leaves"
[ -f "$W/scripts/deploy-drift.conf" ]; assert_eq "$?" "0" "6. a pack still on keeps its files"

assert_done
