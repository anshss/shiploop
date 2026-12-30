#!/usr/bin/env bash
# #301: doctor is the ONE health command. It reports what the deleted config-check.sh and
# context-budgets.sh used to report:
#   1. a missing root remote surfaces as a warning (CAS + cross-driver ticket sync DISABLED);
#   2. an over-budget CLAUDE.md is a FAIL naming the budget, plus the pending compression
#      candidates and the per-section cap;
#   3. an empty required knob / a package.json script naming a missing file is a FAIL;
#   4. open escalations awaiting an operator answer are counted;
#   5. the SessionStart digest no longer prints the CLAUDE.md budget line (it lives in doctor).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

DOCTOR="$DIR/../../doctor.sh"
[[ -f "$DOCTOR" ]] || { echo "SKIP: doctor.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor" "$T/scripts/lib" "$T/scripts/govern" "$T/alpha" "$T/web"
printf 'META_NAME=doctor-health\nROOT_PM=npm\nwsp_repo_port() { :; }\n' >> "$T/scripts/lib/workspace.sh"
mkdir -p "$T/scripts/worktree/lib" && cp "$DIR/../../worktree/lib/registry.sh" "$T/scripts/worktree/lib/registry.sh"
mkdir -p "$T/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"  # registry.sh sources lock.sh
cp "$DIR/../../doctor.sh" "$T/scripts/doctor.sh"
cp "$DIR/../../lib/hub-resolve.sh" "$T/scripts/lib/hub-resolve.sh" 2>/dev/null || true
( cd "$T" && git init -q -b main && git config user.email t@t && git config user.name t \
  && git remote add origin "https://github.com/acme/none.git" \
  && printf '# Tickets\n' > queue/tickets.md && git add -A && git commit -qm init ) >/dev/null 2>&1

# ── 1. a healthy-enough fixture: required knobs resolve, root remote present ────────────────────
out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "0" "1. a fixture with knobs + a root remote passes"
assert_contains "$out" "root has a git remote" "1. the root remote status line is present"

# ── 2. a missing root remote ────────────────────────────────────────────────────────────────────
T2="$(mktemp -d)"; mk_ws_stub "$T2"
mkdir -p "$T2/queue" "$T2/governor" "$T2/scripts/lib" "$T2/scripts/govern" "$T2/alpha" "$T2/web"
printf 'META_NAME=doctor-health2\nROOT_PM=npm\nwsp_repo_port() { :; }\n' >> "$T2/scripts/lib/workspace.sh"
mkdir -p "$T2/scripts/worktree/lib" && cp "$DIR/../../worktree/lib/registry.sh" "$T2/scripts/worktree/lib/registry.sh"
mkdir -p "$T2/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T2/scripts/govern/lib/"  # registry.sh sources lock.sh
mkdir -p "$T2/scripts/govern/lib" && cp "$DIR/../lib/common.sh" "$T2/scripts/govern/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T2/scripts/govern/lib/"  # common.sh sources them
cp "$DIR/../../doctor.sh" "$T2/scripts/doctor.sh"
cp "$DIR/../../lib/hub-resolve.sh" "$T2/scripts/lib/hub-resolve.sh" 2>/dev/null || true
( cd "$T2" && git init -q -b main && git config user.email t@t && git config user.name t \
  && printf '# Tickets\n' > queue/tickets.md && git add -A && git commit -qm init ) >/dev/null 2>&1
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "0" "2. a missing remote still exits 0 (warning, not a problem)"
assert_contains "$out" "root has no remote" "2. the no-remote warning is printed"
assert_contains "$out" "DISABLED" "2. and names what is disabled (CAS + ticket sync)"

# ── 3. an over-budget CLAUDE.md is a FAIL, naming the budget and the candidates file ────────────
python3 - "$T2/CLAUDE.md" <<'PY'
import sys
secs = "\n".join("## Section %d\n\n- rule %d: filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler filler" % (i, i) for i in range(60))
open(sys.argv[1], "w").write("# Workspace rules\n\n" + secs + "\n")
PY
printf -- '- `candidate one`\n- `candidate two`\n' > "$T2/governor/claudemd-trim-proposals.md"
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "1" "3. over budget is a FAIL (exit 1)"
assert_contains "$out" "over the 14000 budget" "3. the fail names the budget"
assert_contains "$out" "compression candidate(s) pending" "3. and surfaces the pending candidates"
assert_contains "$out" "/shiploop:compress" "3. and points at the operator playbook"

# ── 4. the per-section cap is informational, never a fail ───────────────────────────────────────
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 GOVERN_LESSON_BUDGET_CHARS=100000 GOVERN_LESSON_MAX_CHARS=50 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "0" "4. an under-total-budget file with oversized sections exits 0 (informational, never a fail)"
assert_contains "$out" "section(s) exceed GOVERN_LESSON_MAX_CHARS=50" "4. the per-section cap is reported informationally"

# ── 4b. every other loaded file has its own budget: an over-budget one warns, the root rule still fails ──
cp "$DIR/../claudemd-trim.sh" "$T2/scripts/govern/claudemd-trim.sh"
printf '# alpha rules\n' > "$T2/alpha/CLAUDE.md"
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 GOVERN_LESSON_BUDGET_CHARS=100000 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_contains "$out" "loaded files within budget" "4b. nothing over budget prints the within-budget summary"
python3 -c 'print("# alpha rules\n" + "x" * 16000)' > "$T2/alpha/CLAUDE.md"
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 GOVERN_LESSON_BUDGET_CHARS=100000 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "0" "4b. an over-budget in-repo file is a warning, not a fail"
assert_contains "$out" "alpha/CLAUDE.md is 16" "4b. the warning names the file and its size"
assert_contains "$out" "over its 15000 budget (in-repo)" "4b. and the in-repo budget"
assert_not_contains "$out" "loaded files within budget" "4b. no within-budget summary while one is over"
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "1" "4b. the root file over its budget still fails"
assert_contains "$out" "over the 14000 budget" "4b. with the root budget named"
assert_contains "$out" "over its 15000 budget (in-repo)" "4b. and the sub-repo warning alongside"
printf '# alpha rules\n' > "$T2/alpha/CLAUDE.md"

# ── 5. a required knob empty is a FAIL; a package.json script naming a missing file too ─────────
T3="$(mktemp -d)"; mk_ws_stub "$T3"
mkdir -p "$T3/queue" "$T3/governor" "$T3/scripts/lib" "$T3/scripts/govern" "$T3/alpha" "$T3/web"
# strip the knobs mk_ws_stub's workspace.sh does not set and empty one deliberately
printf 'GITHUB_ORG="acme"\nROOT_PM=npm\nMETA_NAME=doctor-health3\nwsp_repo_port() { :; }\n' >> "$T3/scripts/lib/workspace.sh"
mkdir -p "$T3/scripts/worktree/lib" && cp "$DIR/../../worktree/lib/registry.sh" "$T3/scripts/worktree/lib/registry.sh"
mkdir -p "$T3/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T3/scripts/govern/lib/"  # registry.sh sources lock.sh
cp "$DIR/../../doctor.sh" "$T3/scripts/doctor.sh"
cp "$DIR/../../lib/hub-resolve.sh" "$T3/scripts/lib/hub-resolve.sh" 2>/dev/null || true
( cd "$T3" && git init -q -b main && git config user.email t@t && git config user.name t \
  && git remote add origin "https://github.com/acme/x.git" \
  && printf '# Tickets\n' > queue/tickets.md && git add -A && git commit -qm init ) >/dev/null 2>&1
jq -n '{scripts:{"doctor":"bash scripts/doctor.sh","vf":"bash scripts/govern/verify-filter.sh","govern:trim":"bash scripts/govern/claudemd-trim.sh"}}' > "$T3/package.json"
out="$( cd "$T3" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 GOVERN_LESSON_BUDGET_CHARS=100000 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "1" "5. a named-but-missing script is a FAIL"
assert_contains "$out" "does not exist on disk" "5. the fail names the missing path"

# ── 6. open escalations awaiting an answer are counted ──────────────────────────────────────────
cat > "$T2/governor/escalations.md" <<'EOF'
# Escalations

## Open

### #77 — park or proceed?

- **Opened:** 2026-12-15
- **Reason:** the ticket's premise is stale.
- **Question:** park it or proceed?
- **Options:** park; proceed
- **Answer:** _(operator)_
- **Disposition:** _(operator)_

## Resolved
EOF
out="$( cd "$T2" && GOVERN_WS_ROOT="$T2" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 GOVERN_LESSON_BUDGET_CHARS=100000 bash scripts/doctor.sh 2>&1 )"
assert_contains "$out" "1 open escalation(s) awaiting an operator answer" "6. the escalations count is reported"

# ── 6b. a workspace script naming a deleted copy is listed (information); a valid reference is not ──
T3="$(mktemp -d)"; cp -R "$T/." "$T3/"
printf '#!/usr/bin/env bash\nsource "$ROOT/scripts/govern/lib/common.sh" 2>/dev/null || exit 0\n' > "$T3/scripts/delegate-guard.sh"
printf '#!/usr/bin/env bash\nsource "$ROOT/scripts/govern/lib/lock.sh"\n' > "$T3/scripts/valid-ref.sh"
mkdir -p "$T3/alpha/scripts/govern" && : > "$T3/alpha/scripts/govern/in-repo.sh"
printf '#!/usr/bin/env bash\nbash scripts/govern/in-repo.sh\n' > "$T3/scripts/subrepo-ref.sh"
printf 'scripts/govern/ignored-entry.sh\n' > "$T3/.gitignore"
printf '#!/usr/bin/env bash\n  # see scripts/govern/commented-ref.sh\nsource "$ROOT/scripts/govern/live-ref.sh"\n' > "$T3/scripts/comment-ref.sh"
printf 'scripts/govern/data-ref.sh\n' > "$T3/scripts/relocations.txt"
( cd "$T3" && git add -A && git commit -qm refs ) >/dev/null 2>&1
out="$( cd "$T3" && GOVERN_WS_ROOT="$T3" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_contains "$out" "scripts/delegate-guard.sh:2 (scripts/govern/lib/common.sh) does not exist" "6b. the broken reference is listed with file:line"
assert_contains "$out" "shiploop_resolve" "6b. the line says how to reach plugin code"
assert_not_contains "$out" "valid-ref.sh" "6b. an existing path is not listed"
assert_not_contains "$out" "ignored-entry" "6b. a .gitignore entry is not listed"
assert_not_contains "$out" "commented-ref" "6b. a shell comment line is not listed"
assert_contains "$out" "comment-ref.sh:3 (scripts/govern/live-ref.sh)" "6b. a live source line in the same script is listed"
assert_contains "$out" "relocations.txt:1 (scripts/govern/data-ref.sh)" "6b. a data file is still listed"
assert_not_contains "$out" "subrepo-ref.sh" "6b. a path that exists only under a declared repo is not listed"
assert_not_contains "$out" "FAIL: " "6b. it is information, not a failure"
out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"
assert_not_contains "$out" "naming a deleted copy" "6b. silent when no file names a deleted copy"
rm -rf "$T3"

# ── 6c. workspace hooks: each declared hook with its event, matcher and component; each settings ──
# entry the registry does not own, as undeclared; a registry entry whose file is gone; information only.
if [[ -f "$DIR/../../lib/profile.sh" ]]; then
  cp "$DIR/../../lib/profile.sh" "$T/scripts/lib/profile.sh"
  mkdir -p "$T/scripts/hooks" "$T/.claude"
  printf '#!/usr/bin/env bash\n# event: PreToolUse\n# matcher: Agent|Task\n# component: TENANT_GATE\n# what: a gate\nexit 0\n' > "$T/scripts/hooks/gate.sh"
  printf '#!/usr/bin/env bash\n# event: UserPromptSubmit\n# what: a note\nexit 0\n' > "$T/scripts/hooks/note.sh"
  printf '#!/usr/bin/env bash\n# what: no event line\nexit 0\n' > "$T/scripts/hooks/headless.sh"
  P='bash "${CLAUDE_PROJECT_DIR}/scripts/lib/hub-resolve.sh" --hook scripts/hooks/'
  jq -n --arg g "${P}gate.sh" --arg o "${P}old.sh" --arg hand "bash $T/scripts/hand-guard.sh 2>/dev/null || true" '
    { hooks: { PreToolUse: [ { matcher: "Agent|Task", hooks: [ { type: "command", command: $g } ] },
                             { matcher: "Bash", hooks: [ { type: "command", command: $o } ] } ],
               Stop: [ { matcher: "*", hooks: [ { type: "command", command: $hand, timeout: 20 } ] } ] } }' \
    > "$T/.claude/settings.json"
  printf 'export TENANT_GATE=1\n' >> "$T/scripts/lib/workspace.sh"
  out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
  assert_eq "$rc" "0" "6c. workspace hooks never fail doctor"
  assert_contains "$out" "── workspace hooks ──" "6c. the section is printed"
  assert_contains "$out" "scripts/hooks/gate.sh: PreToolUse, matcher Agent|Task, component TENANT_GATE" "6c. a declared hook with its event, matcher and component"
  assert_contains "$out" "scripts/hooks/note.sh: UserPromptSubmit, matcher *, component -" "6c. no matcher or component prints * and -"
  assert_contains "$out" "scripts/hooks/headless.sh is not registered" "6c. a file with no event line is named"
  assert_contains "$out" "undeclared in settings.json: Stop, matcher *: bash $T/scripts/hand-guard.sh" "6c. a hand-written entry is listed as undeclared"
  assert_contains "$out" "settings.json registers scripts/hooks/old.sh on PreToolUse, which scripts/hooks/ no longer declares" "6c. a registry entry whose file is gone is named"
  assert_not_contains "$out" "undeclared in settings.json: PreToolUse, matcher Agent|Task" "6c. the declared hook's own entry is not listed as undeclared"
  assert_not_contains "$out" "TENANT_GATE is set" "6c. a hook's declared component is not an unread knob"
  rm -rf "$T/scripts/hooks" "$T/.claude/settings.json"
  out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"
  assert_not_contains "$out" "workspace hooks" "6c. silent when the workspace registers no hook"
fi

# ── 6d. hook errors: the count for seven days and the newest line, in a section of its own ──────
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '2020-01-01T00:00:00Z\thooks/old.sh\t1\tlong ago\n' > "$T/governor/hook-errors.log"
out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"
assert_contains "$out" "no hook errors in the last 7 days" "6d. an old line is not counted"
printf '%s\thooks/a.sh\t7\tfirst\n%s\thooks/b.sh\t139\t\n' "$now" "$now" >> "$T/governor/hook-errors.log"
out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"; rc=$?
assert_eq "$rc" "0" "6d. hook errors warn, never fail"
assert_contains "$out" "── hook errors ──" "6d. the section is printed"
assert_contains "$out" "2 hook error(s) in the last 7 days" "6d. the week's count"
assert_contains "$out" "newest: $now hooks/b.sh exit 139" "6d. and the newest line"
rm -f "$T/governor/hook-errors.log"
out="$( cd "$T" && GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 )"
assert_not_contains "$out" "hook errors" "6d. silent with no log"

# ── 7. the SessionStart digest no longer prints the CLAUDE.md budget line ────────────────────────
DIGEST=""
for c in "$DIR/../../hooks/learnings-digest.sh"; do
  [[ -f "$c" ]] && { DIGEST="$c"; break; }
done
[[ -n "$DIGEST" ]] || { echo "SKIP: learnings-digest.sh not present"; exit 0; }
out="$(bash "$DIGEST" "$T2/learnings.md" "$T2/CLAUDE.md" 2>&1)"
assert_not_contains "$out" "CLAUDE.md over budget" "7. the digest prints no CLAUDE.md budget line"

# ── a repo with no dependencies has nothing to install ──────────────────────────────────────────
PRE="$DIR/../../lib/preflight.sh"
if command -v node >/dev/null 2>&1 && [[ -f "$PRE" ]]; then
  source "$PRE"
  mkdir -p "$T/nodeps" "$T/deps"
  printf '{"name":"a","scripts":{"dev":"echo dev"}}\n' > "$T/nodeps/package.json"
  printf '{"name":"b","devDependencies":{"vite":"5"}}\n' > "$T/deps/package.json"
  assert_eq "$(preflight_missing_deps "$T/nodeps")" "" "no declared dependency: absent node_modules is not reported"
  assert_eq "$(preflight_missing_deps "$T/deps")" "__NO_NODE_MODULES__" "a declared dependency with no node_modules is reported"
fi

assert_done
