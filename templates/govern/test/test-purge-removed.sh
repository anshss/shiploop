#!/usr/bin/env bash
# Regression for scaffold.sh's purge pass (templates/lib/purge.txt): runtime state files nothing in
# the hub writes or reads any more. Copied mechanism files are not purge's job (the plugin serves
# them, and templates/migration/migrate.sh retires the copies).
#
# Contract:
#   1. A writer run removes a listed state file whose bytes match the copy recorded in
#      templates/migration/mechanism-hashes.txt.
#   2. A trailing-slash entry walks a DIRECTORY file by file: recorded bytes go, anything else stays.
#   3. Standalone --verify (read-only mode) WARNS and deletes nothing.
#   4. Unsafe manifest paths (absolute, or containing ..) are refused.
#   5. Purge is idempotent + silent when there is nothing to remove.
#   6. A listed file with unrecorded bytes is kept and named.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

# Requires a hub checkout — scaffold.sh + templates/ at ../../../..
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -d "$HUB/templates" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
SCAFFOLD="$HUB/scaffold.sh"

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
W="$ROOT/ws"; mkdir -p "$W"

# Private templates copy so the unsafe-path case can extend the manifest without
# touching the hub's real one.
TEMPLATES="$ROOT/templates"
cp -R "$HUB/templates" "$TEMPLATES"

scaffold_fresh() {
  bash "$SCAFFOLD" --workspace-dir "$W" --templates "$TEMPLATES" \
    --pm npm --org purge-test-org \
    --repos "alpha:3000:echo alpha,web:3001:echo web" \
    --merge-allowlist "alpha" --worktree-base "$W.wt" --yes >"$ROOT/scaffold.log" 2>&1
}

scaffold_fresh
assert_eq "$?" "0" "0. fresh scaffold succeeds"

exists() { [ -e "$1" ] && echo present || echo absent; }

# Purge deletes only bytes the hub recorded (templates/migration/mechanism-hashes.txt, keyed by
# installed path). `recorded <path>` records the fixture's current bytes in the private templates copy.
recorded() { # <installed-path-relative-to-workspace>
  printf '%s  %s\n' "$(shasum -a 256 "$W/$1" | cut -d' ' -f1)" "$1" >> "$TEMPLATES/migration/mechanism-hashes.txt"
}
refresh() { bash "$SCAFFOLD" --workspace-dir "$W" --templates "$TEMPLATES" --component seeds --yes >"$ROOT/$1.log" 2>&1; }

# ── 1 + 2. A writer run removes a listed file and walks a listed directory ─────
printf '12345\n' > "$W/governor/.run-id"
mkdir -p "$W/governor/dead-dir"
printf 'legacy\n' > "$W/governor/dead-dir/a"
printf 'mine\n' > "$W/governor/dead-dir/b"
printf 'governor/dead-dir/\n' >> "$TEMPLATES/lib/purge.txt"
recorded governor/.run-id; recorded governor/dead-dir/a

refresh purge
assert_eq "$?" "0" "1a. writer run succeeds"
purge_log="$(cat "$ROOT/purge.log")"
assert_eq "$(exists "$W/governor/.run-id")" "absent" "1b. listed state file with recorded bytes purged"
assert_contains "$purge_log" "removed governor/.run-id" "1c. purge reports each removal"
assert_eq "$(exists "$W/governor/dead-dir/a")" "absent" "2a. recorded file inside a listed directory purged"
assert_eq "$(exists "$W/governor/dead-dir/b")" "present" "2b. unrecorded file inside it stays"
assert_eq "$(exists "$W/scripts/lib/workspace.sh")" "present" "1d. operator config survives the purge"
assert_eq "$(exists "$W/scripts/lib/hub-resolve.sh")" "present" "1e. the bootstrap resolver survives the purge"
rm -rf "$W/governor/dead-dir"

# ── 3. Standalone --verify warns, never deletes ────────────────────────────
printf '12345\n' > "$W/governor/.run-id"
( cd "$W" && bash "$SCAFFOLD" --templates "$TEMPLATES" --verify >"$ROOT/verify.log" 2>&1 )
assert_eq "$?" "0" "3a. standalone --verify succeeds"
verify_log="$(cat "$ROOT/verify.log")"
assert_eq "$(exists "$W/governor/.run-id")" "present" "3b. read-only --verify did NOT delete"
assert_contains "$verify_log" "retired-but-present: governor/.run-id" "3c. --verify warns instead"
rm -f "$W/governor/.run-id"

# ── 4. Unsafe manifest paths are refused ───────────────────────────────────
OUTSIDE="$ROOT/outside-the-workspace"
printf 'do not touch\n' > "$OUTSIDE"
printf 'do not touch\n' > "$ROOT/parent-escape"
{
  printf '%s\n' "$OUTSIDE"
  printf '%s\n' "../parent-escape"
} >> "$TEMPLATES/lib/purge.txt"
refresh unsafe
assert_eq "$?" "0" "4a. writer run with an unsafe manifest still succeeds"
unsafe_log="$(cat "$ROOT/unsafe.log")"
assert_eq "$(exists "$OUTSIDE")" "present" "4b. absolute manifest path refused"
assert_eq "$(exists "$ROOT/parent-escape")" "present" "4c. parent-escaping manifest path refused"
assert_contains "$unsafe_log" "ignoring unsafe manifest path" "4d. unsafe paths are reported"

# ── 5. Nothing to purge → silent + idempotent ──────────────────────────────
refresh clean
assert_eq "$?" "0" "5a. second refresh succeeds"
assert_not_contains "$(cat "$ROOT/clean.log")" "purge: removing" "5b. purge stays silent when there is nothing to remove"

# ── 6. a listed file with unrecorded bytes is kept and named ────────────────
printf 'someone else wrote this\n' > "$W/governor/pending-waits.json"
refresh keep
assert_eq "$(exists "$W/governor/pending-waits.json")" "present" "6a. unrecorded bytes are KEPT"
assert_contains "$(cat "$ROOT/keep.log")" "kept (unrecognized content): governor/pending-waits.json" "6b. and named"

assert_done
