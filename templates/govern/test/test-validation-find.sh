#!/usr/bin/env bash
# validation-find.sh: find validation records worth reusing and mark each current or stale.
# Proves, in a fixture workspace with a real "alpha" sub-repo:
#   1. tier 1 (path match): a structured record whose paths overlap the argument prints once per
#      matching argument-pair and is `current` while no commit after its sha touches its paths;
#   2. a commit after the sha that touches a covered path makes it `stale`, naming the count, the
#      sha, the repo and the newest commit; a commit touching an uncovered path does not;
#   3. a sha the sub-repo does not know is `unverified`, never `current`;
#   4. an overlap is a prefix either way (argument below the record's dir, and above its file);
#   5. a record with no structured block lists as `unstructured (read to judge)` when its body
#      mentions the path, and not at all when it does not;
#   6. tier 2 (related): a word that appears in a title and in no path lists the file plus its
#      title, never marked current or stale, capped at 20 with a count;
#   7. --brief prints `<file> (<state>)` lines only;
#   8. no records, and no arguments: exit 0 prints nothing; exit 2 is the no-argument usage.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
VF="$DIR/../validation-find.sh"
VR="$DIR/../validation-record.sh"
command -v git >/dev/null 2>&1 || { echo "SKIP: git unavailable"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/queue" "$T/governor"
mk_ws_stub "$T"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )
mkdir -p "$T/alpha/deploy" "$T/alpha/other"
( cd "$T/alpha" && git init -q && git config user.email t@t && git config user.name t \
  && printf 'a\n' > deploy/a.sh && printf 'o\n' > other/o.sh \
  && git add -A && git commit -qm base && git tag base )
BASE="$(git -C "$T/alpha" rev-parse --short=7 base)"
VD="$T/.claude/shiploop/validation"

record() { # <ticket> <title> [validation-record.sh flags...]
  local n="$1" t="$2"; shift 2
  GOVERN_VALIDATION_RECORD=1 bash "$VR" --ticket "$n" --title "$t" --evidence "ran it, PASS" --source "test" --gating self "$@" >/dev/null
}
run_vf() { ( cd "$T" && bash "$VF" "$@" ) 2>/dev/null; }

# ── fixture records ────────────────────────────────────────────────────────────────────────────
record 40 "VALIDATION: restore round-trips" --sha "alpha=$BASE" --env prod --paths "alpha/deploy/a.sh" \
  --proved "deploy 3045 restore byte-identical"
record 41 "VALIDATION: GPU burn holds" --sha "alpha=0000000" --paths "alpha/other" --proved "80% util"
record 42 "VALIDATION: unrelated thing" --sha "alpha=$BASE" --paths "alpha/nowhere/x" --proved "nothing"
printf '# Ticket #12 - VALIDATION: restore on api - VALIDATION RESULT\n\nlegacy prose that mentions alpha/deploy/a.sh by hand\n' > "$VD/ticket-12-restore-on-api.md"
printf '# Ticket #13 - VALIDATION: silent legacy - VALIDATION RESULT\n\nno path here at all\n' > "$VD/ticket-13-silent-legacy.md"

# ── 1. current ─────────────────────────────────────────────────────────────────────────────────
out="$(run_vf alpha/deploy/a.sh)"
assert_contains "$out" "path match (2)" "1. two records cover alpha/deploy/a.sh (structured and unstructured)"
assert_contains "$out" "ticket-40-validation-restore-round-trips.md  current  env=prod" "1. a record whose paths no later commit touched is current"
assert_contains "$out" "proved: deploy 3045 restore byte-identical" "1. the line carries what was proved"
assert_contains "$out" "date=$(date +%F)" "1. the line carries the record's date"
assert_not_contains "$out" "ticket-42-" "1. a record covering other paths does not list"
assert_not_contains "$out" "ticket-13-" "5. a legacy record that does not mention the path does not list"
assert_not_contains "$out" "related" "1. a path-only argument prints no related tier"

# ── 2. stale: only a commit on a covered path counts ────────────────────────────────────────────
( cd "$T/alpha" && printf 'o2\n' >> other/o.sh && git commit -qam "touch other" )
assert_contains "$(run_vf alpha/deploy/a.sh)" "ticket-40-validation-restore-round-trips.md  current" \
  "2. a commit outside the covered paths leaves the record current"
( cd "$T/alpha" && printf 'a2\n' >> deploy/a.sh && git commit -qam "bump retries" \
  && printf 'a3\n' >> deploy/a.sh && git commit -qam "bump again" )
NEWEST="$(git -C "$T/alpha" rev-parse --short=7 HEAD) bump again"
out="$(run_vf alpha/deploy/a.sh)"
assert_contains "$out" "ticket-40-validation-restore-round-trips.md  stale: 2 commits since $BASE in alpha, newest " "2. two covered commits make it stale, naming count, sha and repo"
assert_not_contains "$out" "ticket-40-validation-restore-round-trips.md  current" "2. a stale record is never also called current"
assert_contains "$out" "newest $NEWEST" "2. the newest commit since is named with its subject"
assert_contains "$out" "env=prod" "2. a stale record still carries its env and proved line"

# ── 3. unverified ──────────────────────────────────────────────────────────────────────────────
out="$(run_vf alpha/other)"
assert_contains "$out" "ticket-41-validation-gpu-burn-holds.md  unverified: alpha sha 0000000 not found" \
  "3. a sha the sub-repo does not know is unverified"
assert_not_contains "$out" "ticket-41-validation-gpu-burn-holds.md  current" "3. ...never current"

# ── 4. prefix match either way ─────────────────────────────────────────────────────────────────
assert_contains "$(run_vf alpha)" "ticket-40-validation-restore-round-trips.md  " "4. an argument above the record's file overlaps"
assert_contains "$(run_vf alpha/deploy/a.sh/nested/deeper)" "ticket-40-validation-restore-round-trips.md  " "4. an argument below the record's file overlaps"
assert_contains "$(run_vf gamma/x)" "path match (0)" "4. a path sharing no prefix with any record matches nothing"
assert_contains "$(run_vf beta/deploy/a.sh)" "path match (0)" "4. a same-named path under another repo dir is no overlap"

# ── 5. unstructured ─────────────────────────────────────────────────────────────────────────────
assert_contains "$(run_vf alpha/deploy/a.sh)" "ticket-12-restore-on-api.md  unstructured (read to judge)" \
  "5. a record without the block that mentions the path lists as unstructured"

# ── 6. tier 2: a title word that appears in no path ────────────────────────────────────────────
out="$(run_vf burn)"
assert_contains "$out" "related (name match): burn" "6. a word argument opens the related tier"
assert_contains "$out" "ticket-41-validation-gpu-burn-holds.md  Ticket #41 - VALIDATION: GPU burn holds" \
  "6. the match lists the file and its title"
assert_not_contains "$out" "current" "6. a related record is never marked current"
assert_not_contains "$out" "stale" "6. ...nor stale"
assert_contains "$out" "related: 1 shown of 1" "6. the count line"
out="$(run_vf zzzznope)"
assert_contains "$out" "related (name match): zzzznope"$'\n'"none" "6. a word matching nothing says none"
assert_contains "$(run_vf restore api)" "related (name match): restore" "6. several words each get their own block"
assert_contains "$(run_vf restore api)" "related (name match): api" "6. ...in argument order"
# whole word: a substring inside a word must not hit.
assert_contains "$(run_vf holdsx)" $'none' "6. a word is matched whole: a substring inside a word does not hit"
# cap at 20
for i in $(seq 100 130); do printf '# Ticket #%s - VALIDATION: cappy thing %s\n\nbody\n' "$i" "$i" > "$VD/ticket-$i-cappy-$i.md"; done
out="$(run_vf cappy)"
assert_eq "$(printf '%s\n' "$out" | grep -c 'ticket-1[0-9][0-9]-cappy-')" "20" "6. at most 20 related lines print"
assert_contains "$out" "related: 20 shown of 31" "6. the count says how many were cut"
rm -f "$VD"/ticket-1[0-9][0-9]-cappy-*.md

# a path argument runs both tiers
out="$(run_vf alpha/deploy/a.sh deploy)"
assert_contains "$out" "path match (" "6. a mixed argument set still runs tier 1"
assert_contains "$out" "related (name match): deploy" "6. ...and tier 2 for the word"

# ── 7. --brief ─────────────────────────────────────────────────────────────────────────────────
out="$(run_vf --brief alpha/deploy/a.sh)"
assert_eq "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "2" "7. --brief prints one line per matched record"
assert_contains "$out" ".claude/shiploop/validation/ticket-40-validation-restore-round-trips.md (stale: 2 commits since $BASE in alpha, newest " \
  "7. structured records print as <file> (<state>)"
assert_contains "$out" ".claude/shiploop/validation/ticket-12-restore-on-api.md (unstructured, read to judge)" \
  "7. an unstructured record says so in the brief"
assert_not_contains "$out" "path match" "7. --brief prints no tier header"
assert_not_contains "$out" "related" "7. --brief runs tier 1 only"
assert_eq "$(run_vf --brief alpha/nowhere/at/all)" "" "7. --brief with nothing matching prints nothing"

# ── 8. empty and no-arg ────────────────────────────────────────────────────────────────────────
assert_eq "$(run_vf alpha/nothing/whatsoever)" "path match (0)" "8. a path no record covers still labels the empty tier"
rm -rf "$VD"
assert_eq "$(run_vf alpha/deploy/a.sh)" "" "8. no records dir prints nothing"
run_vf >/dev/null; assert_eq "$?" "2" "8. no arguments exits 2 with the usage"
( cd "$T" && bash "$VF" --bogus >/dev/null 2>&1 ); assert_eq "$?" "1" "8. an unknown flag refuses"


# ── a sha that is not behind HEAD proves nothing about HEAD ────────────────────────────────────
( cd "$T/alpha" && git checkout -q -b side base && printf 's\n' > deploy/side.sh && git add -A && git commit -qm side && git tag side && git checkout -q - )
SIDE="$(git -C "$T/alpha" rev-parse --short=7 side)"
record 50 "VALIDATION: side branch" --sha "alpha=$SIDE" --paths "alpha/sidepath" --proved "side only"
out="$(run_vf alpha/sidepath)"
assert_contains "$out" "ticket-50-validation-side-branch.md  unverified: alpha sha $SIDE is not an ancestor of HEAD" "a commit that is not an ancestor of HEAD is unverified"
assert_not_contains "$out" "ticket-50-validation-side-branch.md  current" "...never current"

# ── a paths entry naming only the repo covers the whole repo ───────────────────────────────────
WHOLE="$(git -C "$T/alpha" rev-parse --short=7 HEAD)"
record 51 "VALIDATION: whole repo" --sha "alpha=$WHOLE" --paths "alpha" --proved "all of it"
( cd "$T/alpha" && printf 'o3\n' >> other/o.sh && git commit -qam "touch anything" )
assert_contains "$(run_vf alpha/deploy/a.sh)" "ticket-51-validation-whole-repo.md  stale: 1 commits since $WHOLE in alpha" "paths: <repo> goes stale on any commit in that repo"

assert_done
