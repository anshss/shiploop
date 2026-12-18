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
#   7. A `<path> sha256:<hex>` entry removes the file only on those exact bytes and prunes the
#      directories it leaves empty (never .claude/skills); edited bytes are kept and named.
#   8. An `npm:<key> <command>` entry removes the script only on an exact command match; any
#      other value stays untouched and silent.
#   9. --verify writes nothing for either form; a second writer run is silent.
#  10. The real purge.txt carries the six starter-pack retirement entries verbatim.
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

# ── 7-9. sha256 and npm entries (synthetic lines on the private templates copy) ─
mkdir -p "$W/.claude/skills/zz-retired/references" "$W/.claude/commands"
printf 'shipped skill\n' > "$W/.claude/skills/zz-retired/SKILL.md"
printf 'shipped ref\n' > "$W/.claude/skills/zz-retired/references/r.md"
printf 'edited by operator\n' > "$W/.claude/commands/zz-edited.md"
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
{
  printf '.claude/skills/zz-retired/SKILL.md sha256:%s\n' "$(sha "$W/.claude/skills/zz-retired/SKILL.md")"
  printf '.claude/skills/zz-retired/references/r.md sha256:%s\n' "$(sha "$W/.claude/skills/zz-retired/references/r.md")"
  printf '.claude/commands/zz-edited.md sha256:%s\n' "$(printf 'as shipped\n' | shasum -a 256 | cut -d' ' -f1)"
  printf 'npm:zz-exact bash scripts/lib/hub-resolve.sh --run packs/zz/zz.sh\n'
  printf 'npm:zz-differs bash scripts/lib/hub-resolve.sh --run packs/zz/zz.sh\n'
} >> "$TEMPLATES/lib/purge.txt"
if command -v jq >/dev/null 2>&1; then
  tmp="$(mktemp)"
  jq '.scripts["zz-exact"]="bash scripts/lib/hub-resolve.sh --run packs/zz/zz.sh" | .scripts["zz-differs"]="bash scripts/govern/zz.sh"' "$W/package.json" > "$tmp" && mv "$tmp" "$W/package.json"
fi
pkg_before="$(cat "$W/package.json")"
( cd "$W" && bash "$SCAFFOLD" --templates "$TEMPLATES" --verify >"$ROOT/verify2.log" 2>&1 )
assert_eq "$?" "0" "9a. --verify with sha256 and npm entries succeeds"
assert_eq "$(exists "$W/.claude/skills/zz-retired/SKILL.md")" "present" "9b. --verify did not delete the sha256 file"
assert_eq "$(cat "$W/package.json")" "$pkg_before" "9c. --verify did not touch package.json"
assert_contains "$(cat "$ROOT/verify2.log")" "retired-but-present: .claude/skills/zz-retired/SKILL.md" "9d. --verify reports the sha256 form"
if command -v jq >/dev/null 2>&1; then
  assert_contains "$(cat "$ROOT/verify2.log")" "retired-but-present: npm script 'zz-exact'" "9e. --verify reports the npm form"
fi
refresh sha
assert_eq "$?" "0" "7a. writer run succeeds"
assert_eq "$(exists "$W/.claude/skills/zz-retired/SKILL.md")" "absent" "7b. file with matching sha256 removed"
assert_eq "$(exists "$W/.claude/skills/zz-retired/references/r.md")" "absent" "7c. nested file removed"
assert_eq "$(exists "$W/.claude/skills/zz-retired")" "absent" "7d. emptied directories pruned"
assert_eq "$(exists "$W/.claude/skills")" "present" "7e. .claude/skills survives the pruning"
assert_eq "$(exists "$W/.claude/commands/zz-edited.md")" "present" "7f. edited bytes are KEPT"
assert_contains "$(cat "$ROOT/sha.log")" "kept (unrecognized content): .claude/commands/zz-edited.md" "7g. and named"
if command -v jq >/dev/null 2>&1; then
  assert_eq "$(jq -r '.scripts["zz-exact"] // "gone"' "$W/package.json")" "gone" "8a. npm script with the exact command removed"
  assert_eq "$(jq -r '.scripts["zz-differs"]' "$W/package.json")" "bash scripts/govern/zz.sh" "8b. a differing command stays"
  assert_not_contains "$(cat "$ROOT/sha.log")" "zz-differs" "8c. and stays silent"
fi
refresh sha2
assert_not_contains "$(cat "$ROOT/sha2.log")" "removed .claude/skills" "9f. a second writer run removes nothing more"
assert_not_contains "$(cat "$ROOT/sha2.log")" "npm script" "9g. and says nothing about npm scripts"

# ── 10. The real manifest carries the starter-pack retirement entries ──────
real="$(cat "$HUB/templates/lib/purge.txt")"
for entry in \
  'scripts/deploy-drift.conf sha256:b99d406129b978468808fd2a438c69c0151c432d14cbc8be7dc0713511d85d56' \
  '.claude/skills/incident-response/SKILL.md sha256:bae7ae4b329dc61699e5dc01a126185289ffa2645e170525c8d5a4fa89929b2a' \
  '.claude/skills/incident-response/references/cases.md sha256:fb77bb2df7ecd9dd74fd20ae19465cbbf8e14975720ee6fc87907b57c9a6e382' \
  '.claude/commands/why-failed.md sha256:4fec2bcb5bb9f78f1625fa6a38c55f37075b457282f371d874962b04d3ec5f25' \
  'npm:deploy-drift bash scripts/lib/hub-resolve.sh --run packs/deploy-drift/deploy-drift.sh' \
  'npm:why-failed bash scripts/lib/hub-resolve.sh --run packs/why-failed/why-failed.sh'; do
  printf '%s\n' "$real" | grep -qxF "$entry"
  assert_eq "$?" "0" "10. purge.txt carries: ${entry%% *}"
done

assert_done
