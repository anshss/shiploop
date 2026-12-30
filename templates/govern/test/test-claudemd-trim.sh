#!/usr/bin/env bash
# claudemd-trim.sh: evidence-based, SUGGEST-ONLY compression detection for the root CLAUDE.md.
#
# The script used to auto-move blocks it judged mechanically dead. On 2026-09-08 that silently moved
# 81 lines out of a 7,109-byte CLAUDE.md, every load-bearing anti-pattern included, because those
# rules cite hub-only paths a scaffolded workspace legitimately does not have. Nothing automatic
# edits CLAUDE.md any more.
#
#   A. An automatic run leaves CLAUDE.md and CLAUDE-APPENDIX.md BYTE-IDENTICAL, even when blocks
#      qualify as dead-citation or duplicate. Those become classified proposals instead.
#   B. Classes: dead-citation / duplicate / jit-candidate. A `judgment` block (no citations, or only
#      uncheckable ones) is never a candidate and never appears in the proposals file.
#   C. Regression for the false positive: a citation that resolves only under a templates/ tree
#      (`test/assert.sh` -> templates/govern/test/assert.sh) is LIVE, not dead.
#   D. Load-bearing guard: a block under an `## Anti-patterns (load-bearing)` heading, or whose own
#      text says load-bearing, is never proposed, and the run says how many it protected.
#   E. --apply <hash> still moves exactly one block; a stale hash and an ambiguous hash are refused.
#   F. --still-true <hash> suppresses re-proposal; editing the block's text revives it.
#   G. A corrupt verdicts file reads as unstamped, never as an error.
#   H. The suggestion line carries the candidate count when candidates exist, is absent when there
#      are none, and GOVERN_CLAUDEMD_SUGGEST=0 silences it.
#      enough that the old (retired) demotion lane would have fired.
#   J. A `<placeholder>` segment and a git refspec (`origin/main`) are unproven, never dead.
#   K. A bare basename citation resolves LIVE via the suffix fallback, not just a templates/ path.
#   L. A file that exists only under `.wt/` (a worktree checkout) never counts as LIVE — `.wt/` is
#      pruned from the path index, the same way node_modules/.git/.next/dist already are.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
CT="$DIR/../claudemd-trim.sh"
BK="$DIR/../context-budgets.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

# Hermetic knobs: a live fleet's exported budget values must not steer these fixtures.
unset GOVERN_LESSON_BUDGET_CHARS SHIPLOOP_CLAUDEMD_MAX_CHARS GOVERN_LESSON_MAX_CHARS GOVERN_CLAUDEMD_SUGGEST

SUGGEST="run /shiploop:compress"

mk_ws() { # <T> -> workspace stub with one live root script and one live sub-repo file
  local T="$1"
  mkdir -p "$T/governor" "$T/alpha"
  mk_ws_stub "$T"
  printf '#!/usr/bin/env bash\necho live\n' > "$T/scripts/existing.sh"
  printf 'lives in the alpha sub-repo\n' > "$T/alpha/alpha-only.md"
  printf '# Appendix\n' > "$T/CLAUDE-APPENDIX.md"
}

# The classification fixture. $1 = T, $2 = extra text woven into the judgment bullet (for the
# hash-revival case: changing it changes that block's content hash and nothing else).
write_claude() { # <T> [judgment-suffix]
  local T="$1" extra="${2:-}"
  cat > "$T/CLAUDE.md" <<MD
# Workspace rules

Preamble paragraph that frames the file.

## Rules

- live rule: run \`scripts/existing.sh\` before every dispatch, and read \`alpha-only.md\`.
- dead rule: the retired \`scripts/retired-helper.sh\` flow, gated by \`GOVERN_ZOMBIE_KNOB\`.
  Continuation line under the dead bullet, kept with it.
- no citations here: pure judgment prose that must never be proposed.$extra

Repeated paragraph appears twice in this file for the duplicate class.

Repeated paragraph appears twice in this file for the duplicate class.

## Anti-patterns (load-bearing)

- anti-pattern 12: never call \`scripts/gone-forever.sh\` unguarded.
MD
}

# ── A + B + D: an automatic run reports and classifies; it edits nothing ───────────────────────
T="$(mktemp -d)"; mk_ws "$T"; write_claude "$T"
pre="$(cat "$T/CLAUDE.md")"; preap="$(cat "$T/CLAUDE-APPENDIX.md")"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" 2>&1)" || rc=$?
assert_eq "$rc" "3" "A1: candidates exist -> exit 3"
assert_eq "$(cat "$T/CLAUDE.md")" "$pre" "A2: CLAUDE.md is BYTE-IDENTICAL after an automatic run"
assert_eq "$(cat "$T/CLAUDE-APPENDIX.md")" "$preap" "A3: CLAUDE-APPENDIX.md is untouched too"
assert_not_contains "$out" "moved dead-citation block" "A4: nothing was moved, dead citations included"
assert_not_contains "$out" "moved duplicate block" "A5: nor the duplicate"
assert_contains "$(cat "$T/CLAUDE.md")" 'dead rule: the retired' "A6: the dead-citation block is still in CLAUDE.md"
props="$(cat "$T/governor/claudemd-trim-proposals.md")"
assert_contains "$props" "Class: dead-citation" "B1: the dead-citation block is a classified proposal"
assert_contains "$props" "Class: duplicate" "B2: so is the second copy of the duplicate"
assert_contains "$props" "Class: jit-candidate" "B3: a block citing a live path is a jit-candidate"
assert_not_contains "$props" "Class: judgment" "B4: judgment is never a proposal class"
assert_not_contains "$props" "no citations here" "B5: a block with no citations is never proposed"
assert_not_contains "$props" "Preamble paragraph" "B6: nor the citation-free preamble paragraph"
assert_contains "$props" "judgment block(s) were skipped" "B7: the skipped judgment blocks are counted"
assert_not_contains "$props" "anti-pattern 12" "a load-bearing block is never proposed"
assert_contains "$out" "load-bearing guard protected 1 block(s)" "the guard reports how many it protected"
# mechanical classes rank above jit-candidates
dl="$(grep -n "Class: dead-citation" "$T/governor/claudemd-trim-proposals.md" | sed -n '1p' | cut -d: -f1)"
jl="$(grep -n "Class: jit-candidate" "$T/governor/claudemd-trim-proposals.md" | sed -n '1p' | cut -d: -f1)"
if [[ -n "$dl" && -n "$jl" && "$dl" -lt "$jl" ]]; then f=1; else f=0; fi
assert_eq "$f" "1" "B8: dead-citation ranks above jit-candidate"
# --dry-run writes nothing anywhere
rm -f "$T/governor/claudemd-trim-proposals.md"
out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" --dry-run 2>&1)" || true
assert_contains "$out" "would propose" "A7: --dry-run previews the candidates"
assert_eq "$(cat "$T/CLAUDE.md")" "$pre" "A8: --dry-run leaves CLAUDE.md byte-identical"
if [[ -f "$T/governor/claudemd-trim-proposals.md" ]]; then f=1; else f=0; fi
assert_eq "$f" "0" "A9: --dry-run writes no proposals file"
rm -rf "$T"

# ── D (text form): a block whose own text says load-bearing is protected wherever it sits ──────
T="$(mktemp -d)"; mk_ws "$T"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- this rule is load-bearing: the retired `scripts/retired-helper.sh` is gone but the rule stays.
- ordinary dead rule: `scripts/also-retired.sh` is gone.
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md")"
assert_not_contains "$props" "this rule is load-bearing" "a block saying load-bearing is never proposed"
assert_contains "$props" "ordinary dead rule" "its neighbour is still classified normally"
assert_contains "$out" "load-bearing guard protected 1 block(s)" "and the guard counts it"
rm -rf "$T"

# ── C: REGRESSION. A path that exists only under a templates/ tree is LIVE, not dead ───────────
# `test/assert.sh` is absent from a scaffolded workspace because the govern test suite is hub-only
# BY DESIGN. It lives at templates/govern/test/assert.sh in the hub. Reading that citation as dead
# is what demoted 17 load-bearing anti-patterns on 2026-09-08.
mk_hubonly() { # <T> <make-templates: 1|0>
  local T="$1" tmpl="$2"
  mk_ws "$T"
  if [[ "$tmpl" == "1" ]]; then
    mkdir -p "$T/templates/govern/test"
    printf '#!/usr/bin/env bash\n' > "$T/templates/govern/test/assert.sh"
  fi
  cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- hub only rule: the govern suite lives at `test/assert.sh` and ships from the hub, so a scaffolded
  workspace has no copy of it. The citation is correct; the file is simply not here.
MD
}
T="$(mktemp -d)"; mk_hubonly "$T" 1
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md")"
assert_contains "$props" "hub only rule" "C1: the block is still classified"
assert_contains "$props" "Class: jit-candidate" "C2: as a jit-candidate, because its citation is LIVE"
assert_not_contains "$props" "Class: dead-citation" "C3: NOT as dead-citation (the 2026-09-08 false positive)"
assert_not_contains "$props" "every citation is dead" "C4: and no dead evidence is claimed"
rm -rf "$T"
# Control: with no templates/ tree anywhere, the same citation really is unresolvable.
T="$(mktemp -d)"; mk_hubonly "$T" 0
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" 2>&1)" || rc=$?
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md")" "Class: dead-citation" \
  "C5: control: without any templates/ tree the citation is genuinely dead, so the check is real"
rm -rf "$T"

# ── E: --apply moves exactly the addressed block; stale and ambiguous hashes are refused ───────
mk_jit() { # <T> -> two jit-candidates, the big one ranking first by byte size
  local T="$1"
  mk_ws "$T"
  cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- big rule: run `scripts/existing.sh` first, padded padded padded padded padded padded padded padded padded so it ranks first by byte size.
- small rule: also `scripts/existing.sh`.
MD
}
T="$(mktemp -d)"; mk_jit "$T"
rc=0; GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" >/dev/null 2>&1 || rc=$?
h_big="$(grep -B3 "big rule" "$T/governor/claudemd-trim-proposals.md" | grep -o '[0-9a-f]\{64\}' | sed -n '1p')"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --apply "$h_big" 2>&1)" || rc=$?
assert_eq "$rc" "0" "E1: --apply on a live hash succeeds"
if grep -qF 'big rule' "$T/CLAUDE.md"; then f=1; else f=0; fi
assert_eq "$f" "0" "E2: the addressed block left CLAUDE.md"
assert_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "big rule" "E3: and landed in the appendix"
assert_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "(operator apply)" "E4: under the operator-apply heading"
assert_contains "$(cat "$T/CLAUDE.md")" "small rule" "E5: every other block untouched"
pre="$(cat "$T/CLAUDE.md")"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --apply "$h_big" 2>&1)" || rc=$?
assert_eq "$rc" "1" "E6: re-applying the moved block's hash is refused (no longer matches)"
assert_contains "$out" "refusing" "E7: and says so"
assert_eq "$(cat "$T/CLAUDE.md")" "$pre" "E8: a refused --apply changes nothing"
rm -rf "$T"
# Ambiguity: two identical paragraphs share one content hash, so --apply cannot pick one.
T="$(mktemp -d)"; mk_ws "$T"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

Repeated paragraph appears twice in this file.

Repeated paragraph appears twice in this file.
MD
rc=0; GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" >/dev/null 2>&1 || rc=$?
h_dup="$(grep -o '[0-9a-f]\{64\}' "$T/governor/claudemd-trim-proposals.md" | sed -n '1p')"
pre="$(cat "$T/CLAUDE.md")"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --apply "$h_dup" 2>&1)" || rc=$?
assert_eq "$rc" "1" "E9: an ambiguous hash (two identical blocks) is refused"
assert_contains "$out" "matches 2 blocks" "E10: and names the ambiguity"
assert_eq "$(cat "$T/CLAUDE.md")" "$pre" "E11: the refusal changed nothing"
rm -rf "$T"

# ── F: --still-true suppresses re-proposal; editing the text revives it ────────────────────────
T="$(mktemp -d)"; mk_jit "$T"
rc=0; GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" >/dev/null 2>&1 || rc=$?
h_small="$(grep -B3 "small rule" "$T/governor/claudemd-trim-proposals.md" | grep -o '[0-9a-f]\{64\}' | sed -n '1p')"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --still-true "$h_small" 2>&1)" || rc=$?
assert_eq "$rc" "0" "F1: --still-true records a verdict"
assert_eq "$(jq -r --arg h "$h_small" '.[$h].verdict' "$T/governor/claudemd-verdicts.json")" "still-true" "F2: verdict stored under the block's full hash"
if [[ -n "$(jq -r --arg h "$h_small" '.[$h].ts // empty' "$T/governor/claudemd-verdicts.json")" ]]; then f=1; else f=0; fi
assert_eq "$f" "1" "F3: with a timestamp"
rc=0; GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" >/dev/null 2>&1 || rc=$?
if grep -qF "$h_small" "$T/governor/claudemd-trim-proposals.md"; then f=1; else f=0; fi
assert_eq "$f" "0" "F4: a stamped block is not re-proposed"
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md")" "stamped still-true were skipped" "F5: the skip is visible in the proposals file"
# Edit the block's text: the hash changes, the verdict no longer covers it, the proposal revives.
sed -e 's/small rule: also/small rule, reworded: also/' "$T/CLAUDE.md" > "$T/CLAUDE.md.new"
mv "$T/CLAUDE.md.new" "$T/CLAUDE.md"
rc=0; GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" >/dev/null 2>&1 || rc=$?
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md")" "small rule, reworded" "F6: editing the text revives the proposal under a new hash"
if grep -qF "$h_small" "$T/governor/claudemd-trim-proposals.md"; then f=1; else f=0; fi
assert_eq "$f" "0" "F7: the dead verdict's old hash matches nothing"

# ── G: a corrupt verdicts file reads as unstamped ──────────────────────────────────────────────
printf '{this is not json' > "$T/governor/claudemd-verdicts.json"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" 2>&1)" || rc=$?
assert_eq "$rc" "3" "a corrupt verdicts file is not an error"
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md")" "small rule, reworded" "every block reads as unstamped again"
rm -rf "$T"

# ── H: the suggestion line ─────────────────────────────────────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"; write_claude "$T"
out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" 2>&1)" || true
n="$(grep -c '^- `' "$T/governor/claudemd-trim-proposals.md" || true)"
assert_contains "$out" "$n compression candidate(s) - $SUGGEST" "H1: the suggestion line carries the real candidate count"
assert_contains "$out" "CLAUDE.md $(wc -c < "$T/CLAUDE.md" | tr -d '[:space:]')/100 chars" "H2: and the measured size against the budget"
out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 GOVERN_CLAUDEMD_SUGGEST=0 bash "$CT" 2>&1)" || true
assert_not_contains "$out" "$SUGGEST" "H3: GOVERN_CLAUDEMD_SUGGEST=0 silences the line"
if [[ -f "$T/governor/claudemd-trim-proposals.md" ]]; then f=1; else f=0; fi
assert_eq "$f" "1" "H4: …but the candidates file is still written"
# Under budget: no suggestion at all, and a stale proposals file is cleared.
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100000 bash "$CT" 2>&1)" || rc=$?
assert_eq "$rc" "0" "H5: under budget exits 0"
assert_not_contains "$out" "$SUGGEST" "H6: and says nothing about compressing"
if [[ -f "$T/governor/claudemd-trim-proposals.md" ]]; then f=1; else f=0; fi
assert_eq "$f" "0" "H7: the stale candidates file is removed"
rm -rf "$T"
# Over budget with nothing but judgment blocks: no candidates, no suggestion, exit 0.
T="$(mktemp -d)"; mk_ws "$T"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- pure judgment: think before you dispatch, and say what you actually measured.
- more judgment: the least flattering true version goes first.
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" 2>&1)" || rc=$?
assert_eq "$rc" "0" "H8: over budget with zero candidates is exit 0, not an alarm from this script"
assert_contains "$out" "no compression candidate(s)" "H9: and says there is nothing mechanical left"
assert_not_contains "$out" "$SUGGEST" "H10: no suggestion when there is nothing to suggest"
if [[ -f "$T/governor/claudemd-trim-proposals.md" ]]; then f=1; else f=0; fi
assert_eq "$f" "0" "H11: and no empty candidates file is left behind"
rm -rf "$T"

# ── I: (retired) the context-budgets standalone script folded into doctor.sh (#301); the
#    over-budget alarm lives in doctor's context-budget section, tested by test-doctor-health.sh.

# ── J: a placeholder segment and a git refspec are unproven, never dead ────────────────────────
T="$(mktemp -d)"; mk_ws "$T"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- see `logs/investigations/<bug>/` for the evidence trail, and compare against `origin/main`.
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=10 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md" 2>/dev/null || true)"
assert_not_contains "$props" "investigations" "J1: a block citing only a placeholder + a refspec is never proposed (both unproven, so it reads as judgment)"
assert_contains "$out" "no compression candidate(s)" "J2: it is counted as judgment, not silently dropped as if it were live or dead"
rm -rf "$T"

# ── K: a bare basename resolves LIVE via the suffix fallback, not only under templates/ ────────
T="$(mktemp -d)"; mk_ws "$T"
mkdir -p "$T/alpha/scripts"
printf '#!/usr/bin/env bash\n' > "$T/alpha/scripts/check-indexed-urls-live.sh"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- run `check-indexed-urls-live.sh` before publishing (named by basename, lives in a sub-repo's
  nested scripts/ dir, not at any workspace or sub-repo ROOT).
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=10 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md" 2>/dev/null || true)"
assert_contains "$props" "Class: jit-candidate" "K1: the basename citation resolves LIVE (suffix fallback), so it's a jit-candidate"
assert_not_contains "$props" "Class: dead-citation" "K2: NOT dead-citation (this is the aquanode false-positive class)"
rm -rf "$T"

# ── L: a file that exists only under .wt/ (a worktree checkout) never counts as LIVE ────────────
# The default worktree base lives INSIDE the workspace root now, and every entry under it is a
# full nested checkout of every sub-repo — the same basename a real source file would have. Without
# pruning `.wt/`, the suffix fallback would read a script as live off a worktree's copy alone, even
# after the real source file was deleted everywhere else.
T="$(mktemp -d)"; mk_ws "$T"
mkdir -p "$T/.wt/w1/alpha/scripts"
printf '#!/usr/bin/env bash\n' > "$T/.wt/w1/alpha/scripts/wt-only-file.sh"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- run `wt-only-file.sh` before publishing (exists only under a worktree checkout, not at any real
  workspace or sub-repo location).
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=10 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md" 2>/dev/null || true)"
assert_contains "$props" "Class: dead-citation" "L1: a file that exists ONLY under .wt/ reads as dead, not live"
assert_not_contains "$props" "Class: jit-candidate" "L2: .wt/ is pruned from the path index, so the suffix fallback never sees it"
rm -rf "$T"
# Control: the same basename at a REAL location (not under .wt/) still resolves live.
T="$(mktemp -d)"; mk_ws "$T"
mkdir -p "$T/alpha/scripts"
printf '#!/usr/bin/env bash\n' > "$T/alpha/scripts/wt-only-file.sh"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- run `wt-only-file.sh` before publishing (exists only under a worktree checkout, not at any real
  workspace or sub-repo location).
MD
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=10 bash "$CT" 2>&1)" || rc=$?
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md" 2>/dev/null || true)" "Class: jit-candidate" \
  "L3: control: the same basename at a real (non-.wt) location resolves live, so the prune is what changed L1"
rm -rf "$T"

# ── M: --targets / --sections / --file read-only modes (#343) ───────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"; write_claude "$T"
printf '# alpha rules\n\n## Rules\n\n- alpha rule.\n' > "$T/alpha/CLAUDE.md"
printf '# Appendix\n\n## Long form\n\n- appendix rule citing `scripts/existing.sh` and more words to pad the block out.\n- dead appendix rule citing `scripts/retired-helper.sh` only.\n' > "$T/CLAUDE-APPENDIX.md"
pre="$(cat "$T/CLAUDE.md")"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=200 bash "$CT" --targets 2>&1)" || rc=$?
assert_eq "$rc" "0" "M1: --targets exits 0"
assert_contains "$out" "every-turn CLAUDE.md" "M2: root CLAUDE.md listed as every-turn"
assert_contains "$out" "in-repo    alpha/CLAUDE.md" "M3: the sub-repo CLAUDE.md is listed as in-repo"
assert_contains "$out" "on-demand  CLAUDE-APPENDIX.md" "M4: the appendix is listed as on-demand"
assert_contains "$out" "over  every-turn" "M5: the root file reads over its 200 byte budget"
assert_contains "$out" "under in-repo" "M6: the small sub-repo file reads under"
rc=0; out="$(GOVERN_WS_ROOT="$T" GOVERN_LESSON_MAX_CHARS=120 bash "$CT" --sections 2>&1)" || rc=$?
assert_contains "$out" "## Rules" "M7: --sections prints the section table"
assert_contains "$out" "<- over 120" "M8: a section over GOVERN_LESSON_MAX_CHARS is marked"
assert_not_contains "$out" "## Anti-patterns (load-bearing)  <- over" "M9: a small section is not marked"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --sections alpha/CLAUDE.md 2>&1)" || rc=$?
assert_contains "$out" "## Rules" "M10: --sections takes a file"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" --file CLAUDE-APPENDIX.md 2>&1)" || rc=$?
assert_eq "$rc" "3" "M11: the appendix has a dead-citation candidate, exit 3"
assert_contains "$out" "[dead-citation]" "M12: an appendix block citing only dead paths is dead-citation"
assert_not_contains "$out" "jit-candidate" "M13: an appendix never gets a jit-candidate class"
assert_eq "$(cat "$T/CLAUDE.md")" "$pre" "M14: read-only modes leave CLAUDE.md byte-identical"
assert_eq "$([[ -f "$T/governor/claudemd-trim-proposals.md" ]] && echo yes || echo no)" "no" "M15: a non-root target writes no proposals file"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --file CLAUDE-APPENDIX.md --apply deadbeefdeadbeef 2>&1)" || rc=$?
assert_eq "$rc" "1" "M16: --apply against a non-root target is refused"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --file nosuch.md 2>&1)" || rc=$?
assert_eq "$rc" "1" "M17: a file --targets does not list is refused"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=100 bash "$CT" --file CLAUDE.md 2>&1)" || rc=$?
assert_eq "$rc" "3" "M18: --file CLAUDE.md is the default root run"
assert_contains "$(cat "$T/governor/claudemd-trim-proposals.md")" "Class: dead-citation" "M19: and it writes the proposals file as before"
rm -rf "$T"

# ── N: dead-citation proofs, both directions (#343) ─────────────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"
printf '{"name":"ws","scripts":{"doctor":"echo doctor"}}\n' > "$T/package.json"
cat > "$T/CLAUDE.md" <<'MD'
# Workspace rules

## Rules

- missing script rule: run `npm run nosuch` before every dispatch.

- present script rule: run `npm run doctor` before every dispatch.

- knob only in docs: tune `GOVERN_DOC_ONLY_KNOB` before every dispatch.

- knob in code: tune `GOVERN_CODE_KNOB` before every dispatch.
MD
printf '# GOVERN_DOC_ONLY_KNOB is described here\n' > "$T/scripts/knobs.md"
printf '#!/usr/bin/env bash\n: "${GOVERN_CODE_KNOB:-1}"\n' > "$T/scripts/knob.sh"
rc=0; out="$(GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=50 bash "$CT" 2>&1)" || rc=$?
props="$(cat "$T/governor/claudemd-trim-proposals.md")"
blk() { awk -v RS= -v k="$1" 'index($0,k)' <<<"$props"; }
assert_contains "$(blk 'missing script rule')" "Class: dead-citation" "N1: a cited npm run script absent from package.json is dead-citation"
assert_not_contains "$(blk 'present script rule')" "Class: dead-citation" "N2: a cited npm run script present in package.json is not dead"
assert_contains "$(blk 'knob only in docs')" "Class: dead-citation" "N3: a knob that only a .md names is dead"
assert_not_contains "$(blk 'knob in code')" "Class: dead-citation" "N4: a knob named in a .sh is live"
rm -rf "$T"

# ── O: every loadable file is listed, with its class and budget (#344) ───────────────────────────
T="$(mktemp -d)"; mk_ws "$T"; write_claude "$T"
CFG="$T/cfg"; ENC="$(printf '%s' "$T" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$CFG/projects/$ENC/memory" "$T/alpha/docs" "$T/alpha/node_modules/x" "$T/wt/t1/alpha" "$T/.claude/rules"
printf '# alpha rules\n' > "$T/alpha/CLAUDE.md"
printf '# docs rules\n' > "$T/alpha/docs/CLAUDE.md"
printf '# vendored\n' > "$T/alpha/node_modules/x/CLAUDE.md"
printf '# worktree copy\n' > "$T/wt/t1/alpha/CLAUDE.md"
printf -- '- memory pointer\n' > "$CFG/projects/$ENC/memory/MEMORY.md"
printf -- '- user global\n' > "$CFG/CLAUDE.md"
printf -- '---\npaths: ["src/**"]\n---\nscoped rule\n' > "$T/.claude/rules/scoped.md"
printf 'always rule\n' > "$T/.claude/rules/always.md"
cat > "$T/scripts/rules-on-touch.local.sh" <<'SH'
rules_local_triggers() { add_pack bigpack; add_pack smallpack; }
rules_local_pack_text() {
  case "$1" in
    bigpack) python3 -c 'print("x" * 5000)' ;;
    smallpack) echo "[RULES/small] short" ;;
  esac
}
SH
row() { awk -v f="$2" '$5 == f { print $2, $3, $4 }' <<<"$1"; }
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --targets 2>&1)" || rc=$?
assert_eq "$rc" "0" "O1: --targets exits 0"
assert_eq "$(row "$out" alpha/docs/CLAUDE.md)" "8000 under on-touch" "O2: a nested CLAUDE.md is on-touch with an 8000 budget"
assert_eq "$(row "$out" alpha/CLAUDE.md)" "15000 under in-repo" "O3: a sub-repo root CLAUDE.md is in-repo with a 15000 budget"
assert_eq "$(row "$out" "$CFG/projects/$ENC/memory/MEMORY.md")" "- report-only every-turn" "O4: MEMORY.md is every-turn and report-only"
assert_eq "$(row "$out" "$CFG/CLAUDE.md")" "- report-only every-turn" "O5: the user-global CLAUDE.md is report-only"
assert_eq "$(row "$out" hook:bigpack)" "4500 over hook" "O6: a local pack over 4500 chars reads over"
assert_eq "$(row "$out" hook:smallpack)" "4500 under hook" "O7: a small local pack reads under"
assert_eq "$(row "$out" hook:shell)" "4500 under hook" "O8: a hub pack is listed"
assert_eq "$(row "$out" .claude/rules/always.md)" "14000 under every-turn" "O9: a rule with no paths: is every-turn"
assert_eq "$(row "$out" .claude/rules/scoped.md)" "8000 under on-touch" "O10: a rule with paths: is on-touch"
assert_not_contains "$out" "node_modules" "O11: node_modules is pruned"
assert_not_contains "$out" "wt/t1" "O12: a worktree checkout under the root is pruned"
assert_contains "$out" "$T/alpha/docs/CLAUDE.md" "O13: the absolute path is printed"
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --sections alpha/docs/CLAUDE.md 2>&1)" || rc=$?
assert_eq "$rc" "0" "O14: --sections accepts a nested file"
printf '# alpha rules\n\n## WtOnlyHeading\n\n- body\n' > "$T/wt/t1/alpha/CLAUDE.md"
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --sections "$T/wt/t1/alpha/CLAUDE.md" 2>&1)" || rc=$?
assert_eq "$rc" "0" "O15: --sections accepts the same file addressed through a worktree"
assert_contains "$out" "WtOnlyHeading" "O16: and reads the worktree file's bytes"
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --sections "$T/wt/t1/alpha/nosuch/CLAUDE.md" 2>&1)" || rc=$?
assert_eq "$rc" "1" "O17: a worktree path whose root twin is not a target is refused"
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --sections hook:shell 2>&1)" || rc=$?
assert_eq "$rc" "1" "O18: a rule pack has no file to section"
rm -rf "$T"

# ── Q: --loaded reads the transcripts ────────────────────────────────────────────────────────────
mk_loaded() { # <T> <outside-base> <with-worktree-load 0|1> -> transcript dir fixture
  local T="$1" OUT="$2" wt="$3" proj
  proj="$CFG/projects/$(printf '%s' "$T" | sed 's/[^A-Za-z0-9]/-/g')"
  mkdir -p "$proj/sess1/subagents"
  python3 - "$proj" "$T" "$OUT" "$wt" <<'PY'
import sys, json
proj, T, OUT, wt = sys.argv[1:5]
def att(a): return json.dumps({"type": "attachment", "attachment": a})
lines = [att({"type": "nested_memory", "path": T + "/alpha/CLAUDE.md", "content": {"path": "x", "type": "Project", "content": "a" * 100}}),
         att({"type": "hook_additional_context", "hookName": "PreToolUse:Bash", "content": ["b" * 10500]}),
         att({"type": "hook_additional_context", "hookName": "PreToolUse:Bash", "content": ["b" * 300]}),
         "{not json at all"]
if wt == "1":
    lines.append(att({"type": "nested_memory", "path": OUT + "/t1/alpha/CLAUDE.md", "content": {"path": "x", "type": "Project", "content": "c" * 50}}))
if wt == "hook":
    lines.append(att({"type": "hook_additional_context", "hookName": "PreToolUse:Read", "content": [
        "Contents of " + OUT + "/t1/alpha/CLAUDE.md (worktree copy; Claude Code does not load this path itself):\n\nrules\n\n"
        + OUT + "/t1/alpha/big/CLAUDE.md (worktree copy, 12000 chars; Claude Code does not load this path itself). Read this file before editing under x: it holds that directory's rules."]}))
open(proj + "/main.jsonl", "w").write("\n".join(lines) + "\n")
open(proj + "/sess1/subagents/a.jsonl", "w").write(att({"type": "nested_memory", "path": T + "/alpha/CLAUDE.md", "content": {"content": "a" * 300}}) + "\n")
PY
  return 0
}
T="$(mktemp -d)"; mk_ws "$T"; OUT="$(mktemp -d)"; CFG="$T/cfg"
printf 'WORKTREE_BASE="%s"\n' "$OUT" >> "$T/scripts/lib/workspace.sh"
mk_loaded "$T" "$OUT" 1
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --loaded 2>&1)" || rc=$?
assert_eq "$rc" "0" "Q1: --loaded exits 0 despite a malformed line"
assert_contains "$out" "      2          200  $T/alpha/CLAUDE.md" "Q2: nested_memory counts loads from main and subagent transcripts, with chars per load"
assert_contains "$out" "      1           50  $OUT/t1/alpha/CLAUDE.md" "Q3: a worktree load is listed"
assert_contains "$out" "      2      10500           1  PreToolUse:Bash" "Q4: hook context by hook: count, max chars, how many over 10000"
assert_contains "$out" "worktree CLAUDE.md loads: 1" "Q5: the worktree load count"
assert_not_contains "$out" "worktree gap" "Q6: no gap line once a worktree load exists"
mk_loaded "$T" "$OUT" 0
out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --loaded 2>&1)"
assert_contains "$out" "worktree CLAUDE.md loads: 0" "Q7: zero worktree loads"
assert_contains "$out" "worktree gap: no CLAUDE.md under $OUT loaded in 1 sessions" "Q8: outside the root, zero loads names the gap"
printf 'WORKTREE_BASE="%s/wt"\n' "$T" >> "$T/scripts/lib/workspace.sh"
out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --loaded 2>&1)"
assert_not_contains "$out" "worktree gap" "Q9: a base inside the root has no gap to name"
touch -t 202001010000 "$CFG"/projects/*/main.jsonl "$CFG"/projects/*/sess1/subagents/a.jsonl
out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --loaded --days 7 2>&1)"
assert_contains "$out" "no transcripts in" "Q10: transcripts older than --days are not read"
rc=0; out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$T/empty" bash "$CT" --loaded 2>&1)" || rc=$?
assert_eq "$rc" "0" "Q11: no project dir is not an error"
assert_contains "$out" "no transcripts in" "Q12: and says so"
rm -rf "$T" "$OUT"
# Files the worktree hook delivered count as worktree loads, so the gap line goes once the hook works.
T="$(mktemp -d)"; mk_ws "$T"; OUT="$(mktemp -d)"; CFG="$T/cfg"
printf 'WORKTREE_BASE="%s"\n' "$OUT" >> "$T/scripts/lib/workspace.sh"
mk_loaded "$T" "$OUT" hook
out="$(GOVERN_WS_ROOT="$T" CLAUDE_CONFIG_DIR="$CFG" bash "$CT" --loaded 2>&1)" || true
assert_contains "$out" "worktree CLAUDE.md loads: 2 (0 native, 2 delivered by claudemd-on-touch)" "Q13: both files the hook delivered, a full one and a pointer, count as worktree loads"
assert_not_contains "$out" "worktree gap" "Q14: and no gap is named once the hook delivers"
rm -rf "$T" "$OUT"

# ── R: --audit proves a compression lost no rule ───────────────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
P1="Rule one: every deploy must run the smoke script before the traffic shift, and a failed smoke blocks the shift outright."
P2="Rule two: a worker never edits the plugin copy of a governor script; it writes an override and pushes it upstream instead."
L1="Wrapped rule line one: a long sentence that was hard wrapped across two lines"
L2="in the source file so the paragraph is not one string any more."
P3="Summary paragraph naming \`kept_ident\` and \`lost_ident\` for the reader. Long form: CLAUDE-APPENDIX.md (Deploys)"
( cd "$T/alpha" && git init -q -b main && printf '# alpha\n\n%s\n\n%s\n\n%s\n%s\n\n%s\n' "$P1" "$P2" "$L1" "$L2" "$P3" > CLAUDE.md \
  && printf '# Appendix\n\n## Deploys\n\nkept_ident lives here.\n' > CLAUDE-APPENDIX.md && git add -A && git commit -qm base ) >/dev/null 2>&1
BASE="$(git -C "$T/alpha" rev-parse HEAD)"
# Move P1 verbatim into the appendix, condense P2 in place, re-wrap the two-line paragraph, keep the summary.
( cd "$T/alpha" && printf '# alpha\n\nRule two, shortened: workers write overrides, never edit plugin copies of governor scripts at all.\n\n%s\n\n%s\n\n%s\n' "$L1" "$L2" "$P3" > CLAUDE.md \
  && printf '# Appendix\n\n## Deploys\n\nkept_ident lives here.\n\n%s\n' "$P1" > CLAUDE-APPENDIX.md && git add -A && git commit -qm trim ) >/dev/null 2>&1
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" 2>&1)" || rc=$?
assert_eq "$rc" "1" "R1: a condensed paragraph with no original exits 1"
assert_contains "$out" "NOT verbatim: Rule two: a worker never edits" "R2: the lost paragraph is named"
assert_contains "$out" "diff: Rule [-two:-]" "R3: its missing line is shown as a word diff against the closest corpus line"
assert_not_contains "$out" "NOT verbatim: Rule one" "R4: a paragraph moved verbatim into the appendix passes"
assert_contains "$out" "SUMMARY-MISS lost_ident -> CLAUDE-APPENDIX.md" "R5: a Long form summary citing an identifier its target lacks is a miss"
assert_not_contains "$out" "SUMMARY-MISS kept_ident" "R6: an identifier the target holds is not"
assert_contains "$out" "alpha: 2 files, 4 paragraphs, 2 verbatim, 1 line-verbatim, 1 NOT verbatim" "R7: the summary line counts them"
printf '# allow list\n\nRule two: a worker never edits the plugin copy\n' > "$T/allow.txt"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" --allow "$T/allow.txt" 2>&1)" || rc=$?
assert_eq "$rc" "1" "R8: allowing the paragraph still fails while a summary identifier is missing"
( cd "$T/alpha" && printf '# Appendix\n\n## Deploys\n\nkept_ident and lost_ident live here.\n\n%s\n' "$P1" > CLAUDE-APPENDIX.md && git add -A && git commit -qm fix ) >/dev/null 2>&1
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" --allow "$T/allow.txt" 2>&1)" || rc=$?
assert_eq "$rc" "0" "R9: an allowed paragraph and a satisfied summary exit 0"
assert_contains "$out" "NOT verbatim (allowed)" "R10: the allowed paragraph is still printed as allowed"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" 2>&1)" || rc=$?
assert_eq "$rc" "1" "R11: without --allow the same state still fails"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" --allow "$T/nosuch" 2>&1)" || rc=$?
assert_eq "$rc" "1" "R12: a missing allow file is refused"
printf '# alpha\n' > "$T/alpha/CLAUDE.md"; printf '# Appendix\n' > "$T/alpha/CLAUDE-APPENDIX.md"
( cd "$T/alpha" && git add -A && git commit -qm gutted ) >/dev/null 2>&1
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE" --allow "$T/allow.txt" 2>&1)" || rc=$?
assert_eq "$rc" "1" "R13: a paragraph deleted outright fails"
assert_contains "$out" "GONE" "R14: and its line is reported GONE, with no close match to diff against"
# An allow line copied from the audit's own output must match the paragraph it was printed from,
# even when that paragraph spans lines and holds runs of spaces (a code block).
CB="$(printf '```bash\nnpm install\nnpm run dev                  # watch mode, port 3080, for the whole local stack\n```')"
( cd "$T/alpha" && printf '# alpha\n\n%s\n' "$CB" > CLAUDE.md && git add -A && git commit -qm codeblock ) >/dev/null 2>&1
BASE2="$(git -C "$T/alpha" rev-parse HEAD)"
( cd "$T/alpha" && printf '# alpha\n' > CLAUDE.md && git add -A && git commit -qm dropped ) >/dev/null 2>&1
out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE2" 2>&1)" || true
grep '^NOT verbatim: ' <<< "$out" | sed 's/^NOT verbatim: //' | cut -c1-60 > "$T/allow2.txt"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base "$BASE2" --allow "$T/allow2.txt" 2>&1)" || rc=$?
assert_eq "$rc" "0" "R15: an excerpt copied from the audit's own output allows a multi-line paragraph with runs of spaces"
assert_contains "$out" 'NOT verbatim (allowed): ```bash npm install npm run dev # watch mode' "R16: the excerpt is printed with its whitespace normalised"
rm -rf "$T"

# ── S: --preflight names what a new CLAUDE.md would trip ───────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"
mkdir -p "$T/alpha/.github/workflows" "$T/alpha/src" "$T/alpha/scripts" "$T/web/docs"
cat > "$T/alpha/.github/workflows/ci.yml" <<'YML'
name: ci
on:
  push:
    paths:
      - 'src/**'
  pull_request:
    paths:
      - 'src/**'
      - '!**/*.md'
YML
cat > "$T/alpha/.github/workflows/lint.yml" <<'YML'
name: lint
on:
  push:
    paths: ['docs/**']
YML
printf 'package src\n\nimport "embed"\n\n//go:embed src/*\nvar fs embed.FS\n' > "$T/alpha/main.go"
printf '#!/usr/bin/env bash\ngit diff --name-only origin/main -- src/\n' > "$T/alpha/scripts/drift.sh"
printf '#!/usr/bin/env bash\ngit diff --name-only origin/main -- docs/ %s\n' "':(exclude)*.md'" > "$T/alpha/scripts/safe-drift.sh"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --preflight alpha/src/CLAUDE.md 2>&1)" || rc=$?
assert_eq "$rc" "0" "S1: --preflight is report-only and exits 0"
assert_contains "$out" "ci.yml: paths filter src/**" "S2: a workflow paths filter that matches is flagged"
assert_contains "$out" "go:embed alpha/main.go:5 pattern 'src/*'" "S3: a go:embed glob that could match is flagged"
assert_contains "$out" "alpha/scripts/drift.sh:2" "S4: a change-detection script with a pathspec is flagged"
assert_not_contains "$out" "safe-drift.sh" "S5: one that excludes *.md is not"
assert_not_contains "$out" "lint.yml" "S6: a workflow whose filter does not match is not"
assert_not_contains "$out" "clear" "S7: a path that trips something never prints clear"
assert_contains "$(grep 'ci.yml' <<<"$out")" "md exclusion: yes" "S8: the negated **/*.md pattern in the filter counts as an exclusion"
sed -i.bak '/!\*\*\/\*.md/d' "$T/alpha/.github/workflows/ci.yml"
out="$(GOVERN_WS_ROOT="$T" bash "$CT" --preflight alpha/src/CLAUDE.md 2>&1)"
assert_contains "$(grep 'ci.yml' <<<"$out")" "md exclusion: none" "S9: without it the filter has no md exclusion"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --preflight web/docs/CLAUDE.md 2>&1)" || rc=$?
assert_eq "$out" "clear" "S10: a path in a repo with nothing to trip prints clear"
mkdir -p "$T/alpha/app/x"
printf 'module.exports = { pageExtensions: ["tsx", "md"] }\n' > "$T/alpha/next.config.js"
out="$(GOVERN_WS_ROOT="$T" bash "$CT" --preflight alpha/app/x/CLAUDE.md 2>&1)"
assert_contains "$out" "next alpha/next.config.js: pageExtensions" "S11: a Next.js pageExtensions config under app/ is flagged"
rm -rf "$T"

# ── T: --audit --dir reads the tree that holds the change ──────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"; WT="$(mktemp -d)"
RULE='Never run `git reset --hard` here.'
( cd "$T/alpha" && git init -q -b main && mkdir -p sub \
  && printf '# alpha\n\n## Git\n%s\n\nKeep the lockfile.\n' "$RULE" > CLAUDE.md \
  && printf '# sub: rules\n\nNested rule.\n' > sub/CLAUDE.md && git add -A && git commit -qm base \
  && git worktree add -q -b change "$WT/alpha" ) >/dev/null 2>&1
audit_wt() { rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --dir "$WT" --base main 2>&1)" || rc=$?; }
audit_wt
assert_eq "$rc" "1" "T1: a tree with no change is refused"
assert_contains "$out" "nothing changed: is this the right folder?" "T2: and says why"
printf '# alpha\n\n## Git\n\nKeep the lockfile.\n' > "$WT/alpha/CLAUDE.md"
audit_wt
assert_eq "$rc" "1" "T3: a rule removed only in the worktree fails the audit"
assert_contains "$out" "NOT verbatim: $RULE" "T4: a short rule directly under a heading is named"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --base main 2>&1)" || rc=$?
assert_contains "$out" "nothing changed" "T5: without --dir the untouched main checkout is refused, not passed"
printf '# alpha\n\n## Git\n\nUnless asked: %s\n\nKeep the lockfile.\n' "$RULE" > "$WT/alpha/CLAUDE.md"
audit_wt
assert_eq "$rc" "1" "T6: a short rule found only inside a longer line does not count"
printf '# alpha\n\n## Git\n\n- %s\n- Keep the lockfile.\n' "$RULE" > "$WT/alpha/CLAUDE.md"
audit_wt
assert_eq "$rc" "0" "T7: a short rule kept as a whole bullet counts"
git -C "$WT/alpha" show main:CLAUDE.md > "$WT/alpha/CLAUDE.md"
printf '# sub: rules\n\nNested rule.\n\nAnother nested rule.\n' > "$WT/alpha/sub/CLAUDE.md"
audit_wt
assert_eq "$rc" "0" "T8: a change to nested files alone is a change"
rc=0; out="$(GOVERN_WS_ROOT="$T" bash "$CT" --audit alpha --dir "$WT/alpha" --base main 2>&1)" || rc=$?
assert_contains "$out" "no checkout of 'alpha'" "T9: --dir pointing at the repo itself is refused"
# A `#` line in a code fence is code, and a short line of a long paragraph is matched whole too.
LONG='A long first line of a wrapped paragraph that runs well past the short limit for matching.'
( cd "$T/alpha" && printf '# alpha\n\n```sh\n# set up\n```\n\nDo not push.\n%s\n' "$LONG" > CLAUDE.md \
  && git add -A && git commit -qm fence ) >/dev/null 2>&1
printf '# alpha\n\n```sh\n```\n\nDo not push. Unless you want to.\n%s\n' "$LONG" > "$WT/alpha/CLAUDE.md"
audit_wt
assert_contains "$out" "line: # set up" "T10: a comment inside a fence is checked, not read as a heading"
assert_contains "$out" "line: Do not push." "T11: a short line inside a long paragraph needs a whole line"
rm -rf "$T" "$WT"

# ── U: --apply moves a rule whole and keeps the file's mode ────────────────────────────────────
T="$(mktemp -d)"; mk_ws "$T"
printf '# ws\n\n- apply rule about `alpha/lib/real.sh`.\n\n  Exception: not on Fridays.\n\n  ```sh\nmake release\n  ```\n\n  After the fence.\n\nNext paragraph stays.\n' > "$T/CLAUDE.md"
chmod 644 "$T/CLAUDE.md"
GOVERN_WS_ROOT="$T" SHIPLOOP_CLAUDEMD_MAX_CHARS=10 bash "$CT" >/dev/null 2>&1 || true
h="$(grep -oE '[0-9a-f]{64}' "$T/governor/claudemd-trim-proposals.md" | head -n 1)"
rc=0; GOVERN_WS_ROOT="$T" bash "$CT" --apply "$h" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "0" "U1: --apply succeeds"
assert_eq "$(cat "$T/CLAUDE.md")" "$(printf '# ws\n\nNext paragraph stays.')" "U2: the exception and the fence leave with their rule"
assert_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$(printf 'real.sh`.\n\n  Exception: not on Fridays.\n\n  ```sh\nmake release\n  ```\n\n  After the fence.')" "U3: and land together"
f="$(find "$T/CLAUDE.md" -perm 644 | grep -c .)" || true
assert_eq "$f" "1" "U4: CLAUDE.md keeps its mode"
rm -rf "$T"

assert_done
