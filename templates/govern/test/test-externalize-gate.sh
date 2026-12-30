#!/usr/bin/env bash
# Externalization review gate — END-TO-END disposition wiring through escalations-apply-answers.sh:
# stage → operator answers the questionnaire (writing the Answer/Disposition fields directly, the
# same two fields govern::file_open_escalation stubs and escalations-apply-answers.sh reads back) →
# apply-answers dispatches the review-gate disposition. Three scenarios (approve-all / move-back /
# decide-later) each in a fresh sandbox, gh stubbed on PATH (no network). Scenario A ALSO carries a
# generic do-the-work escalation to prove the kind-gated review tokens do NOT regress the ordinary
# lifecycle.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
APPLY="$DIR/../escalations-apply-answers.sh"
STAGE="$DIR/../externalize-low-tickets.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed"; exit 0; }

# Write the operator's Answer + Disposition fields directly into the named `### #N` entry while it
# sits under "## Open", anchored on the same section/block scan escalations-apply-answers.sh's own
# reader uses, so an entry already moved to "## Resolved" is never touched.
record_answer() { # <escalations-file> <N> <answer> <disposition>
  local f="$1" n="$2" ans="$3" disp="$4" tmp
  tmp="$(mktemp)"
  awk -v n="$n" -v ans="$ans" -v disp="$disp" '
    BEGIN { section=""; in_block=0 }
    /^## Open/     { section="open"; print; next }
    /^## Resolved/ { section="resolved"; in_block=0; print; next }
    /^### +#/ {
      m=$0; sub(/^### +#/,"",m); sub(/[^0-9].*/,"",m)
      in_block = (section=="open" && m==n) ? 1 : 0
      print; next
    }
    in_block && /^- \*\*Answer:\*\*/      { print "- **Answer:** " ans; next }
    in_block && /^- \*\*Disposition:\*\*/ { print "- **Disposition:** " disp; next }
    { print }
  ' "$f" > "$tmp" && mv "$tmp" "$f"
}

# Build a hermetic sandbox: git repo + workspace stub (REPOS incl. 'foo') + gh stub. Echoes the env
# array on stdout via a global; sets GH_CALLS/GH_COUNT for the caller.
setup_sandbox() { # <root>
  local T="$1"
  mkdir -p "$T/bin" "$T/scripts/lib" "$T/queue"
  ( cd "$T" && git init -q && git config user.email t@t && git config user.name t )
  cat > "$T/scripts/lib/workspace.sh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
META_ROOT="\${META_ROOT:-$T}"
GITHUB_ORG="acme"
REPOS=(foo foo-website web)
GOVERN_MERGE_REPOS=""
GOVERN_LOCAL_FIRST_REPOS=""
WORKTREE_BASE="$T/wt"
wsp_is_merge_repo() { return 1; }
wsp_is_local_first_repo() { return 1; }
wsp_repo_slug() { printf '%s/%s' "\$GITHUB_ORG" "\$1"; }
wsp_repo_localdir() { printf '%s/%s' "\$META_ROOT" "\$1"; }
EOF
  cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "label" && "$2" == "list" ]]; then printf '%s\n' "good first issue" "help wanted" "enhancement"; exit 0; fi
printf 'CALL\n' >> "$GH_COUNT"; printf '%s\n' "$*" >> "$GH_CALLS"
echo "https://github.com/acme/foo/issues/999"
EOF
  chmod +x "$T/bin/gh"
  mkdir -p "$T/governor"
  printf '# Escalations\n\n## Open\n\n## Resolved\n' > "$T/governor/escalations.md"
  ENVV=(
    GOVERN_WS_ROOT="$T"
    GOVERN_EXTERNALIZE_REPO="acme/foo"
    GOVERN_EXTERNALIZE_SUBREPO="foo"
    GOVERN_EXTERNALIZE_LANE=1
    GOVERN_NO_PUSH=1
    PATH="$T/bin:$PATH"
  )
  export GH_CALLS="$T/gh-calls.log" GH_COUNT="$T/gh-count.log"
  : > "$GH_CALLS"; : > "$GH_COUNT"
}

# The scripts under test refuse a queue file with uncommitted changes, so fixtures are committed first.
commit_fixtures() { ( cd "$1" && git add -A >/dev/null 2>&1 && git commit -qm fixtures >/dev/null 2>&1 ) || true; }

two_foo_tickets() { # writes #10 + #11 (Low foo, eligible)
  cat > "$1/queue/tickets.md" <<'EOF'
# Tickets
---
## #10 — low foo alpha

**Severity:** Low — minor.
**Where:** `foo` sub-repo — `foo/a.py`
**Observed:** small a.
---
## #11 — low foo beta

**Severity:** Low — minor.
**Where:** `foo` sub-repo — `foo/b.py`
**Observed:** small b.
---
EOF
}

# ══════════════════════════ Scenario A — approve-all (+ generic co-escalation regression) ══════════
TA="$(mktemp -d)"; trap 'rm -rf "$TA"' EXIT
mkdir -p "$TA/queue" "$TA/governor" 2>/dev/null || true
setup_sandbox "$TA"; ENVA=("${ENVV[@]}")
two_foo_tickets "$TA"
# A generic (non-externalize) High ticket #20 with a do-the-work escalation — NOT eligible for staging.
cat >> "$TA/queue/tickets.md" <<'EOF'
## #20 — generic high bug

**Severity:** High — real.
**Where:** `foo` sub-repo — `foo/c.py`
body twenty
---
EOF
# Stage the two Low foo tickets → questionnaire (anchor #10).
commit_fixtures "$TA"
env "${ENVA[@]}" bash "$STAGE" >/dev/null 2>&1
assert_eq "$(grep -cE '^## #1[01] ' "$TA/queue/tickets-externalize-review.md")" "2" "A: staging moved #10 + #11 into the review queue"
assert_eq "$(grep -cF '**Kind:** externalize-review' "$TA/governor/escalations.md")" "1" "A: one externalize-review questionnaire filed (anchor #10)"
# File the GENERIC do-the-work escalation for #20 (separate from the review gate).
env "${ENVA[@]}" bash -c 'source "'"$DIR"'/../lib/common.sh"; govern::file_open_escalation 20 "generic high bug" "needs retry" "retry?" "do-the-work|defer"' >/dev/null 2>&1
# Operator answers BOTH: #10 approve-all, #20 do-the-work.
record_answer "$TA/governor/escalations.md" 10 "approve-all" "approve-all"
record_answer "$TA/governor/escalations.md" 20 "yes retry it" "do-the-work"
# Apply.
outA="$(env "${ENVA[@]}" bash "$APPLY" 2>&1)"
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "2" "A: approve-all filed BOTH staged tickets as public issues (2 gh calls)"
assert_contains "$(cat "$TA/queue/externalized.md")" "#10 — low foo alpha" "A: ledger records #10"
assert_contains "$(cat "$TA/queue/externalized.md")" "#11 — low foo beta" "A: ledger records #11"
assert_eq "$(grep -cE '^## #1[01] ' "$TA/queue/tickets-externalize-review.md")" "0" "A: both tickets removed from the review queue after filing"
assert_contains "$outA" "externalized 1" "A: apply summary counts the externalize disposition"
# REGRESSION: the generic do-the-work escalation is STILL processed alongside the review gate.
assert_contains "$outA" "un-parked 1" "A (REGRESSION): the generic do-the-work lifecycle still runs (un-parked 1) — kind-gate did not break it"
assert_contains "$(cat "$TA/queue/tickets.md")" "## #20 " "A (REGRESSION): un-parked #20 remains in tickets.md"
assert_eq "$(grep -c '### #10' "$TA/governor/escalations.md")" "1" "A: the #10 questionnaire block still present (moved to Resolved)"
assert_contains "$(awk '/^## Resolved/{f=1} f' "$TA/governor/escalations.md")" "### #10" "A: #10 questionnaire moved under ## Resolved"

# ══════════════════════════ Scenario B — move-back:<id> (restore + never-flag; remainder re-nudged) ═
TB="$(mktemp -d)"; trap 'rm -rf "$TA" "$TB"' EXIT
mkdir -p "$TB/queue" "$TB/governor" 2>/dev/null || true
setup_sandbox "$TB"; ENVB=("${ENVV[@]}")
two_foo_tickets "$TB"
commit_fixtures "$TB"
env "${ENVB[@]}" bash "$STAGE" >/dev/null 2>&1
record_answer "$TB/governor/escalations.md" 10 "move these back: 10" "move-back:10"
env "${ENVB[@]}" bash "$APPLY" >/dev/null 2>&1
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "0" "B: move-back files NO public issue"
assert_eq "$(grep -cE '^## #10 ' "$TB/queue/tickets.md")" "1" "B: #10 returned to tickets.md"
assert_contains "$(cat "$TB/queue/tickets.md")" "**Externalize:** never" "B: #10 stamped Externalize: never"
assert_eq "$(grep -cE '^## #10 ' "$TB/queue/tickets-externalize-review.md")" "0" "B: #10 removed from the review queue"
assert_eq "$(grep -cE '^## #11 ' "$TB/queue/tickets-externalize-review.md")" "1" "B: #11 (not listed) STAYS staged"
# Re-stage: #10 is never-flagged (not re-staged); #11 still staged with no open questionnaire → re-nudge.
env "${ENVB[@]}" bash "$STAGE" >/dev/null 2>&1
assert_eq "$(grep -cE '^## #10 ' "$TB/queue/tickets-externalize-review.md")" "0" "B: never-flagged #10 is NOT re-staged"
assert_eq "$(awk '/^## Open/{f=1} /^## Resolved/{f=0} f' "$TB/governor/escalations.md" | grep -cF '**Kind:** externalize-review')" "1" "B: exactly ONE OPEN questionnaire re-nudges the remaining #11 (no duplicate)"

# ══════════════════════════ Scenario C — decide-later (stay staged; re-nudged; no duplicate) ═══════
TC="$(mktemp -d)"; trap 'rm -rf "$TA" "$TB" "$TC"' EXIT
mkdir -p "$TC/queue" "$TC/governor" 2>/dev/null || true
setup_sandbox "$TC"; ENVC=("${ENVV[@]}")
two_foo_tickets "$TC"
commit_fixtures "$TC"
env "${ENVC[@]}" bash "$STAGE" >/dev/null 2>&1
record_answer "$TC/governor/escalations.md" 10 "not now" "decide-later"
env "${ENVC[@]}" bash "$APPLY" >/dev/null 2>&1
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "0" "C: decide-later files NO public issue"
assert_eq "$(grep -cE '^## #1[01] ' "$TC/queue/tickets-externalize-review.md")" "2" "C: both tickets STAY staged"
assert_contains "$(awk '/^## Resolved/{f=1} f' "$TC/governor/escalations.md")" "### #10" "C: the answered questionnaire is Resolved"
assert_eq "$(awk '/^## Open/{f=1} /^## Resolved/{f=0} f' "$TC/governor/escalations.md" | grep -cF '**Kind:** externalize-review')" "0" "C: no OPEN externalize questionnaire remains right after decide-later"
# Next run re-stages: no new candidates, staged tickets remain, no open questionnaire → re-file exactly ONE.
env "${ENVC[@]}" bash "$STAGE" >/dev/null 2>&1
assert_eq "$(awk '/^## Open/{f=1} /^## Resolved/{f=0} f' "$TC/governor/escalations.md" | grep -cF '**Kind:** externalize-review')" "1" "C: decide-later re-nudges with exactly ONE fresh questionnaire (no duplicate)"


# ══════════════════════════ Scenario D: approval covers only what the question listed ═════════════
TD="$(mktemp -d)"; trap 'rm -rf "$TA" "$TB" "$TC" "$TD"' EXIT
mkdir -p "$TD/queue" "$TD/governor" 2>/dev/null || true
setup_sandbox "$TD"; ENVD=("${ENVV[@]}")
two_foo_tickets "$TD"
# A title carrying another ticket's number must not widen the approval.
sed 's/low foo beta/low foo beta, not #30/' "$TD/queue/tickets.md" > "$TD/t.tmp" && mv "$TD/t.tmp" "$TD/queue/tickets.md"
commit_fixtures "$TD"
env "${ENVD[@]}" bash "$STAGE" >/dev/null 2>&1
assert_contains "$(cat "$TD/governor/escalations.md")" $'\nTickets: 10,11\n' "D: the question stores the listed ids on their own line"
# A ticket becomes eligible and is staged after the question was asked.
printf '## #30 — low foo gamma\n\n**Severity:** Low — minor.\n**Where:** `foo` sub-repo — `foo/g.py`\n**Observed:** small g.\n---\n' >> "$TD/queue/tickets.md"
commit_fixtures "$TD"
env "${ENVD[@]}" bash "$STAGE" >/dev/null 2>&1
assert_eq "$(grep -cE '^## #30 ' "$TD/queue/tickets-externalize-review.md")" "1" "D: the later ticket is staged"
record_answer "$TD/governor/escalations.md" 10 "approve-all" "approve-all"
env "${ENVD[@]}" bash "$APPLY" >/dev/null 2>&1
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "1" "D: only the clean listed ticket is filed (#11's title is leak-guarded)"
assert_not_contains "$(cat "$GH_CALLS")" "low foo gamma" "D: a ticket added after the question is not filed"
assert_eq "$(grep -cE '^## #30 ' "$TD/queue/tickets-externalize-review.md")" "1" "D: it stays staged"
commit_fixtures "$TD"
env "${ENVD[@]}" bash "$STAGE" >/dev/null 2>&1
assert_contains "$(awk '/^## Open/{f=1} /^## Resolved/{f=0} f' "$TD/governor/escalations.md")" "Tickets: 11,30" "D: the next question lists it"

# --approve with no ids takes the open question; with none open it is a usage error.
: > "$GH_CALLS"; : > "$GH_COUNT"
printf '# Escalations\n\n## Open\n\n## Resolved\n' > "$TD/governor/escalations.md"
rc=0; out="$(env "${ENVD[@]}" bash "$STAGE" --approve 2>&1)" || rc=$?
assert_eq "$rc" "2" "D: --approve without ids and no open question is a usage error"
assert_contains "$out" "needs ticket ids" "D: ...saying what to pass"
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "0" "D: ...and files nothing"
rc=0; env "${ENVD[@]}" bash "$STAGE" --approve "30x" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" "2" "D: a malformed id list is a usage error"
env "${ENVD[@]}" bash "$STAGE" --approve 30 >/dev/null 2>&1
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "1" "D: explicit ids file exactly those"
assert_contains "$(cat "$GH_CALLS")" "low foo gamma" "D: ...the named one"

# A question with no Tickets line approves nothing and closes, so it gets asked again.
TE="$(mktemp -d)"; trap 'rm -rf "$TA" "$TB" "$TC" "$TD" "$TE"' EXIT
mkdir -p "$TE/queue" "$TE/governor" 2>/dev/null || true
setup_sandbox "$TE"; ENVE=("${ENVV[@]}")
two_foo_tickets "$TE"
commit_fixtures "$TE"
env "${ENVE[@]}" bash "$STAGE" >/dev/null 2>&1
grep -v '^Tickets: ' "$TE/governor/escalations.md" > "$TE/e.tmp" && mv "$TE/e.tmp" "$TE/governor/escalations.md"
commit_fixtures "$TE"
record_answer "$TE/governor/escalations.md" 10 "approve-all" "approve-all"
env "${ENVE[@]}" bash "$APPLY" >/dev/null 2>&1
assert_eq "$(wc -l < "$GH_COUNT" | tr -d ' ')" "0" "E: no listed ids, nothing filed"
assert_contains "$(awk '/^## Resolved/{f=1} f' "$TE/governor/escalations.md")" "### #10" "E: the list-less question is closed"
env "${ENVE[@]}" bash "$STAGE" >/dev/null 2>&1
assert_contains "$(cat "$TE/governor/escalations.md")" "Tickets: 10,11" "E: and asked again with the list"

assert_done
