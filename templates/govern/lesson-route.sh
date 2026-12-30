#!/usr/bin/env bash
# lesson-route.sh — apply a worker report's ROOT-level lessonPatch (its own entry point).
# Split out of land-resolution.sh, which keeps only the queue edit + resolve commit; resolve-ticket.sh
# calls THIS script right after that landing succeeds. Splitting means a lesson-routing failure
# surfaces as its own printed line in resolve's output (and a non-zero exit here), never a log line
# buried inside the bookkeep.
#
# Usage:  printf '%s' "$report" | lesson-route.sh <N> [--title "<ticket title>"]
#   stdin   the worker's JSON report (same shape land-resolution.sh consumes; only .lessonPatch is read).
#   <N>     the ticket number (names the appendix heading and the commit message).
#   --title the ticket's title, captured BEFORE the queue block was deleted (the block is gone by the
#           time this runs, so the caller passes it through; an empty title falls back to "lesson").
#
# A lessonPatch naming a SUB-REPO file (any `file` with a slash) rides the worker's own PR and is
# never touched here — this script handles ROOT-level files only (CLAUDE.md, CLAUDE-APPENDIX.md).
#
# Exit 0: routed (or nothing to do — no root-level lessonPatch). Exit 1: the lesson was REFUSED and
# did NOT land anywhere (at/over budget with no usable eviction); the caller must print that loudly.
# Exit 10: committed on local main, but the push failed. Exit 18: the checkout is not on main, nothing
# was written. Exit 19: git refused the commit; the lesson is in the named files, uncommitted.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Run from a linked worktree, work on the main checkout: its root files are the ones published.
GOVERN_USE_MAIN_CHECKOUT=1
source "$DIR/lib/common.sh"
govern::require jq

N="${1:?ticket number required}"; shift || true
ticket_title=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --title) ticket_title="${2:-}"; shift 2 ;;
    *) govern::die "usage: lesson-route.sh <N> [--title <title>]" ;;
  esac
done
report="$(cat)"

lp_file="$(printf '%s' "$report" | jq -r '.lessonPatch.file // empty' 2>/dev/null || true)"
if [[ -z "$lp_file" || "$lp_file" == */* ]]; then
  echo "lesson-route #$N: no root-level lessonPatch on the report (sub-repo lessons ride the worker's PR) — nothing to do"
  exit 0
fi
text="$(printf '%s' "$report" | jq -r '.lessonPatch.text')"
anchor="$(printf '%s' "$report" | jq -r '.lessonPatch.anchor // empty')"

# The queue edit + resolve commit already landed; this script writes the lesson file(s) and commits
# them as their own commit.
meta_root="$(govern::meta_root)"
target="$meta_root/$lp_file"
if [[ ! -f "$target" ]]; then
  echo "lesson-route #$N: lesson target $lp_file does not exist at the meta-repo root — refusing (a lesson is never created as a new root file)" >&2
  exit 1
fi
commit_dir="$(cd "$(dirname "$TICKETS_FILE")" 2>/dev/null && pwd || true)"
govern::assert_commit_dir "$commit_dir"
route_rc=0; govern::publish_guard "$commit_dir" || route_rc=$?
[[ "$route_rc" -eq 0 ]] || exit "$route_rc"
# The SAME bookkeep lock land-resolution.sh takes, held from before the first edit to the push: two
# drivers routing lessons (or one routing while another bookkeeps) must not interleave their
# read-modify-write of CLAUDE.md / CLAUDE-APPENDIX.md.
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"
govern::lock_acquire "$BK_LOCK" 60 300 \
  || govern::die "lesson-route #$N: bookkeep lock $BK_LOCK busy >60s ($(govern::lock_holder_desc "$BK_LOCK")); refusing to write the lesson without it. Nothing was written: re-run once the holder finishes."
trap 'govern::lock_release "$BK_LOCK"' EXIT
declare -a routed_files=()   # every file this routing staged; committed + pushed below.
landed=0

# ── Always-on context ratchet controls ────────────────────────────────────────────────────
# Promotion into root CLAUDE.md is AUTOMATIC; removal is a human noticing. That asymmetry is a
# ratchet: every individual promotion is defensible, and the aggregate is a permanent per-turn tax
# charged to every session forever. GOVERN_LESSON_MAX_CHARS (below) only caps how BIG one lesson may
# be and moves the overflow to the appendix — there is no admission test, no expiry.
#
# THE BAR IS FREQUENCY x SEVERITY, NEVER FREQUENCY ALONE. A ~350-600 byte entry is ~90-150 tokens
# re-sent across ~30 turns ≈ 270-450 effective tokens per session, charged to EVERY session. If a hit
# averts a ~5-turn wrong path (~20K tokens) the break-even is a ~2.3% hit rate — about 1 session in 44.
# That per-hit figure is an ASSUMPTION, not a measurement, and it dominates the arithmetic, which is
# exactly why severity has to multiply in: a rare but irreversible rule still pays (e.g. a `gh pr edit
# --base` that reports success while changing nothing).
#
# BLOAT AND ROT ARE DIFFERENT PROBLEMS. Bloat is cost — placement fixes it. Rot is wrongness —
# placement does NOTHING for it. Demoting a wrong line to the appendix moves it from "injected always"
# to "retrieved unpredictably, reviewed never", which makes the appendix a rot reservoir. Rot has
# exactly three fixes: be right, supersede in place, delete. None of them is a move. COROLLARY: if
# something cannot be made self-correcting and does not clear the bar, DELETE it rather than demote it.
#
# The two gates below add admission + eviction. GOVERN_LESSON_SINK SHIPS INERT (default is
# byte-for-byte the old behaviour); GOVERN_LESSON_EVICT ships ON by default (the ratchet is the
# point). Each is reverted by a single env var:
#
#   GOVERN_LESSON_SINK=claude-md|appendix        (default claude-md = today)
#       `appendix` inverts the default sink: CLAUDE-APPENDIX.md becomes the DEFAULT target and an
#       always-on CLAUDE.md slot becomes opt-in, requiring an explicit CLAIM in the patch —
#       `lessonPatch.alwaysOn: true` plus a non-empty `.frequency` (how often this fires) and a
#       non-empty `.reversibility` (what it costs when missed). Both halves of frequency x severity.
#       A lesson may claim the always-on rung only if it DECLARES `lessonPatch.rung: "always-on"`.
#       This is a gate on the SHAPE of what was submitted — no model call, no judgement, no new
#       `claude` invocation.
#
#   GOVERN_LESSON_EVICT=0|1                      (default 1 = on)
#       Forced eviction at budget: when the target is at/over GOVERN_LESSON_BUDGET_CHARS, a new
#       always-on line must NAME the entry it displaces (`lessonPatch.evicts`, text found in exactly
#       one paragraph or bullet of the target, which goes whole; a heading is never evicted). This is
#       the load-bearing item: it converts
#       "is this useful?" (always yes -> ratchet) into "is this more useful than the weakest
#       incumbent?" (a comparison -> steady state). No name, a heading, or a name matching zero/many entries: the
#       lesson goes to the appendix instead of growing the always-on file. Kill switch:
#       GOVERN_LESSON_EVICT=0 restores the old always-insert-into-CLAUDE.md behaviour.
#
#   GOVERN_LESSON_BUDGET_CHARS                   (default: $SHIPLOOP_CLAUDEMD_MAX_CHARS, else 14000)
#       The budget the eviction gate measures against — deliberately the SAME number the SessionStart
#       digest already warns on, so the warning and the gate can never disagree.
#
# Two behaviours that are ON by default (not gated behind a flag):
#
#   rung="appendix" is honored: a patch that declares lessonPatch.rung="appendix" and names the
#       default destination routes to CLAUDE-APPENDIX.md instead of defaulting into root CLAUDE.md.
#       The sub-repo redirect still wins (the text-based placement gate runs first), and an explicit
#       non-default `file` is still honored by landing exactly where it names.
#
#   The appendix budget is an ENFORCEMENT when the appendix is the destination the patch itself
#       chose (explicit `file: CLAUDE-APPENDIX.md`, or rung routing): at/over budget without a usable
#       `lessonPatch.evicts` REFUSES the landing (nothing is written; the author re-runs with an
#       eviction named). The gates' own demotions still append unconditionally; there, a refused
#       landing would lose the lesson.

# Does this lessonPatch CLAIM an always-on slot? Both halves of the bar must be stated explicitly:
# frequency (how often it fires) AND reversibility (what it costs when missed). Returns 0 on a
# complete claim, 1 otherwise. Callers use it in a boolean context — no bare `[[ ]] &&` tail here.
govern_bk::claims_always_on() { # <report-json>
  local rpt="$1"
  local ao freq rev
  ao="$(printf '%s' "$rpt" | jq -r '.lessonPatch.alwaysOn // false' 2>/dev/null || echo false)"
  freq="$(printf '%s' "$rpt" | jq -r '.lessonPatch.frequency // ""' 2>/dev/null || true)"
  rev="$(printf '%s' "$rpt" | jq -r '.lessonPatch.reversibility // ""' 2>/dev/null || true)"
  if [[ "$ao" == "true" && -n "$freq" && -n "$rev" ]]; then return 0; fi
  return 1
}

# Remove the entry NAMED by <needle> from <file>: one whole paragraph, or one whole bullet with its
# wrapped lines and everything nested under it. The needle is literal text, compared with runs of
# whitespace (line breaks included) read as one space, and it must be found in EXACTLY ONE entry: zero
# means the worker named something that isn't there, many that it named something ambiguous, and both
# are refusals, never a guess at which entry to delete. A heading is refused, because its section goes
# with it, and so are a table row and a rule line. A name found in a nested bullet removes that bullet,
# not its parent.
# Returns 0 only when exactly one entry was removed; the file is left byte-identical otherwise.
govern_bk::evict_entry() { # <file> <needle>
  local file="$1" needle="$2" tmpf
  if [[ -z "${needle//[[:space:]]/}" || ! -f "$file" ]]; then return 1; fi
  if [[ "$needle" =~ ^[[:space:]]*#+[[:space:]] ]]; then return 1; fi
  tmpf="$(mktemp)"
  if _EV_NEEDLE="$needle" awk '
      function norm(s) { gsub(/[ \t\r\n]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
      function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
      # An entry: kind H heading, T table row, R rule, B bullet, P paragraph (or a fenced block).
      function open_entry(kind) { n++; K[n] = kind; S[n] = NR; I[n] = indent($0); cur = n }
      # The last entry that goes with entry i: what is nested under a bullet, nothing for a paragraph.
      function extent(i,   j) {
        j = i
        if (K[i] == "B") while (j < n && K[j + 1] != "H" && I[j + 1] > I[i]) j++
        return j
      }
      function text(i, j,   k, t) { t = ""; for (k = S[i]; k <= E[j]; k++) t = t " " L[k]; return norm(t) }
      BEGIN { needle = norm(ENVIRON["_EV_NEEDLE"]); n = 0; cur = 0; fence = 0 }
      {
        L[NR] = $0
        if ($0 ~ /^[ \t]*(```|~~~)/) { if (!fence && !cur) open_entry("P"); fence = !fence }
        else if (fence) { }
        else if ($0 ~ /^[ \t]*$/) { cur = 0; next }
        else if ($0 ~ /^#+[ \t]/) open_entry("H")
        else if ($0 ~ /^[ \t]*[|]/) open_entry("T")
        else if ($0 ~ /^[ \t]*(---+|[*][*][*]+|___+)[ \t]*$/) open_entry("R")
        else if ($0 ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]/) open_entry("B")
        else if (!cur || K[cur] ~ /[HTR]/) open_entry("P")
        E[cur] = NR
      }
      END {
        hits = 0
        for (i = 1; i <= n; i++) if (index(text(i, i), needle)) { hits++; hit = i }
        # A name that quotes a bullet together with its nested ones is in no single entry.
        if (hits == 0)
          for (i = 1; i <= n; i++)
            if (I[i] == 0 && extent(i) > i && index(text(i, extent(i)), needle)) { hits++; hit = i }
        if (hits != 1 || K[hit] !~ /[BP]/) exit 3
        from = S[hit]; to = E[extent(hit)]
        # One separator stays: the blank lines after the entry go when a blank line stands before it.
        if (from == 1 || L[from - 1] ~ /^[ \t]*$/) while (to < NR && L[to + 1] ~ /^[ \t]*$/) to++
        for (k = 1; k <= NR; k++) if (k < from || k > to) print L[k]
      }
    ' "$file" > "$tmpf"; then
    mv "$tmpf" "$file"
    return 0
  fi
  rm -f "$tmpf"
  return 1
}

insert_text="$text"   # what actually gets inserted into $target — overridden below on overflow

# ── Placement gate ─────────────────────────────────────────
# A worker CLAIMS this lesson belongs at root (lessonPatch, not an in-PR sub-repo edit), but
# worker.md's instruction to route sub-repo-scoped facts into the PR instead is text a
# worker can get wrong — and it did, in measured practice (root CLAUDE.md growing monotonically
# across fleets). Re-derive placement from the TEXT ITSELF via govern::lesson_placement (lib/
# common.sh); redirect the insertion target to that sub-repo's own CLAUDE.md when the evidence
# is unambiguous.
#
# TRANSACTIONAL: a redirect is a WRITE + COMMIT + (best-effort) PUSH into a git repo that is
# NOT the one this script's own lock machinery protects — a sub-repo push can fail for reasons
# entirely outside our control (branch protection on its default branch, no push credential, a
# non-fast-forward race with another worker). We refuse to even ATTEMPT a redirect unless the
# sub-repo's tree is already clean (never write/commit behind something else that's mid-edit
# there), and if the attempt still fails, we undo ONLY what we touched — never a `reset --hard` of
# a repo this script doesn't exclusively own — before falling through to the ORIGINAL root insert
# below. A lesson must always land SOMEWHERE; a failed redirect must never be a silently lost
# lesson (worse than the bloat this gate exists to fix). Every outcome (redirect success /
# dirty-skip / attempted-then-fell-back / never attempted) is logged.
redirected=0
if command -v govern::lesson_placement >/dev/null 2>&1; then
  placement_repo=""; placement_reason=""
  IFS=$'\t' read -r placement_repo placement_reason < <(govern::lesson_placement "$text")
  if [[ -z "$placement_repo" ]]; then
    govern::log "lesson-route #$N: lessonPatch staying at root CLAUDE.md ($placement_reason)"
  else
    subrepo_dir="$meta_root/$placement_repo"
    subrepo_claude="$subrepo_dir/CLAUDE.md"
    if [[ ! -f "$subrepo_claude" ]] || ! git -C "$subrepo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      govern::log "lesson-route #$N: placement gate picked '$placement_repo' but $placement_repo/CLAUDE.md or its git repo isn't present here — staying at root CLAUDE.md ($placement_reason)"
    elif [[ -n "$(git -C "$subrepo_dir" status --porcelain 2>/dev/null)" ]]; then
      # SAFETY: never write/commit into a sub-repo whose tree isn't already clean —
      # an operator mid-edit in the main checkout, a concurrent session, or a worker's leftover
      # state could be sitting there, and this gate has no business touching any of it. A dirty
      # tree is exactly the situation where we must back off, not write behind someone's back.
      govern::log "lesson-route #$N: placement gate picked '$placement_repo' but its working tree is DIRTY (uncommitted changes present) — refusing to write/commit into it; staying at root CLAUDE.md ($placement_reason)"
    elif [[ "$(git -C "$subrepo_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)" != "$(govern::subrepo_default_branch "$subrepo_dir")" ]]; then
      # SAFETY: lesson-route.sh runs against the MAIN checkout (resolve-ticket.sh invokes it from
      # the same tree that owns queue/tickets.md, never a worker's worktree, which lives under a
      # separate WORKTREE_BASE), and the workspace convention is that the main checkout's sub-repos
      # always sit on their default branch (root CLAUDE.md rule #8; check-main-on-main.sh warns on
      # drift, but only as an advisory SessionStart hook — it never blocks). If that convention has
      # been violated for any reason (a human manually switched it, a bug elsewhere left it mid-op)
      # and HEAD is on a ticket/feature branch, `push HEAD:<default>` would push that branch's
      # entire tip — including unmerged work — straight onto the default branch, bypassing its PR
      # and CI. Refuse instead: same shape as the dirty-tree check above. Detached HEAD
      # (symbolic-ref returns empty) also refuses.
      govern::log "lesson-route #$N: placement gate picked '$placement_repo' but its checkout is not on its default branch — refusing to redirect (would push the wrong branch's tip); staying at root CLAUDE.md ($placement_reason)"
    else
      subrepo_default_branch="$(govern::subrepo_default_branch "$subrepo_dir")"
      subrepo_prehead="$(git -C "$subrepo_dir" rev-parse HEAD 2>/dev/null || true)"
      subrepo_ok=0
      if [[ -n "$subrepo_prehead" ]]; then
        govern::insert_lesson "$subrepo_claude" "$anchor" "$text"
        # The compound command's exit status is its LAST evaluated element — `[[ "$pushed" == 1 ]]`
        # on the push branch, or the `exit 0` short-circuits when no push was needed/possible — so
        # the `if` genuinely reflects push success, not just "commit landed" (a real push failure
        # must count as an overall failure here, never be masked by an earlier `|| true`).
        if ( cd "$subrepo_dir"
             git add CLAUDE.md \
             && git commit -q -m "docs(claude): promote lesson from ticket #$N" \
             && { [[ "${GOVERN_NO_PUSH:-0}" == "1" ]] && exit 0
                  git remote get-url origin >/dev/null 2>&1 || exit 0
                  pushed=0
                  for _attempt in 1 2 3 4 5; do
                    # The push names HEAD, so it goes out only while HEAD is still that branch.
                    [[ "$(git symbolic-ref --short -q HEAD 2>/dev/null || true)" == "$subrepo_default_branch" ]] || break
                    if git push origin "HEAD:$subrepo_default_branch" >/dev/null 2>&1; then pushed=1; break; fi
                    git pull --rebase origin "$subrepo_default_branch" >/dev/null 2>&1 \
                      || { git rebase --abort >/dev/null 2>&1 || true; break; }
                  done
                  [[ "$pushed" == "1" ]]
                }
           ); then
          subrepo_ok=1
        fi
      fi
      if [[ "$subrepo_ok" == "1" ]]; then
        redirected=1
        landed=1
        govern::log "lesson-route #$N: lessonPatch redirected root CLAUDE.md -> $placement_repo/CLAUDE.md ($placement_reason)"
      else
        # NARROW rollback — restore ONLY what we touched (CLAUDE.md + our own commit, if we made
        # one), never `reset --hard` a repo we don't exclusively own. The tree was verified clean
        # before we started, so the only possible diff from $subrepo_prehead at this point is our
        # own add/commit: `reset --mixed` moves HEAD back (a no-op if we never got as far as
        # committing) and resets the INDEX to match it (un-staging our `git add` either way),
        # then `checkout --` restores the WORKING TREE for that one path from that index. Neither
        # step touches any other file.
        git -C "$subrepo_dir" reset --mixed "$subrepo_prehead" >/dev/null 2>&1 || true
        git -C "$subrepo_dir" checkout -- CLAUDE.md 2>/dev/null || true
        govern::log "lesson-route #$N: sub-repo commit/push into $placement_repo/CLAUDE.md failed — reverted CLAUDE.md + our commit only (working tree otherwise untouched) and falling BACK TO ROOT CLAUDE.md instead ($placement_reason)"
      fi
    fi
  fi
fi

# Overflow gate: CLAUDE.md is re-sent every turn, so an oversized lessonPatch inserted verbatim
# is a PERMANENT per-turn tax. Past GOVERN_LESSON_MAX_CHARS, keep only the LEAD rule (the first
# paragraph — text up to the first blank line; the first line if there's no blank line) in
# $target, pointing at the full text parked under its own heading in CLAUDE-APPENDIX.md. Falls
# back to the CURRENT insert-everything behavior when CLAUDE-APPENDIX.md doesn't exist at the
# meta-repo root — never silently lose the lesson. ROOT-ONLY: a redirected sub-repo lesson skips
# this (CLAUDE-APPENDIX.md is a root-level overflow sink, and a sub-repo CLAUDE.md isn't re-sent
# every turn the way root is, so the same permanent-tax argument doesn't apply there).
if [[ "$redirected" == "0" ]]; then
  lesson_max_chars="${GOVERN_LESSON_MAX_CHARS:-600}"
  appendix="$meta_root/CLAUDE-APPENDIX.md"

  # ── Admission gates: sink inversion, forced eviction ────────────────────────────────
  # Both can only DEMOTE to the appendix, never lose a lesson, and both are skipped entirely
  # when CLAUDE-APPENDIX.md is absent (there is nowhere to demote TO — the pre-existing
  # "insert everything into CLAUDE.md" behaviour is the fallback, exactly as for overflow below).
  lesson_route="always-on"
  route_reason="default sink (GOVERN_LESSON_SINK=claude-md)"
  appendix_chosen=0
  if [[ "$lp_file" == "CLAUDE-APPENDIX.md" ]]; then
    appendix_chosen=1   # the patch names the appendix itself as its destination (explicit file)
  fi
  if [[ -f "$appendix" ]]; then
    sink_mode="${GOVERN_LESSON_SINK:-claude-md}"
    if [[ "$sink_mode" == "appendix" ]] && ! govern_bk::claims_always_on "$report"; then
      lesson_route="appendix"
      route_reason="GOVERN_LESSON_SINK=appendix and this patch made no always-on claim: an always-on slot needs lessonPatch.alwaysOn=true PLUS a non-empty .frequency and .reversibility"
    elif [[ "${GOVERN_LESSON_EVICT:-1}" == "1" ]]; then
      lesson_budget="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
      lesson_cur_size="$(wc -c < "$target" 2>/dev/null | tr -d '[:space:]')"
      [[ -n "$lesson_cur_size" ]] || lesson_cur_size=0
      lesson_projected=$(( lesson_cur_size + ${#text} ))
      if [[ "$lesson_projected" -gt "$lesson_budget" ]]; then
        lesson_evicts="$(printf '%s' "$report" | jq -r '.lessonPatch.evicts // ""' 2>/dev/null || true)"
        if [[ -n "$lesson_evicts" ]] && govern_bk::evict_entry "$target" "$lesson_evicts"; then
          govern::log "lesson-route #$N: $lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) — evicted the named incumbent (\"$lesson_evicts\") to make room for the promotion (GOVERN_LESSON_EVICT=1)"
        else
          lesson_route="appendix"
          if [[ -z "$lesson_evicts" ]]; then
            route_reason="$lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) and lessonPatch.evicts was not supplied — a promotion at budget must NAME the entry it displaces"
          else
            route_reason="$lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) and lessonPatch.evicts (\"$lesson_evicts\") did not match exactly one paragraph or bullet (a heading is never evicted): refusing to guess which rule to delete"
          fi
        fi
      fi
    fi
  fi

  # Honor an explicit rung="appendix": the author routed this as durable-but-reference knowledge,
  # so it goes to CLAUDE-APPENDIX.md instead of defaulting into the always-on root file. Fires only
  # when the gates above left the lesson routed to the always-on sink AND the patch named the
  # default destination (an explicit non-default file is honored by landing exactly where it
  # names, which the appendix_chosen flag above already tracks). rung="guard"/"lint" change
  # nothing here: they assert a cheaper rung covers the lesson.
  if [[ "$lesson_route" == "always-on" && "$lp_file" == "CLAUDE.md" ]]; then
    lp_rung="$(printf '%s' "$report" | jq -r '.lessonPatch.rung // ""' 2>/dev/null || true)"
    if [[ "$lp_rung" == "appendix" ]]; then
      lesson_route="appendix"
      route_reason="lessonPatch.rung=\"appendix\" honored: durable-but-reference knowledge routes to the appendix, not the always-on file"
      appendix_chosen=1
    fi
  fi

  if [[ "$lesson_route" == "appendix" ]]; then
    # When the appendix is the DESTINATION THE PATCH CHOSE (explicit file, or rung="appendix"
    # routing), an at/over-budget landing without a usable .evicts REFUSES outright instead of
    # landing with a budget note: demotion to the appendix is a no-op when the appendix already
    # IS the target, so the old fallback just kept growing an over-budget file. The gates' own
    # demotions above (sink inversion, at-budget root overflow) are unaffected; those
    # still append unconditionally, because there a refused landing would LOSE the lesson.
    appendix_refused=0
    if [[ "$appendix_chosen" == "1" ]]; then
      appendix_budget="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
      appendix_cur="$(wc -c < "$appendix" 2>/dev/null | tr -d '[:space:]')"
      [[ -n "$appendix_cur" ]] || appendix_cur=0
      if (( appendix_cur + ${#text} > appendix_budget )); then
        appendix_evicts="$(printf '%s' "$report" | jq -r '.lessonPatch.evicts // ""' 2>/dev/null || true)"
        if [[ -n "$appendix_evicts" ]] && govern_bk::evict_entry "$appendix" "$appendix_evicts"; then
          govern::log "lesson-route #$N: CLAUDE-APPENDIX.md at/over budget ($appendix_cur + ${#text} chars > $appendix_budget): evicted the named incumbent (\"$appendix_evicts\") to make room for the lesson"
        else
          appendix_refused=1
          govern::log "lesson-route #$N: lessonPatch REFUSED: CLAUDE-APPENDIX.md at/over budget ($appendix_cur + ${#text} chars > $appendix_budget) and no usable lessonPatch.evicts ($route_reason); nothing landed; the author re-runs the resolve with an eviction named"
        fi
      fi
    fi
    if [[ "$appendix_refused" == "0" ]]; then
      # DEMOTED, not lost: the FULL text lands in the appendix under its own heading and NOTHING is
      # inserted into the always-on file (a pointer line would re-charge the per-turn tax this gate
      # exists to avoid). The appendix is not a rot reservoir; an entry parked here is still
      # subject to be-right / supersede-in-place / delete, never "moved and forgotten".
      heading="#$N — ${ticket_title:-lesson}"
      { printf '\n## %s\n\n' "$heading"; printf '%s\n' "$text"; } >> "$appendix"
      routed_files+=("$appendix")
      landed=1
      govern::log "lesson-route #$N: lessonPatch routed to CLAUDE-APPENDIX.md (\"$heading\") instead of always-on $lp_file: $route_reason"
      target="$appendix"   # the summary line reports the sink that actually received the lesson
    fi
  elif [[ "${#text}" -gt "$lesson_max_chars" && -f "$appendix" ]]; then
    if grep -qE '^[[:space:]]*$' <<< "$text"; then
      lead="$(awk '/^[[:space:]]*$/{exit} {print}' <<<"$text")"
    else
      lead="$(printf '%s\n' "$text" | sed -n '1p')"
    fi
    heading="#$N — ${ticket_title:-lesson}"
    insert_text="$lead"$'\n\n'"See \`CLAUDE-APPENDIX.md\` → \"$heading\"."
    { printf '\n## %s\n\n' "$heading"; printf '%s\n' "$text"; } >> "$appendix"
    routed_files+=("$appendix")
    landed=1
    govern::log "lesson-route #$N: lessonPatch text (${#text} chars) exceeds GOVERN_LESSON_MAX_CHARS=$lesson_max_chars — full text moved to CLAUDE-APPENDIX.md (\"$heading\"), lead rule kept in $lp_file"
  fi
  # The appendix route already wrote (and stages) the appendix; inserting into the always-on file
  # as well would defeat the whole gate. Every other route inserts exactly as before.
  if [[ "$lesson_route" != "appendix" ]]; then
    govern::insert_lesson "$target" "$anchor" "$insert_text"
    routed_files+=("$target")   # ABSOLUTE path — staged from cd commit_dir (the queue/ folder), so a bare
                                # root-relative name would miss it; absolute resolves from anywhere in the repo.
    landed=1
  fi
else
  govern::log "lesson-route #$N: promoted lesson committed to $placement_repo/CLAUDE.md"
fi

if [[ "$landed" != "1" ]]; then
  echo "lesson-route #$N: FAILED — the lessonPatch did NOT land anywhere ($route_reason). Nothing was written. Fix the report's lessonPatch (name a usable evicts entry, or route to rung=appendix under budget) and re-run resolve with --no-merge, or apply the lesson by hand." >&2
  exit 1
fi

# Commit + publish the routed lesson file(s) as their own commit, and nothing else that is staged. A
# lesson redirected into a sub-repo was committed there and leaves nothing to publish here.
if [[ ${#routed_files[@]} -gt 0 ]]; then
  govern::publish_main "$commit_dir" "docs(claude): lesson from #$N" "${routed_files[@]}" || route_rc=$?
  case "$route_rc" in
    0) echo "lesson routed #$N: sink=${target##*/}; +${#routed_files[@]} file(s) committed" ;;
    10) echo "lesson-route #$N: the lesson is committed on local main only, the push to origin/main failed. Reconcile ('git pull --rebase origin main && git push') before the next ticket; do not route it again." >&2 ;;
    *) echo "lesson-route #$N: the lesson is written but NOT committed. Fix the cause above and commit, or restore, ${routed_files[*]}. Routing it again before that inserts it twice." >&2 ;;
  esac
fi
exit "$route_rc"
