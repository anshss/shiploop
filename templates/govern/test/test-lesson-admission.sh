#!/usr/bin/env bash
# Regression for the always-on context ratchet gates in lesson-route.sh.
#
# The problem these encode: promotion into root CLAUDE.md is automatic, removal is a human noticing.
# GOVERN_LESSON_MAX_CHARS caps how BIG one lesson may be; nothing caps how MANY. The three gates
# below add an admission test and an eviction. GOVERN_LESSON_SINK still SHIPS INERT (default
# behaviour is byte-for-byte what it was before this change). GOVERN_LESSON_EVICT
# no longer ships inert: it defaults ON, so this file asserts the NEW default (forced eviction at
# budget) as hard as the kill switch that restores the old always-insert behaviour.
#
# Covered:
#   - defaults, under budget: a lesson still lands in CLAUDE.md, appendix untouched (EVICT is a
#     no-op below budget)
#   - defaults, at/over budget WITH a matching .evicts: the named entry is displaced, lesson lands
#     in CLAUDE.md (no GOVERN_LESSON_EVICT set: this IS the new default)
#   - defaults, at/over budget with NO .evicts: the lesson is demoted to CLAUDE-APPENDIX.md in full
#     and CLAUDE.md is unchanged (no GOVERN_LESSON_EVICT set: this IS the new default)
#   - GOVERN_LESSON_EVICT=0: restores the OLD always-insert-into-CLAUDE.md behaviour, even over budget
#   - GOVERN_LESSON_SINK=appendix: unclaimed lesson -> appendix ONLY (nothing in CLAUDE.md)
#   - GOVERN_LESSON_SINK=appendix: a complete always-on claim (alwaysOn+frequency+reversibility)
#     still takes the CLAUDE.md slot; a PARTIAL claim does not
#   - GOVERN_LESSON_EVICT=1 (explicit) under budget: no eviction demanded
#   - GOVERN_LESSON_EVICT=1 (explicit) at budget WITHOUT .evicts -> appendix, incumbent untouched
#   - GOVERN_LESSON_EVICT=1 (explicit) at budget WITH a matching .evicts -> incumbent REMOVED,
#     lesson promoted
#   - .evicts that matches zero or many lines is a refusal, never a guess
#   - no CLAUDE-APPENDIX.md present: every gate is skipped (a lesson is never lost)
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
BK="$DIR/../lesson-route.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not present"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"
mkdir -p "$T/queue" "$T/governor" "$T/logs/govern" 2>/dev/null || true

mk_ws_stub "$T"
mkdir -p "$T/governor"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

LESSON='Never mutate an open PR with gh pr edit — it fails silently.'

mk_tickets() { cat > "$T/queue/tickets.md" <<'EOF'
# Tickets

## #9 — gh pr edit silently no-ops

**Severity:** Medium

body

---
EOF
}

# A CLAUDE.md with two distinguishable incumbents: a bullet rule (with an indented continuation)
# and a `##` section. Both are eviction targets of different shapes.
mk_claude() { cat > "$T/CLAUDE.md" <<'EOF'
# <workspace>

## Anti-patterns

- INCUMBENT_BULLET — the weakest incumbent rule.
  continuation line that belongs to the bullet
- KEEPER_BULLET — must survive every eviction.

## INCUMBENT_SECTION

section body that must go with its heading

## KEEPER_SECTION

keeper body
EOF
}

reset_ws() { # [with-appendix]
  mk_tickets
  mk_claude
  if [[ "${1:-yes}" == "yes" ]]; then printf '# Appendix\n' > "$T/CLAUDE-APPENDIX.md"
  else rm -f "$T/CLAUDE-APPENDIX.md"; fi
  ( cd "$T" && git add -A && git commit -q -m reset >/dev/null 2>&1 || true )
}

# report builder: $1 = extra lessonPatch fields as a jq object expression (or 'null')
rpt() { # <extra-jq-object>
  jq -n --arg t "$LESSON" --argjson extra "$1" \
    '{status:"resolved",pr:{repo:"alpha",number:1},newTickets:[],
      lessonPatch:({file:"CLAUDE.md",anchor:null,text:$t} + $extra)}'
}

run() { # <report-json> <env-assignments...>  (a REFUSED landing exits 1 by design: tolerated here)
  local r="$1"; shift
  printf '%s' "$r" | env GOVERN_NO_PUSH=1 "$@" bash "$BK" 9 --title "gh pr edit silently no-ops" >/dev/null 2>/tmp/bk-log.$$ || true
}

# ── 1. DEFAULTS: GOVERN_LESSON_EVICT is ON by default ──────────────────
# 1a. UNDER budget: eviction is a no-op below budget, so this leg is unchanged from before this change.
reset_ws yes
run "$(rpt '{}')"
assert_contains "$(cat "$T/CLAUDE.md")" "$LESSON" "defaults, under budget: lesson still lands in CLAUDE.md (EVICT is a no-op below budget)"
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "defaults, under budget: appendix untouched"
assert_contains "$(cat "$T/CLAUDE.md")" "INCUMBENT_BULLET" "defaults, under budget: nothing is ever evicted"

# 1b. AT/OVER budget WITH a matching .evicts naming exactly one existing entry: that entry is
# displaced and the lesson lands in CLAUDE.md. No GOVERN_LESSON_EVICT set: this IS the new default.
reset_ws yes
run "$(rpt '{"evicts":"INCUMBENT_BULLET"}')" GOVERN_LESSON_BUDGET_CHARS=10
claude_now="$(cat "$T/CLAUDE.md")"
assert_contains     "$claude_now" "$LESSON"          "defaults, at budget + named incumbent: lesson promoted to CLAUDE.md"
assert_not_contains "$claude_now" "INCUMBENT_BULLET" "defaults, at budget + named incumbent: the named bullet is GONE"
assert_contains     "$claude_now" "KEEPER_BULLET"    "defaults, at budget + named incumbent: the neighbouring bullet survives"

# 1c. AT/OVER budget with NO .evicts: the lesson is demoted to CLAUDE-APPENDIX.md in full and
# CLAUDE.md is unchanged. No GOVERN_LESSON_EVICT set: this IS the new default.
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_BUDGET_CHARS=10
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"          "defaults, at budget, no .evicts: demoted to the appendix in full"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON"          "defaults, at budget, no .evicts: CLAUDE.md does not grow"
assert_contains     "$(cat "$T/CLAUDE.md")"          "INCUMBENT_BULLET" "defaults, at budget, no .evicts: incumbents untouched"

# 1d. Kill switch: GOVERN_LESSON_EVICT=0 restores the OLD always-insert-into-CLAUDE.md behaviour,
# even at/over budget.
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_EVICT=0 GOVERN_LESSON_BUDGET_CHARS=10
assert_contains     "$(cat "$T/CLAUDE.md")" "$LESSON"          "kill switch GOVERN_LESSON_EVICT=0: lesson lands in CLAUDE.md even over budget"
assert_contains     "$(cat "$T/CLAUDE.md")" "INCUMBENT_BULLET" "kill switch GOVERN_LESSON_EVICT=0: no eviction demanded"
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "kill switch GOVERN_LESSON_EVICT=0: appendix untouched"

# ── 2. SINK INVERSION: appendix is the default target ────────────────────────
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_SINK=appendix
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "sink=appendix: unclaimed lesson lands in the appendix"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON" "sink=appendix: nothing inserted into always-on CLAUDE.md"
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "gh pr edit silently no-ops" "sink=appendix: appendix heading derived from the ticket title"
assert_eq "$(cd "$T" && git status --porcelain CLAUDE.md CLAUDE-APPENDIX.md | wc -l | tr -d ' ')" "0" \
  "sink=appendix: the appendix write is committed, not left dirty"

# a COMPLETE always-on claim buys the always-on slot back
reset_ws yes
run "$(rpt '{"alwaysOn":true,"frequency":"every multi-repo PR pair, ~weekly","reversibility":"silent: gh reports success and the base is unchanged"}')" \
    GOVERN_LESSON_SINK=appendix
assert_contains     "$(cat "$T/CLAUDE.md")"          "$LESSON" "sink=appendix + full claim: takes the always-on slot"
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "sink=appendix + full claim: not double-written to the appendix"

# a PARTIAL claim (severity stated, frequency missing) does NOT
reset_ws yes
run "$(rpt '{"alwaysOn":true,"reversibility":"silent failure"}')" GOVERN_LESSON_SINK=appendix
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "sink=appendix + partial claim (no .frequency): demoted to the appendix"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON" "sink=appendix + partial claim: kept out of CLAUDE.md"

# ── 4. FORCED EVICTION ───────────────────────────────────────────────────────
# 4a. UNDER budget: no eviction demanded, unchanged behaviour.
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=100000
assert_contains "$(cat "$T/CLAUDE.md")" "$LESSON"           "evict under budget: lesson promoted normally"
assert_contains "$(cat "$T/CLAUDE.md")" "INCUMBENT_BULLET"  "evict under budget: no eviction demanded"

# 4b. AT budget WITHOUT .evicts: demoted; the file does NOT grow and no incumbent is harmed.
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"          "evict at budget, no .evicts: demoted to the appendix"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON"          "evict at budget, no .evicts: CLAUDE.md does not grow"
assert_contains     "$(cat "$T/CLAUDE.md")"          "INCUMBENT_BULLET" "evict at budget, no .evicts: incumbents untouched"

# 4c. AT budget WITH a matching .evicts (bullet rule): incumbent removed, lesson promoted.
reset_ws yes
run "$(rpt '{"evicts":"INCUMBENT_BULLET"}')" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
claude_now="$(cat "$T/CLAUDE.md")"
assert_contains     "$claude_now" "$LESSON"          "evict at budget + named incumbent: lesson promoted to CLAUDE.md"
assert_not_contains "$claude_now" "INCUMBENT_BULLET" "evict at budget + named incumbent: the named bullet is GONE"
assert_not_contains "$claude_now" "continuation line that belongs to the bullet" \
  "evict: the bullet's indented continuation goes with it"
assert_contains     "$claude_now" "KEEPER_BULLET"    "evict: the neighbouring bullet survives"
assert_contains     "$claude_now" "KEEPER_SECTION"   "evict: unrelated sections survive"

# 4d. AT budget WITH .evicts naming a heading: refused. A heading stands for its whole section, so the
# lesson goes to the appendix and CLAUDE.md does not change by a byte.
reset_ws yes
before="$(cat "$T/CLAUDE.md")"
for h in "## INCUMBENT_SECTION" "INCUMBENT_SECTION" "## Anti-patterns"; do
  reset_ws yes
  run "$(rpt "{\"evicts\":\"$h\"}")" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
  assert_eq       "$(cat "$T/CLAUDE.md")" "$before"          "evict heading '$h': CLAUDE.md is unchanged"
  assert_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "evict heading '$h': the lesson goes to the appendix"
done

# 4g. The entry goes whole: lines wrapped flush left, and everything nested under a bullet. A name may
# span the wrap, and a name found in a nested bullet takes that bullet alone.
WRAPPED='# <workspace>

## Rules

1. **First rule.** It wraps
flush left onto WRAP_TAIL here.
2. **Second rule** stays.
   - NESTED_ONE goes alone
     with its wrap
   - NESTED_TWO stays

A paragraph rule that
wraps over PARA_TAIL lines.

| TABLE_ROW | a |

Last paragraph.'
evict() { # <evicts> -> CLAUDE.md afterwards, without the lesson
  reset_ws yes; printf '%s\n' "$WRAPPED" > "$T/CLAUDE.md"
  ( cd "$T" && git add -A && git commit -q -m wrapped >/dev/null 2>&1 || true )
  run "$(jq -cn --arg e "$1" '{evicts:$e}' | { read -r x; rpt "$x"; })" GOVERN_LESSON_BUDGET_CHARS=10
  now="$(grep -vF "$LESSON" "$T/CLAUDE.md")"
}
evict "It wraps flush left onto WRAP_TAIL"
assert_not_contains "$now" "First rule"   "evict across a wrap: the first line goes"
assert_not_contains "$now" "WRAP_TAIL"    "evict across a wrap: the flush-left wrapped line goes too"
assert_contains     "$now" "Second rule"  "evict across a wrap: the next bullet stays"
evict "NESTED_ONE"
assert_not_contains "$now" "with its wrap" "evict a nested bullet: it goes with its wrapped line"
assert_contains     "$now" "Second rule"   "evict a nested bullet: its parent stays"
assert_contains     "$now" "NESTED_TWO"    "evict a nested bullet: its sibling stays"
evict "Second rule"
assert_not_contains "$now" "NESTED_"       "evict a bullet: what is nested under it goes with it"
assert_contains     "$now" "A paragraph rule" "evict a bullet: the paragraph after it stays"
evict "PARA_TAIL"
assert_not_contains "$now" "A paragraph rule" "evict a paragraph: every wrapped line goes"
assert_contains     "$now" "Last paragraph"   "evict a paragraph: the next one stays"
evict "TABLE_ROW"
assert_eq "$(cat "$T/CLAUDE.md")" "$WRAPPED" "evict a table row: refused, nothing changes"

# 4e. .evicts naming something absent -> refusal (demote), never a silent no-op promotion.
reset_ws yes
run "$(rpt '{"evicts":"NO_SUCH_RULE_ANYWHERE"}')" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"          "evict: unmatched .evicts is a refusal -> appendix"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON"          "evict: unmatched .evicts does not grow CLAUDE.md"
assert_contains     "$(cat "$T/CLAUDE.md")"          "INCUMBENT_BULLET" "evict: unmatched .evicts deletes nothing"

# 4f. .evicts matching MANY lines -> refusal (never guess which one).
reset_ws yes
run "$(rpt '{"evicts":"KEEPER"}')" GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
claude_now="$(cat "$T/CLAUDE.md")"
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"        "evict: ambiguous .evicts (2 matches) is a refusal -> appendix"
assert_contains     "$claude_now" "KEEPER_BULLET"                     "evict: ambiguous .evicts deletes neither match (bullet)"
assert_contains     "$claude_now" "KEEPER_SECTION"                    "evict: ambiguous .evicts deletes neither match (section)"

# ── 5. NO APPENDIX PRESENT: every gate is skipped — a lesson is never lost ───
reset_ws no
run "$(rpt '{}')" GOVERN_LESSON_SINK=appendix GOVERN_LESSON_EVICT=1 GOVERN_LESSON_BUDGET_CHARS=10
assert_contains "$(cat "$T/CLAUDE.md")" "$LESSON" "no appendix on disk: all gates skipped, lesson still lands (never lost)"
assert_eq "$(test -f "$T/CLAUDE-APPENDIX.md" && echo y || echo n)" "n" "no appendix on disk: none conjured up"

# ── 6. RUNG ROUTING (always on, no flag): rung="appendix" is honored ─────────
# The placement gate runs first; with no sub-repo path signal in the text there is nothing to
# redirect on, and an explicit rung="appendix" is the author's routing decision, so the lesson
# lands in CLAUDE-APPENDIX.md instead of defaulting into the always-on root file.
reset_ws yes
run "$(rpt '{"rung":"appendix"}')"
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"          "rung=appendix: routes to CLAUDE-APPENDIX.md"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON"          "rung=appendix: root CLAUDE.md does not grow"
assert_contains     "$(cat "$T/CLAUDE.md")"          "INCUMBENT_BULLET" "rung=appendix: incumbents untouched"
assert_contains     "$(cat /tmp/bk-log.$$)" "durable-but-reference knowledge routes to the appendix" "rung=appendix: routing logged"

# the no-rung baseline is unchanged: the same patch shape without a rung still lands in CLAUDE.md
reset_ws yes
run "$(rpt '{}')"
assert_contains     "$(cat "$T/CLAUDE.md")" "$LESSON" "no rung: baseline unchanged, lesson lands in CLAUDE.md"
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "no rung: appendix untouched"

# an explicit file: CLAUDE-APPENDIX.md is honored under budget (lands exactly where it names)
reset_ws yes
run "$(rpt '{"file":"CLAUDE-APPENDIX.md"}')"
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "explicit appendix file under budget: honored, lesson lands there"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON" "explicit appendix file under budget: root untouched"

# ── 7. APPENDIX BUDGET IS ENFORCEMENT when the appendix is the patch's own destination ──
# 7a. explicit file + at/over budget + NO evicts: the landing REFUSES (nothing lands anywhere,
# the appendix does not grow) and the refusal names the budget numbers.
reset_ws yes
run "$(rpt '{"file":"CLAUDE-APPENDIX.md"}')" GOVERN_LESSON_BUDGET_CHARS=10
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "appendix over budget, no evicts: REFUSED, appendix unchanged"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON" "appendix over budget, no evicts: nothing falls back to root"
assert_contains     "$(cat /tmp/bk-log.$$)" "REFUSED" "appendix over budget, no evicts: refusal logged"
assert_contains     "$(cat /tmp/bk-log.$$)" "11 + ${#LESSON} chars > 10" "appendix over budget, no evicts: refusal carries the budget numbers (current, budget, patch size)"

# 7b. same shape WITH a usable .evicts: the named appendix incumbent is displaced, lesson lands.
reset_ws yes
printf '# Appendix\n\n- OLD_APPENDIX_RULE: weakest appendix incumbent.\n' > "$T/CLAUDE-APPENDIX.md"
( cd "$T" && git add -A && git commit -q -m pad >/dev/null 2>&1 || true )
run "$(rpt '{"file":"CLAUDE-APPENDIX.md","evicts":"OLD_APPENDIX_RULE"}')" GOVERN_LESSON_BUDGET_CHARS=10
assert_contains     "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON"           "appendix over budget + named eviction: lesson lands in the appendix"
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "OLD_APPENDIX_RULE" "appendix over budget + named eviction: the named incumbent is evicted"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON"           "appendix over budget + named eviction: root untouched"

# 7c. rung-routed (no explicit file) into an at/over-budget appendix without evicts: refuses too.
# CLAUDE.md stays under this budget so only the rung routing puts the appendix in play.
reset_ws yes
printf '# Appendix\n\n%s\n' "$(head -c 500 /dev/zero | tr '\0' 'x')" > "$T/CLAUDE-APPENDIX.md"
( cd "$T" && git add -A && git commit -q -m pad >/dev/null 2>&1 || true )
run "$(rpt '{"rung":"appendix"}')" GOVERN_LESSON_BUDGET_CHARS=400
assert_not_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "rung-routed appendix over budget, no evicts: REFUSED, appendix unchanged"
assert_not_contains "$(cat "$T/CLAUDE.md")"          "$LESSON" "rung-routed appendix over budget, no evicts: nothing falls back to root"
assert_contains     "$(cat /tmp/bk-log.$$)" "REFUSED" "rung-routed appendix over budget: refusal logged"

# ── 8. gates' own DEMOTIONS still land in the appendix unconditionally (never lose a lesson) ──
# sink inversion demoting into an at/over-budget appendix keeps the old append-anyway fallback.
reset_ws yes
run "$(rpt '{}')" GOVERN_LESSON_SINK=appendix GOVERN_LESSON_BUDGET_CHARS=10
assert_contains "$(cat "$T/CLAUDE-APPENDIX.md")" "$LESSON" "sink demotion into an over-budget appendix: still lands (never lost)"

rm -f /tmp/bk-log.$$
# ── 9. off main, and when git refuses the commit ─────────────────────────────────────────────────
reset_ws yes
( cd "$T" && git checkout -q -b feature )
rc=0; rpt '{}' | GOVERN_NO_PUSH=1 bash "$BK" 9 >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "18" "on a branch: exit 18"
assert_not_contains "$(cat "$T/CLAUDE.md")" "$LESSON" "on a branch: nothing is written"
( cd "$T" && git checkout -q main )
reset_ws yes
mkdir -p "$T/.git/hooks"; git -C "$T" config core.hooksPath "$T/.git/hooks"
printf '#!/bin/sh\nexit 1\n' > "$T/.git/hooks/pre-commit"; chmod +x "$T/.git/hooks/pre-commit"
rc=0; out="$(rpt '{}' | GOVERN_NO_PUSH=1 bash "$BK" 9 2>&1)" || rc=$?
assert_eq "$rc" "19" "a failing pre-commit hook: exit 19"
assert_contains "$out" "NOT committed" "...saying so"
assert_not_contains "$out" "lesson routed" "...and no success line"
rm "$T/.git/hooks/pre-commit"

assert_done
