#!/usr/bin/env bash
# Hermetic regression for the operator-run harness→template porter (sync-port.sh).
#
# Fail-closed contract under test:
#   1. no drift            → no-op (exit 0), no branch / porter / PR / merge.
#   2. drift + ported + gate passes → merge invoked (green-or-no-checks) + marker advanced.
#   3. drift + porter LEAKS a forbidden identity string → gate BLOCKS, escalation filed, NO merge.
#   4. drift + porter ESCALATES → NO merge, escalation filed.
#   5. --dry-run → prints the plan, cuts NO branch, invokes NO merge.
#   6. lock held → exits 0 without acting.
#   7. escalations are NUMERIC (### #N) so the whole lifecycle sees them.
#   8. empty-diff porter → escalation, no push/PR, templates restored to main.
#   9. uncommitted-work strand → escalation, no push/PR, templates restored.
#  10. fingerprint dedup — two runs against same drift → one entry, Last-seen bump.
#  11. GOVERN_UPSTREAM_HARNESS_REPO empty (default) → mechanism inert, exit 0.
#  12. port touches a mechanism file → hash manifest regenerated + committed in-branch.
#  13. port touches no mechanism file → no regen, no annotation.
#  14. generator unclassifiable → PR body names the manifest regen at creation.
#  15. the porter's model: with no profile it is `opus`; under a model profile it is a family model
#      (the top role's, clamped to the session's model), and an alias in GOVERN_SYNC_PORTER_MODEL
#      is refused before anything runs.
#
# Every heavy dep is stubbed via the script's env seams.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
TOOL="$(cd "$DIR/.." && pwd)/sync-port.sh"
STPL="$(cd "$DIR/.." && pwd)/sync-templates.sh"
# Porter prompt: assert.sh resolves GOVERN_PROMPTS_DIR to templates/governor
# (template layout) or <root>/governor (scaffolded workspace). The prompt lives
# beside the other worker prompts in both layouts.
PORTER_PROMPT="$GOVERN_PROMPTS_DIR/sync-porter-prompt.md"
[ -f "$PORTER_PROMPT" ] || { echo "SKIP: porter prompt missing at $PORTER_PROMPT" >&2; exit 77; }

assert_not_contains() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then
    printf 'FAIL - %s\n       [%s] unexpectedly found\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

# Build a fresh, independent sandbox (harness repo + templates repo with a bare origin, drift seeded).
mk_sandbox() {
  local s; s="$(mktemp -d "$ROOT/case.XXXXXX")"
  local H="$s/harness" T="$s/templates" TBARE="$s/templates.git"
  {
  mkdir -p "$H/scripts/govern" "$H/scripts/lib" "$H/governor" "$H/queue"
  mkdir -p "$T/templates/govern/test" "$T/templates/lib"

  # ── harness repo: fake identity + a mirrored file + marker + queue/escalations ──
  cat > "$H/scripts/lib/workspace.sh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
META_ROOT="\${META_ROOT:-$H}"
META_NAME="acmeproduct"
ROOT_PM="npm"
GITHUB_ORG="AcmeOrg"
REPOS=(alpha web)
GOVERN_MERGE_REPOS="alpha shiploop"
GOVERN_UPSTREAM_HARNESS_REPO="shiploop"
GOVERN_UPSTREAM_HARNESS_DIR="$T"
GOVERN_META_REPO_SLUG="acme/shiploop"
wsp_repo_slug() { case "\$1" in shiploop) printf '%s' "\$GOVERN_META_REPO_SLUG";; *) printf '%s/%s' "\$GITHUB_ORG" "\$1";; esac; }
wsp_repo_localdir() { case "\$1" in shiploop) printf '%s' "$T";; *) printf '%s/%s' "\$META_ROOT" "\$1";; esac; }
wsp_is_merge_repo() { local r="\$1" a; for a in \$GOVERN_MERGE_REPOS; do [ "\$r" = "\$a" ] && return 0; done; return 1; }
EOF
  printf 'echo run\n' > "$H/scripts/govern/spawn-worker.sh"
  printf '# marker placeholder\n' > "$H/scripts/govern/.templates-synced-at"
  printf '# Escalations\n\n## Open\n' > "$H/governor/escalations.md"
  printf '# tickets\n' > "$H/queue/tickets.md"
  git -C "$H" init -q; git -C "$H" config user.email t@t; git -C "$H" config user.name t
  git -C "$H" add -A; git -C "$H" commit -qm init
  local BASE; BASE="$(git -C "$H" rev-parse HEAD)"

  # ── templates repo: the counterpart + a placeholder workspace.sh + a trivial test dir ──
  printf 'echo run\n' > "$T/templates/govern/spawn-worker.sh"
  printf '#!/usr/bin/env bash\nMETA_NAME="__META_NAME__"\nGITHUB_ORG="__GITHUB_ORG__"\nREPOS=(__REPOS__)\n' > "$T/templates/lib/workspace.sh"
  printf 'echo assert\n' > "$T/templates/govern/test/assert.sh"
  # Optional stub hub tooling for the mechanism-hash regen cases: MECH_STUB=mech
  # lists the mirrored file as a mechanism file (regen branch), MECH_STUB=nomech
  # lists an unrelated one (no-regen branch). No stub = unclassifiable (the
  # annotate-in-PR-body fallback).
  case "${MECH_STUB:-}" in
    mech)
      mkdir -p "$T/tools"
      cat > "$T/scaffold.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "--list-mechanism-files" ] && printf 'govern/spawn-worker.sh\tscripts/govern/spawn-worker.sh\n'
exit 0
EOF
      cat > "$T/tools/gen-mechanism-hashes.sh" <<'EOF'
#!/usr/bin/env bash
printf 'regenerated-manifest\n'
EOF
      chmod +x "$T/scaffold.sh" "$T/tools/gen-mechanism-hashes.sh" ;;
    nomech)
      cat > "$T/scaffold.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = "--list-mechanism-files" ] && printf 'govern/some-other.sh\tscripts/govern/some-other.sh\n'
exit 0
EOF
      chmod +x "$T/scaffold.sh" ;;
  esac
  git -C "$T" init -q; git -C "$T" config user.email t@t; git -C "$T" config user.name t
  git -C "$T" add -A; git -C "$T" commit -qm "init templates"
  git init --bare -q "$TBARE"
  git -C "$T" remote add origin "$TBARE"
  git -C "$T" push -q origin HEAD:main
  git -C "$T" fetch -q origin

  # ── set the marker to BASE, then create DRIFT ──
  GOVERN_DIR="$H/scripts/govern" GOVERN_SYNC_MARKER="$H/scripts/govern/.templates-synced-at" \
    GOVERN_TEMPLATE_DIR="$T/templates/govern" \
    bash "$STPL" --mark "$BASE"
  git -C "$H" add -A; git -C "$H" commit -qm "mark base"
  printf 'echo run v2\n' >> "$H/scripts/govern/spawn-worker.sh"
  git -C "$H" add -A; git -C "$H" commit -qm "feat: improve spawn-worker mechanism"
  } >/dev/null 2>&1
  printf '%s\n' "$s"
}

tool_env() { # <sandbox>
  local s="$1" H="$s/harness" T="$s/templates"
  export GOVERN_WS_ROOT="$H"
  export GOVERN_TICKETS_FILE="$H/queue/tickets.md"
  export GOVERN_ESCALATIONS_FILE="$H/governor/escalations.md"
  export GOVERN_DIR="$H/scripts/govern"
  export GOVERN_SYNC_MARKER="$H/scripts/govern/.templates-synced-at"
  export GOVERN_TEMPLATE_DIR="$T/templates/govern"
  export GOVERN_TEMPLATE_REPO_DIR="$T"
  export GOVERN_NO_PUSH=1
  export GOVERN_SYNC_PORT_NO_MERGE=0   # merging is opt-in; the merge path is what most cases exercise
  export GOVERN_SYNC_PORTER_TIMEOUT=60
  export GOVERN_SYNC_PORTER_PROMPT="$PORTER_PROMPT"
}

mk_porter_stub() { # <path> <target-counterpart-abs>
  cat > "$1" <<EOF
#!/usr/bin/env bash
tgt="$2"
if [ "\${STUB_NO_COMMIT:-0}" != "1" ] && [ -n "\${STUB_ADD_LINE:-}" ]; then
  printf '%s\n' "\$STUB_ADD_LINE" >> "\$tgt"
  git add -A >/dev/null 2>&1
  git commit -qm "port: stub change" >/dev/null 2>&1
fi
report="{\"status\":\"\${STUB_STATUS:-ported}\",\"files\":[\"govern/spawn-worker.sh\"],\"escalation\":\"\${STUB_ESCALATION:-}\"}"
[ -n "\${GOVERN_REPORT_PATH:-}" ] && printf '%s' "\$report" > "\$GOVERN_REPORT_PATH"
printf '{"type":"result","result":%s}\n' "\$(printf '%s' "\$report" | jq -Rs .)"
EOF
  chmod +x "$1"
}

mk_gh_stub() { # <path> [record-file] (record-file optionally captures each invocation's args)
  cat > "$1" <<EOF
#!/usr/bin/env bash
[ -n "\${GH_STUB_RECORD:-}" ] && printf '%s\n' "\$*" >> "\$GH_STUB_RECORD"
[ "\$1" = "pr" ] && [ "\$2" = "create" ] && { echo "https://github.com/acme/shiploop/pull/42"; exit 0; }
exit 0
EOF
chmod +x "$1"; }

mk_merge_stub() { cat > "$1" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$2"
exit 0
EOF
chmod +x "$1"; }

# ── Case 1: no drift → no-op ────────────────────────────────────────────────────────────────────
s="$(mk_sandbox)"; ( tool_env "$s"
  bash "$STPL" --mark >/dev/null 2>&1 )
out="$( tool_env "$s"; bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "1. no-drift → exit 0"
assert_contains "$out" "in sync" "1. no-drift → 'in sync' message"
assert_not_contains "$(git -C "$s/templates" branch --list 'sync-auto-*')" "sync-auto" "1. no branch cut"

# ── Case 2: drift + ported + gate passes → merge invoked + marker advanced ───────────────────────
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
drift_sha="$(git -C "$s/harness" rev-parse HEAD)"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "2. ported + gate pass → exit 0"
assert_contains "$(cat "$mrec" 2>/dev/null)" "shiploop 42" "2. merge-pr invoked for the PR"
assert_contains "$(cat "$s/harness/scripts/govern/.templates-synced-at" 2>/dev/null)" "$drift_sha" "2. marker advanced to live HEAD"
assert_not_contains "$(cat "$s/harness/governor/escalations.md")" "sync-port —" "2. no escalation on success"

# ── Case 3: drift + porter LEAKS a forbidden identity string → gate BLOCKS, NO merge, escalation ──
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=ported STUB_ADD_LINE='echo AcmeOrg deploy target'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "1" "3. forbidden-string leak → exit 1"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "3. merge NOT invoked on leak"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "FORBIDDEN identity" "3. escalation filed with the leak reason"

# ── Case 4: drift + porter ESCALATES → NO merge, escalation filed ────────────────────────────────
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=escalated STUB_NO_COMMIT=1 STUB_ESCALATION="ambiguous whether this hunk is generic"
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "1" "4. porter escalates → exit 1"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "4. merge NOT invoked on porter escalation"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "ambiguous whether this hunk is generic" "4. escalation carries the porter reason"

# ── Case 5: --dry-run → prints plan, no branch, no merge ─────────────────────────────────────────
s="$(mk_sandbox)"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"; export GOVERN_MERGE_CMD="$merge"; bash "$TOOL" --dry-run 2>&1 )"; rc=$?
assert_eq "$rc" "0" "5. --dry-run → exit 0"
assert_contains "$out" "DRY RUN" "5. dry-run announces itself"
assert_contains "$out" "scripts/govern/spawn-worker.sh" "5. dry-run lists the drifted file"
assert_contains "$out" "would open a PR" "5. dry-run states it would open a PR"
assert_contains "$out" "acmeorg" "5. dry-run prints the forbidden identity strings"
assert_not_contains "$(git -C "$s/templates" branch --list 'sync-auto-*')" "sync-auto" "5. dry-run cuts NO branch"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "5. dry-run invokes NO merge"

# ── Case 6: lock held → exits 0 without acting ──────────────────────────────────────────────────
s="$(mk_sandbox)"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
lock="$s/held-lock"; mkdir -p "$lock"
out="$( tool_env "$s"; export GOVERN_SYNC_PORT_LOCK="$lock" GOVERN_MERGE_CMD="$merge"; bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "6. lock held → exit 0"
assert_contains "$out" "held by another run" "6. lock-held message"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "6. lock held → no merge"

# ── Case 7: escalations are NUMERIC `### #N` so the whole lifecycle sees them
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=escalated STUB_NO_COMMIT=1 STUB_ESCALATION="hunk ambiguous"
  bash "$TOOL" 2>&1 )"; rc=$?
esc="$(cat "$s/harness/governor/escalations.md")"
assert_eq "$rc" "1" "7. sync-port escalation exits 1"
assert_contains "$esc" "### #1 — sync-port:" "7. sync-port entry is NUMERIC (### #N)"
assert_contains "$esc" "**Opened:**" "7. numeric entry carries an Opened: stamp for the stale-ager"
dirty="$(git -C "$s/harness" status --porcelain -- governor/escalations.md 2>/dev/null)"
assert_eq "$dirty" "" "7. escalations.md committed same-step (no dirty tree)"

# ── Case 8: empty-diff porter → fail-closed BEFORE push/PR ────────────────────────────────
s="$(mk_sandbox)"
cat > "$s/porter-empty.sh" <<EOF
#!/usr/bin/env bash
git commit --allow-empty -qm "empty port attempt" >/dev/null 2>&1
git reset --hard origin/main >/dev/null 2>&1
report='{"status":"ported","files":["govern/spawn-worker.sh"]}'
[ -n "\${GOVERN_REPORT_PATH:-}" ] && printf '%s' "\$report" > "\$GOVERN_REPORT_PATH"
printf '{"type":"result","result":%s}\n' "\$(printf '%s' "\$report" | jq -Rs .)"
EOF
chmod +x "$s/porter-empty.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$s/porter-empty.sh" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "1" "8. empty-diff porter → exit 1"
esc="$(cat "$s/harness/governor/escalations.md")"
assert_contains "$esc" "sync-port:" "8. empty-diff → numeric sync-port escalation filed"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "8. empty-diff → merge NOT invoked"
cur_branch="$(git -C "$s/templates" rev-parse --abbrev-ref HEAD)"
assert_eq "$cur_branch" "main" "8. templates repo restored to main (no orphan branch)"

# ── Case 9: uncommitted-work strand — porter commits but leaves modification uncommitted ─────
s="$(mk_sandbox)"
cat > "$s/porter-strand.sh" <<EOF
#!/usr/bin/env bash
printf 'echo committed\n' >> templates/govern/spawn-worker.sh
git add -A >/dev/null 2>&1; git commit -qm "port change" >/dev/null 2>&1
printf 'echo stranded\n' >> templates/govern/spawn-worker.sh
report='{"status":"ported","files":["govern/spawn-worker.sh"]}'
[ -n "\${GOVERN_REPORT_PATH:-}" ] && printf '%s' "\$report" > "\$GOVERN_REPORT_PATH"
printf '{"type":"result","result":%s}\n' "\$(printf '%s' "\$report" | jq -Rs .)"
EOF
chmod +x "$s/porter-strand.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$s/porter-strand.sh" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "1" "9. uncommitted-work strand → exit 1"
esc="$(cat "$s/harness/governor/escalations.md")"
assert_contains "$esc" "UNCOMMITTED" "9. strand → escalation cites the uncommitted work"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "9. strand → merge NOT invoked"
cur_branch="$(git -C "$s/templates" rev-parse --abbrev-ref HEAD)"
assert_eq "$cur_branch" "main" "9. templates repo restored to main after strand"
dirty="$(git -C "$s/templates" status --porcelain 2>/dev/null)"
assert_eq "$dirty" "" "9. strand cleaned from templates worktree (no dirty files)"

# ── Case 10: fingerprint dedup — TWO runs against same drift produce ONE open entry ─────────
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
_scaffold_fail="$s/scaf-fail.sh"; printf '#!/usr/bin/env bash\nexit 7\n' > "$_scaffold_fail"; chmod +x "$_scaffold_fail"
run1="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="$_scaffold_fail"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "generic v2"'
  bash "$TOOL" 2>&1 )"; rc1=$?
assert_eq "$rc1" "1" "10a. first run escalates on scaffold fail"
n_entries1="$(grep -c '^### #' "$s/harness/governor/escalations.md" || true)"
assert_eq "$n_entries1" "1" "10a. exactly ONE numeric escalation after first run"
run2="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="$_scaffold_fail"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "generic v3"'
  bash "$TOOL" 2>&1 )"; rc2=$?
assert_eq "$rc2" "1" "10b. second run also escalates"
n_entries2="$(grep -c '^### #' "$s/harness/governor/escalations.md" || true)"
assert_eq "$n_entries2" "1" "10b. STILL exactly ONE entry after second run (dedup)"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "Last-seen:" "10b. dedup wrote a Last-seen line"

# ── Case 11: GOVERN_UPSTREAM_HARNESS_REPO empty → mechanism inert ────────────────────────────
s="$(mk_sandbox)"
# Strip the upstream knob from the sandbox workspace.sh.
sed -i.bak 's|^GOVERN_UPSTREAM_HARNESS_REPO=.*|GOVERN_UPSTREAM_HARNESS_REPO=""|' "$s/harness/scripts/lib/workspace.sh"
rm -f "$s/harness/scripts/lib/workspace.sh.bak"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"; export GOVERN_MERGE_CMD="$merge"; bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "11. GOVERN_UPSTREAM_HARNESS_REPO empty → exit 0 (inert)"
assert_contains "$out" "feature off" "11. states that the feature is off"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "11. inert → no merge"

# ── Case 12: mechanism file in the port → hash manifest regenerated + committed ──────────────
s="$(MECH_STUB=mech mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
ghrec="$s/gh-record.txt"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true" GH_STUB_RECORD="$ghrec"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "12. mechanism-file port → exit 0"
branch="$(git -C "$s/templates" for-each-ref --format='%(refname:short)' 'refs/heads/sync-auto-*' | sed -n '1p')"
[ -n "$branch" ] || branch="<no-branch>"
assert_contains "$(git -C "$s/templates" log --format=%s "origin/main..$branch")" \
  "regenerate mechanism-hashes" "12. regen commit present on the port branch"
assert_contains "$(git -C "$s/templates" show "$branch:templates/lib/mechanism-hashes.txt" 2>/dev/null)" \
  "regenerated-manifest" "12. mechanism-hashes.txt on the branch carries the regen"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "yes" "12. merge invoked on the green port"
assert_not_contains "$(cat "$ghrec" 2>/dev/null)" "Manifest regen required" \
  "12. in-branch regen means the PR body carries NO regen annotation"

# ── Case 13: no mechanism file in the port → no regen, no annotation ─────────────────────────
s="$(MECH_STUB=nomech mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
ghrec="$s/gh-record.txt"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true" GH_STUB_RECORD="$ghrec"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "13. no-mechanism port → exit 0"
branch="$(git -C "$s/templates" for-each-ref --format='%(refname:short)' 'refs/heads/sync-auto-*' | sed -n '1p')"
[ -n "$branch" ] || branch="<no-branch>"
n_regen="$(git -C "$s/templates" log --format=%s "origin/main..$branch" | grep -c 'regenerate mechanism-hashes' || true)"
assert_eq "$n_regen" "0" "13. no regen commit on a non-mechanism port"
assert_not_contains "$(cat "$ghrec" 2>/dev/null)" "Manifest regen required" \
  "13. no-mechanism port is unchanged (no PR-body annotation)"

# ── Case 14: generator/classification unavailable → PR body names the regen at creation ──────
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
ghrec="$s/gh-record.txt"
out="$( tool_env "$s"
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true" GH_STUB_RECORD="$ghrec"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "14. unclassifiable port → exit 0"
assert_contains "$(cat "$ghrec" 2>/dev/null)" "Manifest regen required" \
  "14. PR body names the manifest regen at creation"

# ── Case 15: the porter's --model under a profile ─────────────────────────────────────────────────
PROF15="$ROOT/profiles15"; mkdir -p "$PROF15"
cat > "$PROF15/tfam.conf" <<'CONF'
FAMILY=tfam
PICKER="tf-top[1m]|tf-mid|tf-floor[1m]"
ROLE_advisor="tf-top[1m]"
ROLE_worker="tf-floor[1m]"
TIER_ORDER="advisor worker"
CONF
run15() { # <sandbox> <profile-or-empty> <session-model> [porter-model] -> sets out15, rc15, args15
  # tool_env reads the sandbox from the global `s` (its own `local H="$s/harness"` is evaluated
  # before its local `s` is assigned), so the sandbox is assigned there.
  s="$1"; s15="$1"; shift
  local porter="$s15/porter.sh" rec="$s15/args.txt" gh="$s15/gh.sh" mrec="$s15/merge-record.txt" merge="$s15/merge.sh"
  mk_porter_stub "$s15/inner.sh" "$s15/templates/templates/govern/spawn-worker.sh"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexec bash "%s" "$@"\n' "$rec" "$s15/inner.sh" > "$porter"; chmod +x "$porter"
  mk_gh_stub "$gh"; mk_merge_stub "$merge" "$mrec"
  out15="$( tool_env "$s15"
    export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
    export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true" GOVERN_SESSION_MODEL="$2"
    export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
    if [ -n "$1" ]; then export SHIPLOOP_MODEL_PROFILE="$1" GOVERN_MODEL_PROFILE_DIR="$PROF15"; else unset SHIPLOOP_MODEL_PROFILE GOVERN_MODEL_PROFILE_DIR; fi
    if [ -n "${3:-}" ]; then export GOVERN_SYNC_PORTER_MODEL="$3"; else unset GOVERN_SYNC_PORTER_MODEL; fi
    bash "$TOOL" 2>&1 )"; rc15=$?
  args15="$(cat "$rec" 2>/dev/null)"
}
porter_model() { sed -n -E 's/.*--model ([^ ]+).*/\1/p' <<<"$args15" | sed -n '1p'; }
run15 "$(mk_sandbox)" "" "opus"
assert_eq "$(porter_model)" "opus" "15. with no profile the porter runs on opus, as before"
run15 "$(mk_sandbox)" tfam "tf-top[1m]"
assert_eq "$(porter_model)" "tf-top[1m]" "15. under a profile the porter defaults to the top role's family model"
run15 "$(mk_sandbox)" tfam "tf-mid"
assert_eq "$(porter_model)" "tf-mid" "15. ...clamped to the session's model when the session sits lower"
run15 "$(mk_sandbox)" tfam "tf-top[1m]" "tf-floor"
assert_eq "$(porter_model)" "tf-floor[1m]" "15. GOVERN_SYNC_PORTER_MODEL names a PICKER model, written as the family spells it"
run15 "$(mk_sandbox)" tfam "tf-top[1m]" "opus"
assert_eq "$rc15" "1" "15. GOVERN_SYNC_PORTER_MODEL=opus under a profile is refused"
assert_contains "$out15" "tf-top[1m] tf-mid tf-floor[1m]" "15. ...and the refusal lists the family's models"
assert_eq "$args15" "" "15. ...before the porter is spawned"

# ── Case 16: merging is opt-in. No knob, no flag → the PR opens, nothing merges, the marker holds ──
s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  unset GOVERN_SYNC_PORT_NO_MERGE
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" 2>&1 )"; rc=$?
assert_eq "$rc" "0" "16. default run → exit 0"
assert_contains "$out" "[no-merge]" "16. default run stops at the open PR"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "no" "16. default run never invokes the merge"

s="$(mk_sandbox)"
porter="$s/porter.sh"; mk_porter_stub "$porter" "$s/templates/templates/govern/spawn-worker.sh"
gh="$s/gh.sh"; mk_gh_stub "$gh"
mrec="$s/merge-record.txt"; merge="$s/merge.sh"; mk_merge_stub "$merge" "$mrec"
out="$( tool_env "$s"
  unset GOVERN_SYNC_PORT_NO_MERGE
  export GOVERN_CLAUDE_BIN="$porter" GOVERN_GH_BIN="$gh" GOVERN_MERGE_CMD="$merge"
  export GOVERN_SCAFFOLD_TEST_CMD="/usr/bin/true"
  export STUB_STATUS=ported STUB_ADD_LINE='echo "run v2 generic mechanism"'
  bash "$TOOL" --merge 2>&1 )"; rc=$?
assert_eq "$rc" "0" "16. --merge → exit 0"
assert_eq "$( [ -s "$mrec" ] && echo yes || echo no )" "yes" "16. --merge opts in to the merge"

assert_done
