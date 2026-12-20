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

assert_done
