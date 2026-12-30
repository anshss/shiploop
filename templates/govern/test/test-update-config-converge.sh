#!/usr/bin/env bash
# Regression for the "merge-tier" scaffold.sh components that let /shiploop:update
# converge CONFIG on an EXISTING workspace, not just the byte-comparable mechanism
# scripts (core-scripts/worktrees/govern/githooks/commands/workflows).
#
# Contract:
#   1. package-json-merge adds missing harness script keys, never overwrites an
#      operator key that collides (e.g. a pre-set "doctor").
#   2. package-json-merge is idempotent (byte-identical second run).
#   3. workspace-sh-merge appends an absent knob exactly once, and the file still
#      `source`s cleanly afterward.
#   4. workspace-sh-merge never appends identity fields (e.g. SLOT_PORT_STEP) and
#      never appends a line whose TEMPLATE form still carries a __placeholder__
#      (e.g. GOVERN_MERGE_REPOS, which is filled in only by component_workspace_sh).
#   5. seeds: a workspace seed file that is byte-identical to SOME historical
#      version recorded in templates/lib/seed-hashes.txt is upgraded losslessly.
#      Uses real git history of templates/seed/CLAUDE.md; skips gracefully if the
#      hub checkout has no usable history.
#   6. seeds: a file with ONE byte appended to a known-pristine seed is NEVER
#      touched — this is the critical safety invariant behind seed_pristine().
#   7. settings-merge writes and touches no hook entry: a copy-era entry, an operator entry and a
#      same-named entry outside the workspace all stay byte-for-byte (the migration owns copy-era
#      entries; the plugin registers shiploop's hooks).
#   8. gitignore on an existing .gitignore appends the runtime patterns it lacks (files only shiploop
#      writes), only names every other missing pattern (one may have been removed on purpose), keeps
#      the operator's lines first and in order, and a second run is byte-identical.
#   9. --diff-only exits 0 when the served-file probes are in sync even though
#      config_drift_report has real (non-byte-comparable) drift to report — config
#      drift must never flip the exit code.
#  11. a full scaffold installs no agent definition (the plugin serves them).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

# Requires a hub checkout — scaffold.sh + templates/ at ../../../.. (assert.sh
# sits in templates/govern/test/, same layout test-update-channel.sh resolves).
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/VERSION" ] && [ -d "$HUB/templates" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
SCAFFOLD="$HUB/scaffold.sh"
TEMPLATES="$HUB/templates"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed — merge-tier components need it"; exit 0; }

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

# ── 1+2. package-json-merge: add missing keys, preserve operator collision, idempotent ──
W1="$ROOT/ws1"; mkdir -p "$W1"
cat > "$W1/package.json" <<'EOF'
{
  "name": "test-ws",
  "scripts": {
    "doctor": "my-own-thing",
    "custom:thing": "echo hi"
  }
}
EOF
# --profile full: these fixtures stand for a workspace scaffolded before install profiles, which
# runs the full profile (a new workspace's thin package.json leaves the escalation keys out).
bash "$SCAFFOLD" --workspace-dir "$W1" --templates "$TEMPLATES" \
  --component package-json-merge --profile full --yes >/tmp/scaf-cfg-w1.log 2>&1
rc=$?
assert_eq "$rc" "0" "1. package-json-merge exits 0"
doctor_val="$(jq -r '.scripts.doctor' "$W1/package.json")"
assert_eq "$doctor_val" "my-own-thing" "1. operator-defined 'doctor' key survives the merge"
custom_val="$(jq -r '.scripts["custom:thing"]' "$W1/package.json")"
assert_eq "$custom_val" "echo hi" "1. unrelated operator key untouched"
dev_val="$(jq -r '.scripts.dev' "$W1/package.json")"
assert_eq "$dev_val" "bash scripts/lib/hub-resolve.sh --run dev.sh" "1. missing harness key 'dev' added"
wnew_val="$(jq -r '.scripts["worktree:new"]' "$W1/package.json")"
assert_eq "$wnew_val" "bash scripts/lib/hub-resolve.sh --run worktree/new.sh" "1. missing harness key 'worktree:new' added"
esc_val="$(jq -r '.scripts["govern:escalations-emit"]' "$W1/package.json")"
assert_eq "$esc_val" "bash scripts/lib/hub-resolve.sh --run govern/escalations-emit-pending.sh" "1. missing harness key 'govern:escalations-emit' added"
vf_val="$(jq -r '.scripts["vf"]' "$W1/package.json")"
assert_eq "$vf_val" "bash scripts/lib/hub-resolve.sh --run govern/verify-filter.sh" "1. missing harness key 'vf' added"

first_pkg="$(cat "$W1/package.json")"
bash "$SCAFFOLD" --workspace-dir "$W1" --templates "$TEMPLATES" \
  --component package-json-merge --profile full --yes >>/tmp/scaf-cfg-w1.log 2>&1
second_pkg="$(cat "$W1/package.json")"
assert_eq "$second_pkg" "$first_pkg" "2. package-json-merge second run is byte-identical (idempotent)"

# ── 3+4. workspace-sh-merge ──────────────────────────────────────────────────
W3="$ROOT/ws3"; mkdir -p "$W3"
bash "$SCAFFOLD" --workspace-dir "$W3" --templates "$TEMPLATES" \
  --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "alpha" \
  --worktree-base "$W3.wt" --component workspace-sh --yes >/tmp/scaf-cfg-w3.log 2>&1
WS_TARGET="$W3/scripts/lib/workspace.sh"
[ -f "$WS_TARGET" ] && printf 'ok   - 3. fresh workspace.sh scaffolded\n' || \
  { printf 'FAIL - 3. fresh workspace.sh missing\n'; ASSERT_FAILS=$((ASSERT_FAILS+1)); }

# Remove one genuine, non-identity knob line entirely — simulates a workspace
# scaffolded BEFORE the hub added this knob.
grep -v '^export GOVERN_VERIFY_FILTER=' "$WS_TARGET" > "$WS_TARGET.tmp" && mv "$WS_TARGET.tmp" "$WS_TARGET"
n0=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?GOVERN_VERIFY_FILTER=' "$WS_TARGET")
assert_eq "$n0" "0" "3. knob genuinely absent before merge (sanity)"

bash "$SCAFFOLD" --workspace-dir "$W3" --templates "$TEMPLATES" \
  --component workspace-sh-merge --yes >>/tmp/scaf-cfg-w3.log 2>&1
n1=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?GOVERN_VERIFY_FILTER=' "$WS_TARGET")
assert_eq "$n1" "1" "3. absent knob appended exactly once"

if bash -c "source '$WS_TARGET' && echo SOURCED_OK" 2>/tmp/scaf-cfg-source.log | grep -q SOURCED_OK; then
  printf 'ok   - 3. workspace.sh still sources cleanly after merge\n'
else
  printf 'FAIL - 3. workspace.sh failed to source after merge (see /tmp/scaf-cfg-source.log)\n'
  ASSERT_FAILS=$((ASSERT_FAILS+1))
fi

# Re-run merge — must not duplicate the knob it just appended.
bash "$SCAFFOLD" --workspace-dir "$W3" --templates "$TEMPLATES" \
  --component workspace-sh-merge --yes >>/tmp/scaf-cfg-w3.log 2>&1
n2=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?GOVERN_VERIFY_FILTER=' "$WS_TARGET")
assert_eq "$n2" "1" "3. re-running merge does not duplicate the knob"

# 4. Remove an IDENTITY field (SLOT_PORT_STEP) and the placeholder-carrying knob
# (GOVERN_MERGE_REPOS, whose TEMPLATE line still reads __GOVERN_MERGE_REPOS__) —
# neither must ever be re-appended by the knob merge, no matter how "absent" they are.
grep -v '^SLOT_PORT_STEP=' "$WS_TARGET" > "$WS_TARGET.tmp" && mv "$WS_TARGET.tmp" "$WS_TARGET"
grep -v '^GOVERN_MERGE_REPOS=' "$WS_TARGET" > "$WS_TARGET.tmp" && mv "$WS_TARGET.tmp" "$WS_TARGET"
n3=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?SLOT_PORT_STEP=' "$WS_TARGET")
n4=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?GOVERN_MERGE_REPOS=' "$WS_TARGET")
assert_eq "$n3" "0" "4. identity field SLOT_PORT_STEP removed (sanity)"
assert_eq "$n4" "0" "4. GOVERN_MERGE_REPOS removed (sanity)"

bash "$SCAFFOLD" --workspace-dir "$W3" --templates "$TEMPLATES" \
  --component workspace-sh-merge --yes >>/tmp/scaf-cfg-w3.log 2>&1
n3b=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?SLOT_PORT_STEP=' "$WS_TARGET")
n4b=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?GOVERN_MERGE_REPOS=' "$WS_TARGET")
assert_eq "$n3b" "0" "4. identity field SLOT_PORT_STEP never re-appended"
assert_eq "$n4b" "0" "4. placeholder-carrying GOVERN_MERGE_REPOS never re-appended"

# ── 5. seeds: a provably-unedited HISTORICAL seed is upgraded losslessly ────
if git -C "$HUB" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  cur_hash="$(shasum -a 256 "$TEMPLATES/seed/CLAUDE.md" | cut -d' ' -f1)"
  OLD_SEED_FILE="$ROOT/old-claude-seed.md"
  old_hash=""
  for c in $(git -C "$HUB" log --format=%H -- templates/seed/CLAUDE.md 2>/dev/null); do
    if git -C "$HUB" show "$c:templates/seed/CLAUDE.md" > "$OLD_SEED_FILE.cand" 2>/dev/null; then
      h="$(shasum -a 256 "$OLD_SEED_FILE.cand" | cut -d' ' -f1)"
      if [ "$h" != "$cur_hash" ] && grep -qE "^$h  CLAUDE\.md\$" "$TEMPLATES/lib/seed-hashes.txt"; then
        old_hash="$h"; mv "$OLD_SEED_FILE.cand" "$OLD_SEED_FILE"; break
      fi
    fi
  done
  rm -f "$OLD_SEED_FILE.cand"

  if [ -n "$old_hash" ]; then
    W5="$ROOT/ws5"; mkdir -p "$W5"
    cp "$OLD_SEED_FILE" "$W5/CLAUDE.md"
    bash "$SCAFFOLD" --workspace-dir "$W5" --templates "$TEMPLATES" \
      --component seeds --profile full --yes >/tmp/scaf-cfg-w5.log 2>&1
    # The current seed as scaffold renders it here: the workspace's name in the title, and a repo
    # table with no rows (this fixture registers no repo).
    sed -e '1s/__WORKSPACE__/ws5/' \
        -e 's/^__REPO_TABLE__$/| Folder | Remote | Dev command | Port |\
|--------|--------|-------------|------|/' "$TEMPLATES/seed/CLAUDE.md" > "$ROOT/ws5-expected.md"
    if diff -q "$W5/CLAUDE.md" "$ROOT/ws5-expected.md" >/dev/null 2>&1; then
      printf 'ok   - 5. pristine historical seed (hash %s) upgraded to current CLAUDE.md\n' "$old_hash"
    else
      printf 'FAIL - 5. pristine historical seed (hash %s) was NOT upgraded\n' "$old_hash"
      ASSERT_FAILS=$((ASSERT_FAILS+1))
    fi
  else
    printf 'SKIP - 5. no historical CLAUDE.md seed hash found in seed-hashes.txt via git log (hub history unavailable/pruned) — skipping\n'
  fi
else
  printf 'SKIP - 5. hub checkout has no usable git history — skipping\n'
fi

# ── 6. seeds: CRITICAL SAFETY — one byte appended to a pristine seed = NEVER touched ──
W6="$ROOT/ws6"; mkdir -p "$W6"
cp "$TEMPLATES/seed/CLAUDE.md" "$W6/CLAUDE.md"
printf 'X' >> "$W6/CLAUDE.md"          # one byte, no longer hashes to any manifest entry
before_edit="$(cat "$W6/CLAUDE.md")"
bash "$SCAFFOLD" --workspace-dir "$W6" --templates "$TEMPLATES" \
  --component seeds --yes >/tmp/scaf-cfg-w6.log 2>&1
after_edit="$(cat "$W6/CLAUDE.md")"
assert_eq "$after_edit" "$before_edit" "6. CRITICAL SAFETY: a seed with ONE unrecorded byte is left completely untouched by component_seeds"

# ── 7. settings-merge: no hook entry is written or touched ───────────────────
W7="$ROOT/ws7"; mkdir -p "$W7/.claude"
cat > "$W7/.claude/settings.json" <<EOF
{ "hooks": { "SessionStart": [ { "matcher": "*", "hooks": [
  { "type": "command", "command": "bash $W7/scripts/session-reconcile.sh --wrong-flag 2>/dev/null || true", "timeout": 999 },
  { "type": "command", "command": "bash /opt/other-workspace/scripts/session-reconcile.sh --custom 2>/dev/null || true", "timeout": 5 },
  { "type": "command", "command": "bash $W7/scripts/my-own-hook.sh", "timeout": 7 }
] } ] } }
EOF
hooks_before="$(jq -c '.hooks' "$W7/.claude/settings.json")"
bash "$SCAFFOLD" --workspace-dir "$W7" --templates "$TEMPLATES" \
  --component settings-merge --yes >"$ROOT/scaf-cfg-w7.log" 2>&1
assert_eq "$?" "0" "7. settings-merge exits 0"
assert_eq "$(jq -c '.hooks' "$W7/.claude/settings.json")" "$hooks_before" "7. the hook block is byte-for-byte unchanged"
assert_eq "$(jq -r '.env.BASH_MAX_TIMEOUT_MS' "$W7/.claude/settings.json")" "3600000" "7. the missing env keys are still added"

# ── 8. gitignore on an existing file: runtime lines appended, the rest of the gap named ───────
W8="$ROOT/ws8"; mkdir -p "$W8"
printf 'node_modules\nmy-own-dir/' > "$W8/.gitignore"      # no trailing newline
bash "$SCAFFOLD" --workspace-dir "$W8" --templates "$TEMPLATES" \
  --component gitignore --yes >"$ROOT/scaf-cfg-w8.log" 2>&1
g8="$(cat "$W8/.gitignore")"
own8=$'node_modules\nmy-own-dir/'
assert_eq "$(head -c "${#own8}" "$W8/.gitignore")" "$own8" "8. the operator's bytes are unchanged"
assert_eq "$(sed -n '1,2p' "$W8/.gitignore")" $'node_modules\nmy-own-dir/' "8. the operator's own lines stay first, unbroken"
for pat in 'logs/' 'governor/agents/' 'governor/reports/' '.claude/settings.local.json' '.worktrees/*' '!.worktrees/.gitkeep' \
           '.wt/' 'worktree.env' '.dispatch-packet.md' '.governor-notes.md'; do
  assert_eq "$(grep -cFx -- "$pat" "$W8/.gitignore")" "1" "8. the runtime pattern $pat is appended once"
done
assert_eq "$(grep -c 'node_modules' "$W8/.gitignore")" "1" "8. a pattern already covered (node_modules) is not repeated"
for pat in '.env' '.DS_Store' '.plans/' '/pnpm-lock.yaml'; do
  assert_eq "$(grep -cFx -- "$pat" "$W8/.gitignore")" "0" "8. $pat is not a runtime pattern, so it is not appended"
  assert_contains "$(cat "$ROOT/scaf-cfg-w8.log")" "$pat" "8. ... and the run names it"
done
bash "$SCAFFOLD" --workspace-dir "$W8" --templates "$TEMPLATES" \
  --component gitignore --yes >>"$ROOT/scaf-cfg-w8.log" 2>&1
assert_eq "$(cat "$W8/.gitignore")" "$g8" "8. second run is byte-identical (idempotent)"

# ── 9. --diff-only: config drift reported, but exit code stays 0 ────────────
W9="$ROOT/ws9"; mkdir -p "$W9"
bash "$SCAFFOLD" --workspace-dir "$W9" --templates "$TEMPLATES" \
  --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "alpha" \
  --worktree-base "$W9.wt" --yes >"$ROOT/scaf-cfg-w9.log" 2>&1
rm -f "$W9/README.md"        # config drift: README absent — not a served-file probe
out="$(bash "$SCAFFOLD" --workspace-dir "$W9" --templates "$TEMPLATES" --diff-only 2>&1)"; rc=$?
assert_eq "$rc" "0" "9. --diff-only exit 0 even though config drift exists"
assert_contains "$out" "README.md" "9. config drift report names README.md as absent"
assert_not_contains "$out" "behind (" "9. no served-file probe reports drift"

# ── 10. config_drift_report: a missing 'vf' package.json key is surfaced ────
command -v jq >/dev/null 2>&1 && {
  jq 'del(.scripts["vf"])' "$W9/package.json" > "$W9/package.json.tmp" && mv "$W9/package.json.tmp" "$W9/package.json"
  out10="$(bash "$SCAFFOLD" --workspace-dir "$W9" --templates "$TEMPLATES" --diff-only 2>&1)"; rc10=$?
  assert_eq "$rc10" "0" "10. --diff-only still exit 0 (config drift never flips the exit code)"
  assert_contains "$out10" "vf" "10. config drift report names 'vf' as a missing package.json script"
}

# ── 11. a full scaffold installs no agent definition ─────────────────────────
[ ! -e "$W9/.claude/agents" ] && printf 'ok   - 11. no .claude/agents/ in a fresh scaffold (the plugin serves the agents)\n' || \
  { printf 'FAIL - 11. a fresh scaffold installed .claude/agents/\n'; ASSERT_FAILS=$((ASSERT_FAILS+1)); }

# ── 12. an edited workflow, skill, rule copy or stub is parked before it is replaced ────────
W12="$ROOT/ws12"; mkdir -p "$W12"
bash "$SCAFFOLD" --workspace-dir "$W12" --templates "$TEMPLATES" \
  --pm npm --org testorg --repos "alpha::echo alpha" --merge-allowlist "" \
  --worktree-base "$W12.wt" --git-init --yes >"$ROOT/scaf-cfg-w12.log" 2>&1
assert_eq "$?" "0" "12. fresh scaffold exits 0"
[ ! -e "$W12/.shiploop/overrides-pending" ]; assert_eq "$?" "0" "12. a fresh scaffold parks nothing"
wf="$(cd "$TEMPLATES/workflows" && ls *.js | sed -n 1p)"
sk="$(cd "$TEMPLATES/skills" && ls | sed -n 1p)"
rl="$(cd "$TEMPLATES/rules" && ls *.md | sed -n 1p)"
printf '// MY-WORKFLOW-EDIT\n' >> "$W12/.claude/workflows/$wf"
printf 'MY-SKILL-EDIT\n' >> "$W12/.claude/skills/$sk/SKILL.md"
printf 'MY-RULE-EDIT\n' >> "$W12/.claude/rules/$rl"
printf '# MY-STUB-EDIT\n' >> "$W12/.githooks/pre-push"
bash "$SCAFFOLD" --workspace-dir "$W12" --templates "$TEMPLATES" --component config-merge --yes >>"$ROOT/scaf-cfg-w12.log" 2>&1
assert_eq "$?" "0" "12. config-merge exits 0"
P="$W12/.shiploop/overrides-pending"
for pair in "workflows/$wf|.claude/workflows/$wf|MY-WORKFLOW-EDIT" "skills/$sk/SKILL.md|.claude/skills/$sk/SKILL.md|MY-SKILL-EDIT" \
            "rules/$rl|.claude/rules/$rl|MY-RULE-EDIT" "githooks/pre-push|.githooks/pre-push|MY-STUB-EDIT"; do
  rel="${pair%%|*}"; rest="${pair#*|}"; live="${rest%%|*}"; mark="${rest#*|}"
  assert_contains "$(cat "$P/$rel" 2>/dev/null)" "$mark" "12. $live: the edited copy is parked"
  assert_contains "$(cat "$P/$rel.diff" 2>/dev/null)" "+" "12. $live: ...with its diff"
  assert_contains "$(cat "$P/$rel.diff" 2>/dev/null)" "$mark" "12. $live: ...which shows the edit"
  assert_not_contains "$(cat "$W12/$live")" "$mark" "12. $live: the plugin's copy replaces it"
done
# A different copy already parked there: neither is overwritten.
printf '// SECOND-EDIT\n' >> "$W12/.claude/workflows/$wf"
bash "$SCAFFOLD" --workspace-dir "$W12" --templates "$TEMPLATES" --component config-merge --yes >"$ROOT/scaf-cfg-w12b.log" 2>&1
assert_contains "$(cat "$W12/.claude/workflows/$wf")" "SECOND-EDIT" "12. a second edit with the parked path taken stays in place"
assert_contains "$(cat "$P/workflows/$wf")" "MY-WORKFLOW-EDIT" "12. ...and the earlier parked copy is untouched"
assert_contains "$(cat "$ROOT/scaf-cfg-w12b.log")" "already holds another copy" "12. ...and the run says so"

# ── 13. SHIPLOOP_WORKTREE_HOME sets the scaffold's default worktree base ────
W13="$ROOT/ws13"; mkdir -p "$W13"
SHIPLOOP_WORKTREE_HOME="$ROOT/trees" bash "$SCAFFOLD" --workspace-dir "$W13" --templates "$TEMPLATES" \
  --pm npm --org testorg --repos "alpha::echo alpha" --component workspace-sh --yes >"$ROOT/scaf-cfg-w13.log" 2>&1
assert_contains "$(cat "$W13/scripts/lib/workspace.sh")" "$ROOT/trees/ws13.wt" "13. the default base is <home>/<workspace>.wt"
SHIPLOOP_WORKTREE_HOME="$ROOT/trees" bash "$SCAFFOLD" --workspace-dir "$W13" --templates "$TEMPLATES" \
  --pm npm --org testorg --repos "alpha::echo alpha" --worktree-base "$ROOT/explicit" --component workspace-sh --yes >>"$ROOT/scaf-cfg-w13.log" 2>&1
assert_contains "$(cat "$W13/scripts/lib/workspace.sh")" "$ROOT/explicit" "13. an explicit --worktree-base wins"

assert_done
