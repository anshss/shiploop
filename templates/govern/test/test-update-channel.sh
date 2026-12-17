#!/usr/bin/env bash
# Regression for the update channel: VERSION + stamp + doctor staleness + scaffold --version +
# --diff-only, for a workspace that holds config and data only (the plugin serves every mechanism
# file through scripts/lib/hub-resolve.sh).
#
# Contract:
#   1. hub VERSION file readable via scaffold --version
#   2. a partial run (one component) never writes the stamp
#   3. --diff-only against a fresh scaffold → in-sync (exit 0); a full scaffold stamps = VERSION
#   4. a stale .githooks stub or bootstrap resolver → --diff-only behind (exit 3), and config-merge
#      rewrites both and stamps again
#   5. a copied mechanism file left over from a copy-era scaffold → --diff-only reports the migration
#      pending (exit 3), config-merge withholds the stamp, and the migration clears both
#   6. doctor (served through the resolver) warns when the stamp is behind the hub VERSION, and
#      reports copied mechanism files
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/VERSION" ] && [ -d "$HUB/templates" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
SCAFFOLD="$HUB/scaffold.sh"
unset CLAUDE_PLUGIN_ROOT SHIPLOOP_PLUGIN_ROOT GOVERN_WS_ROOT 2>/dev/null || true

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
stamp_of() { awk 'NF && $0 !~ /^#/ {print $1; exit}' "$1/scripts/lib/.harness-version" 2>/dev/null; }
fresh() { # <ws> [component]
  bash "$SCAFFOLD" --workspace-dir "$1" --pm npm --org testorg --repos "alpha::echo alpha" \
    --merge-allowlist "" --worktree-base "$1.wt" --component "${2:-all}" --yes >"$ROOT/scaf.log" 2>&1
}

# ── 1. hub VERSION resolvable ───────────────────────────────────────────────
v="$(bash "$SCAFFOLD" --version 2>&1)"; rc=$?
assert_eq "$rc" "0" "1. scaffold --version → exit 0"
assert_eq "$v" "$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$HUB/VERSION")" "1. --version matches VERSION file"

# ── 2. a partial run never stamps ────────────────────────────────────────────
W1="$ROOT/ws1"; mkdir -p "$W1"
fresh "$W1" workspace-sh
assert_eq "$(stamp_of "$W1")" "" "2. a workspace-sh-only run left no stamp"
bash "$SCAFFOLD" --workspace-dir "$W1" --component githooks --yes >/dev/null 2>&1
assert_eq "$(stamp_of "$W1")" "" "2. a githooks-only run left no stamp"

# ── 3. fresh scaffold: in-sync, stamped ──────────────────────────────────────
W2="$ROOT/ws2"; mkdir -p "$W2"
fresh "$W2"
assert_eq "$(stamp_of "$W2")" "$v" "3. a full scaffold stamps = hub VERSION"
out="$(bash "$SCAFFOLD" --workspace-dir "$W2" --diff-only 2>&1)"; rc=$?
assert_eq "$rc" "0" "3. --diff-only on a fresh scaffold → exit 0"
assert_contains "$out" "resolver, git hook stubs, workflows: in-sync" "3. reports the served-file probes in-sync"
assert_contains "$out" "copied mechanism files: none" "3. reports no copied mechanism files"

# ── 4. a stale stub and resolver → behind; config-merge repairs ─────────────
printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/../scripts/lib/hub-resolve.sh" --run githooks/pre-push\n' > "$W2/.githooks/pre-push"
printf '# older bootstrap\n' >> "$W2/scripts/lib/hub-resolve.sh"
printf '0.9.0\n' > "$W2/scripts/lib/.harness-version"
out="$(bash "$SCAFFOLD" --workspace-dir "$W2" --diff-only --verbose 2>&1)"; rc=$?
assert_eq "$rc" "3" "4. a stale stub and resolver → --diff-only exit 3"
assert_contains "$out" ".githooks/pre-push" "4. the stale stub is named"
assert_contains "$out" "scripts/lib/hub-resolve.sh" "4. the stale resolver is named"
bash "$SCAFFOLD" --workspace-dir "$W2" --component config-merge --yes >"$ROOT/cm.log" 2>&1
assert_eq "$?" "0" "4. config-merge exits 0"
cmp -s "$W2/scripts/lib/hub-resolve.sh" "$HUB/templates/lib/hub-resolve.sh" && r=current || r=stale
assert_eq "$r" "current" "4. config-merge refreshes the bootstrap resolver"
assert_contains "$(cat "$W2/.githooks/pre-push")" '--run githooks/pre-push "$@"' "4. config-merge rewrites the stale stub"
assert_eq "$(stamp_of "$W2")" "$v" "4. the converging config-merge stamps = hub VERSION"
bash "$SCAFFOLD" --workspace-dir "$W2" --diff-only >/dev/null 2>&1
assert_eq "$?" "0" "4. --diff-only in-sync again"

# ── 5. a copy-era leftover: migration pending, stamp withheld ───────────────
mkdir -p "$W2/scripts/govern"
cp "$HUB/templates/govern/status.sh" "$W2/scripts/govern/status.sh"
printf '0.9.0\n' > "$W2/scripts/lib/.harness-version"
out="$(bash "$SCAFFOLD" --workspace-dir "$W2" --diff-only 2>&1)"; rc=$?
assert_eq "$rc" "3" "5. a copied mechanism file → --diff-only exit 3"
assert_contains "$out" "migration pending" "5. --diff-only reports the migration pending"
bash "$SCAFFOLD" --workspace-dir "$W2" --component config-merge --yes >/dev/null 2>&1
assert_eq "$(stamp_of "$W2")" "0.9.0" "5. config-merge withholds the stamp while copies remain"

# ── 6. doctor: staleness and copied files ───────────────────────────────────
out="$(cd "$W2" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run doctor.sh 2>&1)"
assert_contains "$out" "BEHIND" "6. doctor warns BEHIND hub"
assert_contains "$out" "$v" "6. doctor shows the hub version"
assert_contains "$out" "migration pending" "6. doctor reports the copied mechanism file"
bash "$HUB/templates/migration/migrate.sh" --workspace-dir "$W2" >"$ROOT/mig.log" 2>&1
assert_eq "$?" "0" "5. the migration runs"
bash "$SCAFFOLD" --workspace-dir "$W2" --component config-merge --yes >/dev/null 2>&1
assert_eq "$(stamp_of "$W2")" "$v" "5. after the migration, config-merge stamps = hub VERSION"
out="$(cd "$W2" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run doctor.sh 2>&1)"
assert_contains "$out" "up to date" "6. doctor reports up to date once converged"
assert_contains "$out" "no copied mechanism files (migrated on" "6. doctor reads the migration record"

assert_done
