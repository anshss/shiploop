#!/usr/bin/env bash
# validation-record.sh: the standalone validation-evidence sink writer (a generalized version of the
# same idea). Proves:
#   1. writes .claude/shiploop/validation/ticket-<N>-<slug>.md, with the PR(s) and evidence in it.
#   2. the slug rule EXACTLY matches land-resolution.sh's promotion (lowercase,
#      non-alphanumerics -> '-', collapse + trim, cap 60 chars, "validation" fallback).
#   3. NEVER clobbers an existing file: a second call with different evidence leaves it untouched,
#      but still prints the (unchanged) path.
#   4. honours the kill switch: GOVERN_VALIDATION_RECORD=0 is a silent no-op (nothing written,
#      nothing printed, exit 0).
#   5. --evidence-file reads evidence from a file; --print-path-only never writes.
#   6. required-argument validation: missing --ticket/--title/--evidence all refuse (non-zero exit).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
VR="$DIR/../validation-record.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"
mkdir -p "$T/queue" "$T/governor" "$T/logs/govern" 2>/dev/null || true

mk_ws_stub "$T"
export # keep tickets.md at the sandbox root (govern::meta_root needs a
                                  # real dir + a git toplevel to resolve against; mirrors
                                  # test-validation-promote.sh's fixture exactly)
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

# ── 1. fresh write ──────────────────────────────────────────────────────────────────────────────
out="$(bash "$VR" --gating machine --ticket 40 --title "VALIDATION: does cross-provider restore round-trip" \
  --evidence "deploy 3045, restore, sha256 match, PASS" --pr alpha#99 --source "governor resolve (run r1)")"
rc=$?
assert_eq "$rc" "0" "1. exits 0 on a fresh write"
assert_eq "$out" ".claude/shiploop/validation/ticket-40-validation-does-cross-provider-restore-round-trip.md" \
  "2. printed path uses the EXACT slug rule"
vfile="$T/$out"
assert_eq "$(test -f "$vfile" && echo y || echo n)" "y" "1. the file actually exists on disk"
assert_contains "$(cat "$vfile")" "sha256 match, PASS" "1. file body carries the evidence"
assert_contains "$(cat "$vfile")" "alpha#99" "1. file body lists the PR"
assert_contains "$(cat "$vfile")" "governor resolve (run r1)" "1. file body names the --source caller"
assert_contains "$(cat "$vfile")" "Ticket #40" "1. file heading names the ticket"

# ── 3. never clobbers ───────────────────────────────────────────────────────────────────────────
out2="$(bash "$VR" --source "test" --gating machine --ticket 40 --title "VALIDATION: does cross-provider restore round-trip" \
  --evidence "TOTALLY DIFFERENT text that must never land")"
rc2=$?
assert_eq "$rc2" "0" "3. re-running for the same ticket still exits 0"
assert_eq "$out2" "$out" "3. re-running prints the SAME path (kept, not moved)"
assert_not_contains "$(cat "$vfile")" "TOTALLY DIFFERENT text that must never land" \
  "3. the original file content is untouched (never clobbered)"

# ── 2b. slug fallback: a title with nothing alphanumeric falls back to \"validation\" ────────────
out3="$(bash "$VR" --ticket 41 --title "!!!" --evidence "x" --source "test" --gating self)"
assert_eq "$out3" ".claude/shiploop/validation/ticket-41-validation.md" \
  "2b. an all-punctuation title falls back to the 'validation' slug"

# ── 5a. --evidence-file ─────────────────────────────────────────────────────────────────────────
efile="$T/evidence.txt"
printf 'multi-line\nevidence body, PASS\n' > "$efile"
out4="$(bash "$VR" --ticket 42 --title "SPIKE: does caching help" --evidence-file "$efile" --source "test" --gating self)"
assert_contains "$(cat "$T/$out4")" "multi-line" "5a. --evidence-file content lands in the body"
assert_contains "$(cat "$T/$out4")" "evidence body, PASS" "5a. --evidence-file body is complete"

# ── 5b. --print-path-only never writes ──────────────────────────────────────────────────────────
out5="$(bash "$VR" --ticket 43 --title "VALIDATION: dry preview" --evidence "x" --source "test" --gating self --print-path-only)"
assert_eq "$out5" ".claude/shiploop/validation/ticket-43-validation-dry-preview.md" \
  "5b. --print-path-only prints the would-be path"
assert_eq "$(test -e "$T/$out5" && echo present || echo absent)" "absent" \
  "5b. --print-path-only writes NOTHING to disk"

# ── 4. kill switch ───────────────────────────────────────────────────────────────────────────────
out6="$(GOVERN_VALIDATION_RECORD=0 bash "$VR" --ticket 44 --title "VALIDATION: killed" --evidence "x" --source "test" --gating self)"
rc6=$?
assert_eq "$rc6" "0" "4. kill switch still exits 0"
assert_eq "$out6" "" "4. kill switch prints nothing"
assert_eq "$(ls "$T/.claude/shiploop/validation" 2>/dev/null | grep -c 'ticket-44-' )" "0" \
  "4. kill switch writes nothing"

# ── 6. required-argument validation ─────────────────────────────────────────────────────────────
bash "$VR" --title x --evidence x >/dev/null 2>&1
assert_eq "$?" "1" "6. missing --ticket refuses"
bash "$VR" --ticket 50 --evidence x >/dev/null 2>&1
assert_eq "$?" "1" "6. missing --title refuses"
bash "$VR" --ticket 50 --title x >/dev/null 2>&1
assert_eq "$?" "1" "6. missing --evidence (and no --evidence-file) refuses"
bash "$VR" --ticket 50 --title x --evidence a --evidence-file "$efile" >/dev/null 2>&1
assert_eq "$?" "1" "6. --evidence AND --evidence-file together refuses"

# --source and --gating are REQUIRED, and --gating is a closed set. An unattributed or ungraded
# record cannot be weighed by a later reader, which is the whole point of storing it.
bash "$VR" --ticket 51 --title x --evidence x --gating self >/dev/null 2>&1
assert_eq "$?" "1" "F: --source missing is refused"
bash "$VR" --ticket 51 --title x --evidence x --source s >/dev/null 2>&1
assert_eq "$?" "1" "F: --gating missing is refused"
bash "$VR" --ticket 51 --title x --evidence x --source s --gating bogus >/dev/null 2>&1
assert_eq "$?" "1" "F: --gating outside {machine,self} is refused"

# The rendered record states HOW it was gated, distinctly for each value.
bash "$VR" --ticket 52 --title "gated self" --evidence "e" --source "interactive session" --gating self >/dev/null
grep -q "Gating: self-attested" "$T/.claude/shiploop/validation/ticket-52-gated-self.md"
assert_eq "$?" "0" "G: a self-attested record says so in the file"
bash "$VR" --ticket 53 --title "gated machine" --evidence "e" --source "governor resolve" --gating machine >/dev/null
grep -q "Gating: machine-checked" "$T/.claude/shiploop/validation/ticket-53-gated-machine.md"
assert_eq "$?" "0" "G: a machine-checked record says so in the file"

# ── 7. evidence files: record, delete the worktree, the copy survives ───────────────────────────
WT="$(mktemp -d)"
( cd "$WT" && git init -q && git config user.email t@t && git config user.name t \
  && printf 'logs/investigations/\n' > .gitignore && mkdir -p logs/investigations/ticket-1 src \
  && printf 'PNGDATA' > logs/investigations/ticket-1/shot.png && printf 'code' > src/tracked.ts \
  && git add .gitignore src/tracked.ts && git commit -qm init )
ev="PASS, drove the UI: logs/investigations/ticket-1/shot.png and (src/tracked.ts), also logs/investigations/ticket-1/gone.png."
out7="$(bash "$VR" --ticket 70 --title "attach case" --evidence "$ev" --source test --gating self --evidence-root "$WT" 2>/dev/null)"
rm -rf "$WT"
att="$T/.claude/shiploop/validation/ticket-70-attach-case"
assert_eq "$(cat "$att/logs/investigations/ticket-1/shot.png" 2>/dev/null)" "PNGDATA" "7. the gitignored screenshot is readable from the sink after the worktree is deleted"
assert_contains "$(cat "$T/$out7")" "## Attachments" "7. the record has an Attachments section"
assert_contains "$(cat "$T/$out7")" "ticket-70-attach-case/logs/investigations/ticket-1/shot.png" "7. the record maps the cited path to its durable copy"
assert_not_contains "$(cat "$T/$out7")" "tracked.ts\` ->" "7. a tracked path is not listed as an attachment"
assert_eq "$(test -e "$att/src/tracked.ts" && echo y || echo n)" "n" "7. a tracked path is not copied"
assert_contains "$(cat "$T/$out7")" "gone.png\` -> NOT PRESERVED (missing at record time)" "7. a missing logs/investigations path is marked NOT PRESERVED"

# size cap: an attachment past the cap is skipped and marked
WT="$(mktemp -d)"
( cd "$WT" && git init -q && printf 'logs/\n' > .gitignore && mkdir -p logs/investigations \
  && dd if=/dev/zero of=logs/investigations/big.bin bs=1024 count=2048 2>/dev/null )
out8="$(GOVERN_VALIDATION_ATTACH_MAX_MB=1 bash "$VR" --ticket 71 --title "cap case" --evidence "see logs/investigations/big.bin" --source test --gating self --evidence-root "$WT" 2>/dev/null)"
rm -rf "$WT"
assert_contains "$(cat "$T/$out8")" "NOT PRESERVED (over size cap)" "7. an over-cap attachment is marked and skipped"
assert_eq "$(test -e "$T/.claude/shiploop/validation/ticket-71-cap-case/logs/investigations/big.bin" && echo y || echo n)" "n" "7. an over-cap attachment is not copied"

# --print-path-only stays write-free even with citable files
out9="$(bash "$VR" --ticket 72 --title "dry" --evidence "see logs/investigations/x.png" --source test --gating self --print-path-only)"
assert_eq "$(test -e "$T/.claude/shiploop/validation/ticket-72-dry.md" && echo y || echo n)" "n" "7. --print-path-only writes nothing"

# ── 8. containment and secrets: nothing outside the root, no credential-shaped names ────────────
WT="$(mktemp -d)"; OUT="$(mktemp -d)"
printf 'OUTSIDE' > "$OUT/outside.txt"
( cd "$WT" && mkdir -p root/logs/investigations/dir && cd root && git init -q && printf 'logs/\n' > .gitignore \
  && printf 'SECRET=1' > logs/investigations/.env && printf 'ok' > logs/investigations/dir/a.txt \
  && printf 'SECRET=2' > logs/investigations/dir/.env && printf 'PNG' > logs/investigations/ok.png )
ev="see /etc/hosts and ../outside.txt and logs/investigations/.env and logs/investigations/dir/ and logs/investigations/ok.png"
cp "$OUT/outside.txt" "$WT/outside.txt"
printf 'logs/\n' > "$T/.gitignore"   # the unanchored ignore every fleet carries
out10="$(bash "$VR" --ticket 73 --title "contain" --evidence "$ev" --source test --gating self --evidence-root "$WT/root" 2>/dev/null)"
att="$T/.claude/shiploop/validation/ticket-73-contain"
rec="$(cat "$T/$out10")"
assert_contains "$rec" "/etc/hosts\` -> NOT PRESERVED (outside the evidence root)" "8. an absolute path outside the root is marked"
assert_contains "$rec" "../outside.txt\` -> NOT PRESERVED (outside the evidence root)" "8. a .. escape is marked"
assert_eq "$(find "$att" -name hosts -o -name outside.txt 2>/dev/null | wc -l | tr -d ' ')" "0" "8. outside files are not copied"
assert_contains "$rec" ".env\` -> NOT PRESERVED (secret-shaped name)" "8. a .env is marked"
assert_eq "$(test -e "$att/logs/investigations/.env" && echo y || echo n)" "n" "8. a .env is not copied"
assert_eq "$(cat "$att/logs/investigations/dir/a.txt" 2>/dev/null)" "ok" "8. a directory is copied"
assert_eq "$(test -e "$att/logs/investigations/dir/.env" && echo y || echo n)" "n" "8. a .env inside a copied directory is removed"
assert_contains "$rec" "ok.png\` -> \`.claude/shiploop/validation/ticket-73-contain/logs/investigations/ok.png\` (copied; gitignored here" \
  "8. a copy that a gitignore matches is flagged"
rm -rf "$WT" "$OUT"

# ── 9. structured fields: a fenced block after the heading, one `key: value` per line ───────────
blk() { awk '/^```validation[[:space:]]*$/ { f = 1; next } f && /^```/ { exit } f' "$1"; }
out9="$(bash "$VR" --ticket 60 --title "VALIDATION: restore round-trips" --evidence "PASS" --source test --gating self \
  --sha alpha=abc1234 --sha web=00FF00 --env prod --paths "alpha/deploy/a.sh ./alpha/deploy/b/ alpha/deploy/a.sh" \
  --paths "web/x.ts" --proved $'deploy 3045 restore\nbyte-identical' 2>/dev/null)"
f9="$T/$out9"
assert_contains "$(sed -n '3p' "$f9")" '```validation' "9. with a structured flag the block opens right after the heading"
assert_eq "$(blk "$f9")" "$(printf 'date: %s\nenv: prod\nproved: deploy 3045 restore byte-identical\nsha: alpha=abc1234\nsha: web=00FF00\npaths: alpha/deploy/a.sh alpha/deploy/b web/x.ts' "$(date +%F)")" \
  "9. the block is one key: value per line: write date, env, proved folded to one line, a sha per repo, paths deduped"
assert_eq "$(sed -n '/^paths: /{n;p;}' "$f9")" '```' "9. the block is fenced shut right after its last line"
assert_contains "$(cat "$f9")" "**Promoted by test.**" "9. the rest of the record is unchanged"

out10="$(bash "$VR" --ticket 61 --title "no fields" --evidence "PASS" --source test --gating self 2>/dev/null)"
assert_eq "$(blk "$T/$out10")" "" "9. without a structured flag no block is written"
assert_not_contains "$(cat "$T/$out10")" '```validation' "9. ...and the record is the shape it had before"

out11="$(bash "$VR" --ticket 62 --title "env only" --evidence "PASS" --source test --gating self --env staging 2>/dev/null)"
assert_eq "$(blk "$T/$out11")" "$(printf 'date: %s\nenv: staging' "$(date +%F)")" "9. a partial set writes only the lines it has, with the date"

bash "$VR" --ticket 63 --title x --evidence x --source s --gating self --sha novalue >/dev/null 2>&1
assert_eq "$?" "1" "9. a --sha without <repo>=<sha> refuses"
bash "$VR" --ticket 63 --title x --evidence x --source s --gating self --sha "alpha=zzz" >/dev/null 2>&1
assert_eq "$?" "1" "9. a --sha whose sha is not hex refuses"
assert_eq "$(ls "$T/.claude/shiploop/validation" | grep -c 'ticket-63-')" "0" "9. a refused record is not written"

# a kept record is never rewritten: re-running with the flags leaves a pre-fields record as it was
out12="$(bash "$VR" --ticket 61 --title "no fields" --evidence "PASS" --source test --gating self --sha alpha=abc1234 --paths alpha/x 2>/dev/null)"
assert_eq "$out12" "$out10" "9. re-running with fields for an existing record keeps the same file"
assert_eq "$(blk "$T/$out12")" "" "9. ...and does not retrofit the block onto it"


# ── --env with no --sha, on the system bash (3.2 on macOS trips an unguarded empty array) ──────
out13="$(/bin/bash "$VR" --ticket 64 --title "env without sha" --evidence "PASS" --source test --gating self --env prod 2>/dev/null)"; rc13=$?
assert_eq "$rc13" "0" "10. --env without --sha succeeds under /bin/bash"
assert_contains "$(cat "$T/$out13" 2>/dev/null)" "env: prod" "10. ...and writes the record"

assert_done
