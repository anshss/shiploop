#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
MERGE="$DIR/../merge-pr.sh"

# Hermetic config: alpha is auto-mergeable, web is human-merge (PR-only), independent of the live workspace.
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"

# Human-merge repo → refused (exit 2), regardless of CI.
set +e
out="$(GOVERN_ECHO=1 "$MERGE" web 9 2>&1)"; code=$?
set -e
assert_eq "$code" "2" "web (human-merge) merge refused with exit 2"
assert_contains "$out" "PR-only" "refusal explains human-merge repos are PR-only"

# Allowlisted repo in echo mode → prints the gh merge command, does not run it, exit 0. The gh stub
# answers the PR view (open, base main) the base check reads; nothing else is needed.
OKGH="$(mktemp -d)"
cat > "$OKGH/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"pr view"* ]]; then printf '%s' '{"number":42,"state":"OPEN","baseRefName":"main","headRefOid":"abc"}'; exit 0; fi
exit 0
EOF
chmod +x "$OKGH/gh"
set +e
out2="$(PATH="$OKGH:$PATH" GOVERN_ECHO=1 GOVERN_SKIP_CI=1 "$MERGE" alpha 42 2>&1)"; code2=$?
set -e
assert_eq "$code2" "0" "alpha merge in echo mode exits 0"
assert_contains "$out2" "gh pr merge 42" "echo mode prints the merge command"

# FAIL-CLOSED: CI state UNVERIFIABLE ('error' from await-ci) must NOT merge — exit 4 (distinct
# from red/pending's 3) so the caller parks it as ci-state-unverifiable rather than a failing check.
# Stub await-ci onto PATH by shadowing gh: an erroring `gh pr checks` (exit 1, no JSON) drives the
# real await-ci to conclude 'error'. GOVERN_CI_ERR_MAX=1/GRACE=0 keep it instant.
TMP="$(mktemp -d)"
printf '#!/usr/bin/env bash\n[[ "$*" == *"pr checks"* ]] && exit 1\nexit 0\n' > "$TMP/gh"
chmod +x "$TMP/gh"
set +e
out3="$(PATH="$TMP:$PATH" GOVERN_CI_ERR_MAX=1 GOVERN_CI_NONE_GRACE=0 GOVERN_ECHO=1 "$MERGE" alpha 43 2>&1)"; code3=$?
set -e
assert_eq "$code3" "4" "CI-unverifiable ('error') merge refused with distinct exit 4"
assert_contains "$out3" "not merging" "unverifiable CI refusal is logged"

# A RED/pending CI (checks present, one failing) → refused with exit 3 (unchanged).
cat > "$TMP/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"pr checks"* ]]; then printf '%s' '[{"bucket":"fail"}]'; exit 0; fi
exit 0
EOF
chmod +x "$TMP/gh"
set +e
out4="$(PATH="$TMP:$PATH" GOVERN_ECHO=1 "$MERGE" alpha 44 2>&1)"; code4=$?
set -e
assert_eq "$code4" "3" "red CI merge refused with exit 3"

# An ALREADY-MERGED PR → success (exit 0, logged), never a `gh pr merge` failure: a resolve re-run
# on a PR that merged on an earlier attempt must book the resolution instead of dying at the merge.
# The stub answers the state probe before anything else can run, so no CI/await-ci path is reached.
cat > "$TMP/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"pr view"* ]]; then printf '%s' '{"number":45,"state":"MERGED","mergedAt":"2026-12-01T00:00:00Z","baseRefName":"main"}'; exit 0; fi
exit 0
EOF
chmod +x "$TMP/gh"
set +e
out5="$(PATH="$TMP:$PATH" "$MERGE" alpha 45 2>&1)"; code5=$?
set -e
assert_eq "$code5" "0" "already-MERGED PR treated as success (exit 0)"
assert_contains "$out5" "already merged" "the already-merged outcome is logged, not silent"
assert_not_contains "$out5" "gh pr merge" "no merge command runs against a merged PR"

# A state probe that FAILS (gh down) degrades to "not known merged", never a faked already-merged
# success: the fail-closed gates below still own the decision, and with gh down the base check
# cannot read the PR either, so it refuses as unverifiable (exit 4) instead of merging blind.
cat > "$TMP/gh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$TMP/gh"
set +e
out6="$(PATH="$TMP:$PATH" GOVERN_SKIP_CI=1 GOVERN_ECHO=1 "$MERGE" alpha 46 2>&1)"; code6=$?
set -e
assert_not_contains "$out6" "already merged" "a failed state probe does not fake an already-merged success"
assert_eq "$code6" "4" "with gh down the PR's base is unverifiable: refused with exit 4, never merged"
assert_not_contains "$out6" "WOULD RUN" "nothing merges on an unverifiable PR"

# A squash-merged PR GitHub reports as CLOSED with a merge time reads merged too.
cat > "$TMP/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"pr view"* ]]; then printf '%s' '{"number":47,"state":"CLOSED","mergedAt":"2026-12-01T00:00:00Z","baseRefName":"main"}'; exit 0; fi
exit 0
EOF
chmod +x "$TMP/gh"
set +e
out7="$(PATH="$TMP:$PATH" "$MERGE" alpha 47 2>&1)"; code7=$?
set -e
assert_eq "$code7" "0" "a PR carrying a merge time reads merged whatever its state field says"
assert_contains "$out7" "already merged" "...and is booked as already merged"
rm -rf "$TMP" "$OKGH"

assert_done
