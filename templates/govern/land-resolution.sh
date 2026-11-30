#!/usr/bin/env bash
# Deterministically apply a resolved worker's report (read from stdin) for ticket N:
#   delete the ## #N block, append newTickets[] (per-queue numbering = this file's max+1),
#   apply a ROOT-level lessonPatch (sub-repo CLAUDE.md lessons ride in the worker's own PR),
#   commit + CAS-push to origin/main under BK_LOCK. No Claude context involved. This is the
#   RESOLVE path that lands a ticket resolution. A split-off sibling, context-budgets.sh,
#   handles the CLAUDE.md/learnings.md context-ratchet budgets (formerly this script's
#   --enforce-budgets flag) as its own entry point; the two share nothing but the lib/common.sh
#   helpers, and neither calls the other.
# Usage:  printf '%s' "$report" | land-resolution.sh <N>
#   stdin  the worker's JSON report. Accepted `.pr` shapes: absent/null (no PR); an OBJECT
#          {"repo":"alpha","number":42,"url":"https://github.com/acme/alpha/pull/42"} (`.repo`+
#          `.number` required); or a bare INTEGER `42` (repo resolved from workspace config, see
#          govern::resolve_pr_repo). Anything else present is a hard refusal, before ANY edit.
# Exit 12: queue/tickets.md has uncommitted changes this script did not make (see
#   govern::queue_foreign_changes; GOVERN_QUEUE_FOREIGN_GUARD=0 disables the check). Nothing is edited.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"
govern::require jq

N="${1:?ticket number required}"
report="$(cat)"
# This script is the one that actually deletes the queue block and commits — normalize/
# refuse on `.pr` HERE too, not just in resolve-ticket.sh's caller, since land-resolution.sh is
# also a documented standalone entry point (the usage line above). A present-but-unparseable `.pr`
# must never reach the commit-message builder below (it degraded to the literal string "?#0").
_norm_report="$(govern::normalize_pr_field "$report")" && report="$_norm_report" || {
  echo "land-resolution #$N: .pr is present but not one of the accepted shapes (see the usage comment above) — refusing before any edit." >&2
  exit 9
}
# '|| true' so a MISSING queue dir yields "" (not an unreliable set -e abort with a confusing cd error);
# the explicit assert below is the deterministic fail-closed guard.
commit_dir="$(cd "$(dirname "$TICKETS_FILE")" 2>/dev/null && pwd || true)"   # the queue/ folder (holds tickets.md)
govern::assert_commit_dir "$commit_dir"                  # fail closed if the queue dir is missing
declare -a patched_files=()   # every extra file (beyond TICKETS_FILE/SEQ_FILE/vdoc) to `git add` below —
                              # holds the root lesson target AND, on an overflow split, CLAUDE-APPENDIX.md too.

# ── Always-on context ratchet controls ────────────────────────────────────────────────────
# Promotion into root CLAUDE.md is AUTOMATIC; removal is a human noticing. That asymmetry is a
# ratchet: every individual promotion is defensible, and the aggregate is a permanent per-turn tax
# charged to every session forever. GOVERN_LESSON_MAX_CHARS (below) only caps how BIG one lesson may
# be and moves the overflow to the appendix — there is no admission test, no eviction, no expiry.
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
# The three gates below add admission + eviction. GOVERN_LESSON_SINK and GOVERN_LESSON_LADDER SHIP
# INERT (default is byte-for-byte the old behaviour); GOVERN_LESSON_EVICT ships ON by default (the
# ratchet is the point). Each is reverted by a single env var:
#
#   GOVERN_LESSON_SINK=claude-md|appendix        (default claude-md = today)
#       `appendix` inverts the default sink: CLAUDE-APPENDIX.md becomes the DEFAULT target and an
#       always-on CLAUDE.md slot becomes opt-in, requiring an explicit CLAIM in the patch —
#       `lessonPatch.alwaysOn: true` plus a non-empty `.frequency` (how often this fires) and a
#       non-empty `.reversibility` (what it costs when missed). Both halves of frequency x severity.
#
#   GOVERN_LESSON_LADDER=0|1                     (default 0 = off)
#       Documented precedence, cheapest rung first:
#         guard (make it impossible) > lint/test (make it caught) > appendix (make it retrievable)
#         > always-on (make it re-sent every turn, forever).
#       A lesson may claim the always-on rung only if it DECLARES `lessonPatch.rung: "always-on"` AND
#       says why the cheaper rungs cannot cover it (`lessonPatch.rungWhyNot`). This is a gate on the
#       SHAPE of what was submitted — no model call, no judgement, no new `claude` invocation.
#
#   GOVERN_LESSON_EVICT=0|1                      (default 1 = on)
#       Forced eviction at budget: when the target is at/over GOVERN_LESSON_BUDGET_CHARS, a new
#       always-on line must NAME the entry it displaces (`lessonPatch.evicts`, matching exactly one
#       existing heading or rule line in the target). This is the load-bearing item — it converts
#       "is this useful?" (always yes -> ratchet) into "is this more useful than the weakest
#       incumbent?" (a comparison -> steady state). No name, or a name matching zero/many lines: the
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

# Ladder check: the patch must claim the TOP rung explicitly and justify skipping the cheaper ones.
# An absent/lower `rung` is not a failure of the lesson — it is a statement that a guard, a lint, or
# the appendix already covers it, which is precisely where it should go.
govern_bk::ladder_ok() { # <report-json>
  local rpt="$1"
  local rung why
  rung="$(printf '%s' "$rpt" | jq -r '.lessonPatch.rung // ""' 2>/dev/null || true)"
  why="$(printf '%s' "$rpt" | jq -r '.lessonPatch.rungWhyNot // ""' 2>/dev/null || true)"
  if [[ "$rung" == "always-on" && -n "$why" ]]; then return 0; fi
  return 1
}

# Remove the entry NAMED by <needle> from <file>. The needle is a literal substring and must match
# EXACTLY ONE line — zero matches means the worker named something that isn't there, many matches
# means it named something ambiguous; both are refusals, never a guess at which entry to delete.
#   * a HEADING match removes the heading through the line before the next heading of the same or a
#     shallower level (or EOF);
#   * a RULE/BULLET/paragraph match removes that line plus its INDENTED continuation lines (fenced
#     snippets under a bullet included), stopping at the next flush-left line.
# Blank lines inside the removed span are swallowed and a single separator blank is restored.
# Returns 0 only when exactly one entry was removed; the file is left byte-identical otherwise.
govern_bk::evict_entry() { # <file> <needle>
  local file="$1" needle="$2"
  local hits tmpf
  if [[ -z "$needle" || ! -f "$file" ]]; then return 1; fi
  hits="$(grep -cF -- "$needle" "$file" 2>/dev/null || true)"
  if [[ "$hits" != "1" ]]; then return 1; fi
  tmpf="$(mktemp)"
  if awk -v needle="$needle" '
      function hlevel(s,   n) { n = 0; while (substr(s, n + 1, 1) == "#") n++; return n }
      BEGIN { found = 0; removing = 0; lvl = 0; blank = 0 }
      {
        if (!found && index($0, needle)) {
          found = 1; removing = 1; blank = 0
          lvl = ($0 ~ /^#+[ \t]/) ? hlevel($0) : 0
          next
        }
        if (removing) {
          if ($0 ~ /^[ \t]*$/) { blank = 1; next }
          if (lvl > 0) {
            if (($0 ~ /^#+[ \t]/) && hlevel($0) <= lvl) { removing = 0 }
            else { blank = 0; next }
          } else {
            if ($0 ~ /^[ \t]/) { blank = 0; next }   # indented continuation of the evicted rule
            removing = 0
          }
          if (blank) print ""
          blank = 0
        }
        print
      }
      END { if (!found) exit 3 }
    ' "$file" > "$tmpf"; then
    mv "$tmpf" "$file"
    return 0
  fi
  rm -f "$tmpf"
  return 1
}

# Serialize the whole tickets.md read-modify-write + commit. Two concurrent govern drivers
# (parallel sessions on disjoint tickets) would otherwise race the mktemp→mv (lost
# block-delete) and the git index. mkdir-mutex; reclaim if a crashed holder left it >5min.
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"
govern::lock_acquire "$BK_LOCK" 60 300 || govern::log "bookkeep lock busy >60s — proceeding (degraded)"
trap 'govern::lock_release "$BK_LOCK"' EXIT

# 0-pre. Refuse to commit a tickets file that already carries uncommitted changes: the commit below
# stages the whole on-disk file, so a block something else wrote (an operator edit, a product's own
# runtime) would be published under this resolve's message. Checked before the pre-edit sync because
# the autostash pull would carry the foreign edit straight through. Exit 12; nothing is stashed,
# discarded or committed. A caller that merged the PR first (resolve-ticket.sh) is told so here.
_stale="$(govern::queue_stale_copy "$TICKETS_FILE")"
if [[ -n "$_stale" ]]; then
  govern::queue_stale_refusal "land-resolution #$N" "$_stale"
  echo "land-resolution #$N: if the PR was already merged, the queue is NOT booked: once the file is restored, re-run resolve-ticket.sh <N> --no-merge with the same report." >&2
  exit 12
fi
_foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
if [[ -n "$_foreign" ]]; then
  govern::queue_foreign_refusal "land-resolution #$N" "$_foreign"
  echo "land-resolution #$N: if the PR was already merged, the queue is NOT booked: once the file is clean, re-run resolve-ticket.sh <N> --no-merge with the same report." >&2
  exit 12
fi

# 0. Sync the local checkout's main to origin/main BEFORE editing tickets.md, so the block-delete
# (and any newTickets/lesson appends) are computed against the FRESHEST origin/main — never a stale
# base that still carries a block a CONCURRENT driver already deleted+pushed. With parallel
# drivers sharing one origin (GOVERN_ALLOW_CONCURRENT=1) the bookkeep lock (BK_LOCK) serializes
# writes WITHIN one checkout but does NOT serialize the cross-checkout git push/pull; a bookkeep that
# committed a stale tickets.md and pushed could resurrect an already-resolved block on origin/main
# (the other driver then re-selects it). The local-FS claim/bookkeep locks can't see another
# checkout's push — only an origin sync can. Guarded + non-fatal: skipped without an origin
# (local-only / test repo) and under GOVERN_NO_PUSH=1. ff-pull is the happy path; if local main
# carries unpushed append-only bookkeep/filing commits (diverged), rebase them rather than give up.
# `-c rebase.autoStash=true` so a CO-TENANT session's unrelated dirty tracked files (e.g.
# .claude/context/** WIP) never block this rebase — git transiently stashes them, rebases, then
# restores them byte-identically. This does NOT mask a GENUINE content conflict (both sides edited
# tickets.md/escalations.md): that still fails the rebase and falls through to the reconcile-manually
# log line, unchanged.
# The rebase runs through govern::pull_rebase_autostash so the OVERLAPPING-same-file case — origin
# advancing a govern SCRIPT a co-tenant is concurrently editing — can NEVER wedge the shared index. That
# case's autostash POP conflicts but git STILL exits 0 (only a warning), leaving unmerged index entries;
# the old `|| { rebase --abort; }` fallback never fired (rc 0) and every later git add/commit failed
# "unmerged files". The helper detects the rc-0-but-unmerged wedge and recovers (local main IS synced;
# co-tenant WIP parked in the preserved stash, never touched). A genuine conflict still returns 1 → log.
if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git -C "$commit_dir" remote get-url origin >/dev/null 2>&1; then
  git -C "$commit_dir" pull --ff-only origin main >/dev/null 2>&1 \
    || govern::pull_rebase_autostash "$commit_dir" \
    || govern::log "bookkeep #$N: pre-edit ff-pull AND rebase-pull failed — local main diverged from origin/main; reconcile manually ('git pull --rebase origin main && git push') before the next ticket"
fi

# 0b. Capture the ticket TITLE before the block is deleted — the promoted validation
# summary file is named ticket-<N>-<slug>.md, and the slug is derived from this title. Read it
# now while the `## #N — <title>` heading still exists; an empty title falls back to "validation".
# Portable sed (BSD/macOS awk lacks 3-arg match capture groups): strip the `## #N — ` prefix.
ticket_title="$(grep -m1 -E "^##[[:space:]]+#$N([^0-9]|\$)" "$TICKETS_FILE" 2>/dev/null \
  | sed -E "s/^##[[:space:]]+#$N[[:space:]]*(—|-)?[[:space:]]*//" || true)"

# 0c. Capture the ticket's `Flow:` field BEFORE the block is deleted (mirrors the title pre-capture) —
# a flow-registry validation stamps .claude/shiploop/validation/flows.md on resolve, and the flow ids live in the block
# that step 1 deletes. Empty for a non-flow ticket (the stamp step then no-ops). Guarded on the parser.
ticket_flow=""
ticket_flow_op="validate"
if command -v govern::ticket_flow_ids >/dev/null 2>&1; then
  ticket_flow="$(govern::ticket_flow_ids "$N" "$TICKETS_FILE" 2>/dev/null || true)"
  # A KILL removal ticket (Flow-op: remove) TOMBSTONES its flow(s) on resolve instead of stamping a
  # verdict — captured now, before step 1 deletes the block. Default "validate" for a normal flow ticket.
  command -v govern::ticket_flow_op >/dev/null 2>&1 \
    && ticket_flow_op="$(govern::ticket_flow_op "$N" "$TICKETS_FILE" 2>/dev/null || echo validate)"
fi

# 1. Delete the ## #N block via the shared parser (govern::ticket_block_delete): boundary is
# the next `^##[[:space:]]+#<digits>` heading (or EOF), consuming the block's trailing `---`
# separator so a doubled separator is never left behind AND a bare `---` inside the body no
# longer terminates the delete early (leaving orphaned body lines under the next heading).
# CAS check: after the origin sync above, verify the block is still present. If a
# concurrent driver already resolved+deleted it, the delete is a harmless no-op — but log it
# so a double-processed ticket is VISIBLE here rather than silently re-bookkept.
if ! grep -qE "^##[[:space:]]+#$N([^0-9]|\$)" "$TICKETS_FILE"; then
  govern::log "bookkeep #$N: block already absent from tickets.md after origin sync (resolved by a concurrent driver?) — delete is a no-op"
fi
govern::ticket_block_delete "$N" "$TICKETS_FILE"

# Collapse the blank-line residue the block-delete leaves behind. The awk above removes the
# heading-through-`---`, but the blank line that PRECEDED the heading and the one that FOLLOWED
# the `---` are not part of the grab, so each resolved ticket leaves ~1 stray blank line. Over the
# file's life (hundreds of tickets resolved + deleted) these accumulate into large whitespace voids.
# `cat -s` squeezes any run of consecutive blank lines back down to one — idempotent, and it also
# compacts already-accumulated gaps. (Legitimate single blanks between blocks are unaffected.)
tmp="$(mktemp)"; cat -s "$TICKETS_FILE" > "$tmp"; mv "$tmp" "$TICKETS_FILE"

# 2. Append newTickets. Number each via the shared monotonic allocator:
# govern::next_ticket_number returns max(persisted high-water mark in governor/.ticket-seq,
# current tickets.md max) + 1 and bumps the seq, so deleting the highest `## #N` then filing leaves
# a GAP instead of reclaiming the number, AND a number is never shared with a manual filing that
# routes through the same helper. We already hold the bookkeep lock (BK_LOCK above), so tell the
# helper to skip re-acquiring it — the mkdir mutex is not reentrant. The seq file is git-added below.
SEQ_FILE="${GOVERN_TICKET_SEQ_FILE:-$GOVERNOR_DIR/.ticket-seq}"
count="$(printf '%s' "$report" | jq '.newTickets | length' 2>/dev/null || echo 0)"
i=0
while [[ "$i" -lt "$count" ]]; do
  # Floor at $N: the block is deleted above and the `resolve #$N` commit only lands below, so when
  # the seq high-water mark is stale-low both filemax and logmax miss $N and an unfloored
  # allocation would mint #$N again for a newTicket filed by the very run resolving it.
  maxn="$(GOVERN_BOOKKEEP_LOCK_HELD=1 govern::next_ticket_number "$TICKETS_FILE" "$N")"
  title="$(printf '%s' "$report" | jq -r ".newTickets[$i].title")"
  sev="$(printf '%s' "$report" | jq -r ".newTickets[$i].severity // \"Medium\"")"
  body="$(printf '%s' "$report" | jq -r ".newTickets[$i].body")"
  printf '\n## #%s — %s\n\n**Severity:** %s\n\n%s\n\n---\n' "$maxn" "$title" "$sev" "$body" >> "$TICKETS_FILE"
  i=$((i+1))
done

# 3. Root-level lessonPatch (only files at the meta-repo ROOT, e.g. CLAUDE.md; never a sub-repo's own
# git tree, and never the queue/ folder — the lesson file sits beside it at the root).
lp_file="$(printf '%s' "$report" | jq -r '.lessonPatch.file // empty' 2>/dev/null || true)"
if [[ -n "$lp_file" && "$lp_file" != */* ]]; then   # root-level file only (no slash)
  meta_root="$(govern::meta_root)"   # repo root — computed lazily, ONLY when a root lesson exists, and
                                      # inside the BK_LOCK critical section (never a pre-lock git call).
  target="$meta_root/$lp_file"
  if [[ -f "$target" ]]; then
    anchor="$(printf '%s' "$report" | jq -r '.lessonPatch.anchor // empty')"
    text="$(printf '%s' "$report" | jq -r '.lessonPatch.text')"
    insert_text="$text"   # what actually gets inserted into $target — overridden below on overflow

    # ── Placement gate ─────────────────────────────────────────
    # A worker CLAIMS this lesson belongs at root (lessonPatch, not an in-PR sub-repo edit), but
    # worker-prompt.md's instruction to route sub-repo-scoped facts into the PR instead is text a
    # worker can get wrong — and it did, in measured practice (root CLAUDE.md growing monotonically
    # across fleets). Re-derive placement from the TEXT ITSELF via govern::lesson_placement (lib/
    # common.sh); redirect the insertion target to that sub-repo's own CLAUDE.md when the evidence
    # is unambiguous.
    #
    # TRANSACTIONAL: a redirect is a WRITE + COMMIT + (best-effort) PUSH into a git repo that is
    # NOT the one this script's own lock/CAS-retry machinery protects — a sub-repo push can fail for
    # reasons entirely outside our control (branch protection on its default branch, no push
    # credential in a headless context, a non-fast-forward race with another worker). We refuse to
    # even ATTEMPT a redirect unless the sub-repo's tree is already clean (never write/commit behind
    # something else that's mid-edit there), and if the attempt still fails, we undo ONLY what we
    # touched — never a `reset --hard` of a repo this script doesn't exclusively own — before falling
    # through to the ORIGINAL root insert below. A lesson must always land SOMEWHERE; a failed
    # redirect must never be a silently lost lesson (worse than the bloat this gate exists to fix).
    # Every outcome (redirect success / dirty-skip / attempted-then-fell-back / never attempted) is logged.
    redirected=0
    if command -v govern::lesson_placement >/dev/null 2>&1; then
      placement_repo=""; placement_reason=""
      IFS=$'\t' read -r placement_repo placement_reason < <(govern::lesson_placement "$text")
      if [[ -z "$placement_repo" ]]; then
        govern::log "bookkeep #$N: lessonPatch staying at root CLAUDE.md ($placement_reason)"
      else
        subrepo_dir="$meta_root/$placement_repo"
        subrepo_claude="$subrepo_dir/CLAUDE.md"
        if [[ ! -f "$subrepo_claude" ]] || ! git -C "$subrepo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
          govern::log "bookkeep #$N: placement gate picked '$placement_repo' but $placement_repo/CLAUDE.md or its git repo isn't present here — staying at root CLAUDE.md ($placement_reason)"
        elif [[ -n "$(git -C "$subrepo_dir" status --porcelain 2>/dev/null)" ]]; then
          # SAFETY: never write/commit into a sub-repo whose tree isn't already clean —
          # an operator mid-edit in the main checkout, a concurrent session, or a worker's leftover
          # state could be sitting there, and this gate has no business touching any of it. A dirty
          # tree is exactly the situation where we must back off, not write behind someone's back.
          govern::log "bookkeep #$N: placement gate picked '$placement_repo' but its working tree is DIRTY (uncommitted changes present) — refusing to write/commit into it; staying at root CLAUDE.md ($placement_reason)"
        elif [[ "$(git -C "$subrepo_dir" symbolic-ref --short -q HEAD 2>/dev/null || true)" != "$(govern::subrepo_default_branch "$subrepo_dir")" ]]; then
          # SAFETY: land-resolution.sh runs against the MAIN checkout (resolve-ticket.sh
          # invokes it from the same tree that owns queue/tickets.md, never a worker's worktree,
          # which lives under a separate WORKTREE_BASE), and the workspace convention is that the
          # main checkout's sub-repos always sit on their default branch (root CLAUDE.md rule #8;
          # check-main-on-main.sh warns on drift, but only as an advisory SessionStart hook — it
          # never blocks). If that convention has been violated for any reason (a human manually
          # switched it, a bug elsewhere left it mid-op) and HEAD is on a ticket/feature branch,
          # `push HEAD:<default>` would push that branch's entire tip — including unmerged work —
          # straight onto the default branch, bypassing its PR and CI. Refuse instead: same shape
          # as the dirty-tree check above. Detached HEAD (symbolic-ref returns empty) also refuses.
          govern::log "bookkeep #$N: placement gate picked '$placement_repo' but its checkout is not on its default branch — refusing to redirect (would push the wrong branch's tip); staying at root CLAUDE.md ($placement_reason)"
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
                        if git push origin "HEAD:$subrepo_default_branch" >/dev/null 2>&1; then pushed=1; break; fi
                        git pull --rebase origin "$subrepo_default_branch" >/dev/null 2>&1 || break
                      done
                      [[ "$pushed" == "1" ]]
                    }
               ); then
              subrepo_ok=1
            fi
          fi
          if [[ "$subrepo_ok" == "1" ]]; then
            redirected=1
            govern::log "bookkeep #$N: lessonPatch redirected root CLAUDE.md -> $placement_repo/CLAUDE.md ($placement_reason)"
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
            govern::log "bookkeep #$N: sub-repo commit/push into $placement_repo/CLAUDE.md failed — reverted CLAUDE.md + our commit only (working tree otherwise untouched) and falling BACK TO ROOT CLAUDE.md instead ($placement_reason)"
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

      # ── Admission gates: sink inversion, ladder, forced eviction ────────────────────────
      # All three can only DEMOTE to the appendix, never lose a lesson, and all three are skipped
      # entirely when CLAUDE-APPENDIX.md is absent (there is nowhere to demote TO — the pre-existing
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
        elif [[ "${GOVERN_LESSON_LADDER:-0}" == "1" ]] && ! govern_bk::ladder_ok "$report"; then
          lesson_route="appendix"
          route_reason="ladder gate (guard > lint/test > appendix > always-on): the patch did not declare lessonPatch.rung=\"always-on\" together with a lessonPatch.rungWhyNot explaining why a guard or a lint cannot cover it"
        elif [[ "${GOVERN_LESSON_EVICT:-1}" == "1" ]]; then
          lesson_budget="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
          lesson_cur_size="$(wc -c < "$target" 2>/dev/null | tr -d '[:space:]')"
          [[ -n "$lesson_cur_size" ]] || lesson_cur_size=0
          lesson_projected=$(( lesson_cur_size + ${#text} ))
          if [[ "$lesson_projected" -gt "$lesson_budget" ]]; then
            lesson_evicts="$(printf '%s' "$report" | jq -r '.lessonPatch.evicts // ""' 2>/dev/null || true)"
            if [[ -n "$lesson_evicts" ]] && govern_bk::evict_entry "$target" "$lesson_evicts"; then
              govern::log "bookkeep #$N: $lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) — evicted the named incumbent (\"$lesson_evicts\") to make room for the promotion (GOVERN_LESSON_EVICT=1)"
            else
              lesson_route="appendix"
              if [[ -z "$lesson_evicts" ]]; then
                route_reason="$lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) and lessonPatch.evicts was not supplied — a promotion at budget must NAME the entry it displaces"
              else
                route_reason="$lp_file at/over budget ($lesson_cur_size + ${#text} chars > $lesson_budget) and lessonPatch.evicts (\"$lesson_evicts\") did not match exactly one existing entry — refusing to guess which rule to delete"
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
      # nothing here: they assert a cheaper rung covers the lesson, which only the ladder gate acts on.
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
        # demotions above (sink inversion, ladder, at-budget root overflow) are unaffected; those
        # still append unconditionally, because there a refused landing would LOSE the lesson.
        appendix_refused=0
        if [[ "$appendix_chosen" == "1" ]]; then
          appendix_budget="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
          appendix_cur="$(wc -c < "$appendix" 2>/dev/null | tr -d '[:space:]')"
          [[ -n "$appendix_cur" ]] || appendix_cur=0
          if (( appendix_cur + ${#text} > appendix_budget )); then
            appendix_evicts="$(printf '%s' "$report" | jq -r '.lessonPatch.evicts // ""' 2>/dev/null || true)"
            if [[ -n "$appendix_evicts" ]] && govern_bk::evict_entry "$appendix" "$appendix_evicts"; then
              govern::log "bookkeep #$N: CLAUDE-APPENDIX.md at/over budget ($appendix_cur + ${#text} chars > $appendix_budget): evicted the named incumbent (\"$appendix_evicts\") to make room for the lesson"
            else
              appendix_refused=1
              govern::log "bookkeep #$N: lessonPatch REFUSED: CLAUDE-APPENDIX.md at/over budget ($appendix_cur + ${#text} chars > $appendix_budget) and no usable lessonPatch.evicts ($route_reason); nothing landed; the author re-runs the resolve with an eviction named"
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
          patched_files+=("$appendix")
          govern::log "bookkeep #$N: lessonPatch routed to CLAUDE-APPENDIX.md (\"$heading\") instead of always-on $lp_file: $route_reason"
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
        patched_files+=("$appendix")
        govern::log "bookkeep #$N: lessonPatch text (${#text} chars) exceeds GOVERN_LESSON_MAX_CHARS=$lesson_max_chars — full text moved to CLAUDE-APPENDIX.md (\"$heading\"), lead rule kept in $lp_file"
      fi
      # The appendix route already wrote (and staged) the appendix; inserting into the always-on file
      # as well would defeat the whole gate. Every other route inserts exactly as before.
      if [[ "$lesson_route" != "appendix" ]]; then
        govern::insert_lesson "$target" "$anchor" "$insert_text"
        patched_files+=("$target")   # ABSOLUTE path — staged from cd commit_dir (the queue/ folder), so a bare
                                      # root-relative name would miss it; absolute resolves from anywhere in the repo.
      fi
    else
      govern::log "bookkeep #$N: promoted lesson committed to $placement_repo/CLAUDE.md"
    fi
  fi
fi

# 3b. PROMOTE a passing autonomous validation into the committed sink, via the standalone
# validation-record.sh: this resolve path and /validated (an interactive session) are now two
# callers of ONE writer, generalizing that file's own principle ("budgets are a property of
# the FILES, not of the run") to this capability too. The worker only writes the gitignored raw
# artifacts under the machine-local investigations sink; nothing else populates the git-tracked
# `.claude/shiploop/validation/` summary sink that founder-os context cites as proof. Gate unchanged:
# a REAL live-test pass (validation.ranLiveTest=true + non-empty evidence). validation-record.sh
# itself never clobbers a pre-existing (hand-written, richer) summary: we capture whatever
# repo-relative path it printed (freshly written OR already-kept) so the pointer (step 6) is
# recorded either way, exactly as before.
vdoc=""; vdoc_rel=""; vdoc_att=""
ranlive="$(printf '%s' "$report" | jq -r '.validation.ranLiveTest // false' 2>/dev/null || echo false)"
evidence="$(printf '%s' "$report" | jq -r '.validation.evidence // ""' 2>/dev/null || true)"
if [[ "$ranlive" == "true" && -n "$evidence" ]]; then
  meta_root="$(govern::meta_root)"
  declare -a vr_pr_args=()
  while IFS= read -r pr_disp; do
    [[ -n "$pr_disp" ]] || continue
    vr_pr_args+=(--pr "$pr_disp")
  done < <(printf '%s' "$report" | jq -r '
    ([ .pr ] + (.prs // [])) | map(select(. != null and ((.repo // "") != "")))
    | map("\(.repo)#\(.number)" + (if (.url // "") != "" then " \(.url)" else "" end)) | .[]' 2>/dev/null || true)
  # set -e safety: validation-record.sh calls govern::die on a bad argument and exits 0 printing
  # NOTHING when its kill switch (GOVERN_VALIDATION_RECORD=0) is set. Either would abort this whole
  # resolve mid-bookkeep -- BEFORE the tickets.md commit in step 4 -- if we let the failure or an
  # empty-value `[[ ]] &&` tail propagate (the hub's set -euo pipefail rule). A missing sink record
  # must never cost the operator the resolve itself, so failure is logged and swallowed here.
  vdoc_rel="$(bash "$DIR/validation-record.sh" \
    --ticket "$N" --title "${ticket_title:-validation}" --evidence "$evidence" \
    --source "governor resolve (run $(basename "${GOVERN_RUN_DIR:-manual}"))" --gating machine \
    ${GOVERN_EVIDENCE_ROOT:+--evidence-root "$GOVERN_EVIDENCE_ROOT"} \
    ${vr_pr_args[@]+"${vr_pr_args[@]}"})" \
    || { govern::log "bookkeep #$N: validation-record.sh failed, continuing the resolve without a sink record"; vdoc_rel=""; }
  if [[ -n "$vdoc_rel" ]]; then
    vdoc="$meta_root/$vdoc_rel"
    # attachments the record copied in (cited evidence files) sit beside it and ride the same commit
    vdoc_att="${vdoc%.md}"
  fi
fi

# 4. Commit (in the dir holding tickets.md — the main checkout in real use), then publish.
# A multi-repo ticket reports several PRs (.pr + .prs[]); list them all in the commit message
# so the resolve commit records every PR, not just the first.
pr="$(printf '%s' "$report" | jq -r '
  ([ .pr ] + (.prs // []))
  | map(select(. != null and ((.repo // "") != "")))
  | (map("\(.repo)#\(.number)") | join(", "))
  | if . == "" then "?#0" else . end' 2>/dev/null || echo '?#0')"
( cd "$commit_dir"
  # Commit ONLY the paths this landing staged. A bare `git commit` publishes the WHOLE index, so an
  # operator's unrelated staged work (e.g. deletions staged for an unrelated refactor) would ride
  # in under "resolve #N". The queue foreign-changes guard upstream only inspects tickets.md's own
  # uncommitted state, so it cannot catch this: unrelated STAGED files leave tickets.md clean while
  # poisoning the index this commit would publish. An empty pathspec list must never reach `git
  # commit` — with no pathspec it would fall back to the whole index, the exact shape this avoids.
  declare -a commit_paths=()
  git add "$(basename "$TICKETS_FILE")" && commit_paths+=("$(basename "$TICKETS_FILE")")
  for pf in ${patched_files[@]+"${patched_files[@]}"}; do git add "$pf" && commit_paths+=("$pf"); done   # lesson target + (on overflow) CLAUDE-APPENDIX.md
  git add "$SEQ_FILE" 2>/dev/null && commit_paths+=("$SEQ_FILE")  # high-water mark (absolute path; no-op if outside repo, e.g. tests)
  [[ -n "$vdoc" ]] && git add "$vdoc" 2>/dev/null && commit_paths+=("$vdoc")  # promoted validation summary (absolute path)
  if [[ -n "$vdoc_att" && -d "$vdoc_att" ]]; then git add "$vdoc_att" 2>/dev/null && commit_paths+=("$vdoc_att"); fi
  if [[ ${#commit_paths[@]} -gt 0 ]]; then
    git commit -q -m "docs(tickets): resolve #$N ($pr)" -- "${commit_paths[@]}" || true
  else
    govern::log "bookkeep #$N: nothing was staged — skipping the resolve commit (a pathspec-less commit would publish the whole index)"
  fi

  # Publish the bookkeep commit as a CAS-with-retry loop so a concurrent driver sharing one
  # origin/main can't resurrect this delete. If the push is rejected (origin advanced under us —
  # another driver pushed its own tickets.md edit), rebase our append-only commit onto the new
  # origin/main and retry. A LOOP (not a single retry) so two+ concurrent drivers racing the
  # same origin/main can't exhaust one retry and leave our delete unpushed (the resolved block then
  # resurfaces on origin → re-selected). The rebase replays our delete diff cleanly: the per-ticket
  # claim lock guarantees a concurrent push is a DIFFERENT ticket's block, so there's no
  # overlap to conflict on. Guarded + non-fatal: a pure no-op without an origin (local-only / test
  # repo) or under GOVERN_NO_PUSH=1; exhausting all retries logs one clear reconcile message.
  # The rebase runs through govern::pull_rebase_autostash — same coexistence rationale as
  # the pre-edit sync above. A co-tenant's dirty tracked files never block this retry loop; an
  # OVERLAPPING-same-file autostash-pop conflict (rc 0 + unmerged index) is detected and recovered
  # (our commit is already rebased onto origin/main → the next push is a fast-forward; co-tenant WIP is
  # parked in the preserved stash, untouched); and a genuine tickets.md content conflict still returns
  # 1 → break → the retries-exhausted log below.
  if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git remote get-url origin >/dev/null 2>&1; then
    pushed=0
    for _attempt in 1 2 3 4 5; do
      if git push origin HEAD:main >/dev/null 2>&1; then pushed=1; break; fi
      govern::pull_rebase_autostash "$commit_dir" || break
    done
    if [[ "$pushed" != "1" ]]; then
      govern::log "bookkeep #$N: push to origin/main failed after 5 rebase-retries — local main now ahead/diverged; reconcile ('git pull --rebase origin main && git push') before the next ticket."
    fi
  fi
)

# 5b. STAMP THE FLOW REGISTRY on resolve (validations Phase 2). A flow-registry validation ticket
# (carried a `Flow:` field, pre-captured in step 0c) records its verdict into .claude/shiploop/validation/flows.md:
# Status per Kind (correctness→PASS, effectiveness→EFFECTIVE/MEASURING), reachable SHA pins, Env,
# measured, PR-URL linkage, and a promoted evidence summary — all via govern::cas_edit under the
# bookkeep lock we already hold (GOVERN_BOOKKEEP_LOCK_HELD=1, since the mkdir mutex is not reentrant).
# No-op for a non-flow ticket. A PII hit in the promoted summary returns 2 (logged; the resolve
# itself already committed — the operator scrubs + re-stamps). Guarded on the parser + a jq report.
if [[ -n "$ticket_flow" ]] && command -v govern::flows_stamp_from_report >/dev/null 2>&1; then
  if [[ "$ticket_flow_op" == "remove" ]]; then
    # KILL loop completion (validations Phase 5): the removal ticket's PR deletes the feature; on resolve
    # we TOMBSTONE the flow (Status TOMBSTONED, history preserved) rather than stamping a fresh verdict.
    if command -v govern::flows_tombstone >/dev/null 2>&1; then
      GOVERN_BOOKKEEP_LOCK_HELD=1 govern::flows_tombstone "$ticket_flow" "$(govern::meta_root)" \
        || govern::log "bookkeep #$N: flow-registry tombstone returned non-zero (flows: $ticket_flow)"
    fi
  else
    GOVERN_BOOKKEEP_LOCK_HELD=1 govern::flows_stamp_from_report "$report" resolve "$ticket_flow" "$(govern::meta_root)" \
      || govern::log "bookkeep #$N: flow-registry stamp returned non-zero (flows: $ticket_flow) — check for a PII-park or unreachable-SHA warning above"
  fi
fi

# 6. POINTER ON RESOLVE. The ticket block is now gone; reconstructing the evidence path from
# the slug later is fragile. Persist an explicit, greppable pointer to the cross-run history file
# recording the PR(s) AND the promoted validation-summary path, so a resolved validation ticket keeps
# a durable, machine-readable link to its evidence even though the block was deleted. Append-only,
# best-effort (gitignored runtime state); honors GOVERN_HISTORY_FILE so tests can point it elsewhere.
# Only emitted when a validation summary was involved — ordinary code tickets already have their PR#
# in the resolve-commit message (greppable via `git log`).
if [[ -n "$vdoc_rel" ]]; then
  HISTORY_FILE="${GOVERN_HISTORY_FILE:-$GOVERNOR_DIR/ticket-history.jsonl}"
  pr_json="$(printf '%s' "$report" | jq -c '([ .pr ] + (.prs // [])) | map(select(. != null and ((.repo // "") != "")))' 2>/dev/null || echo '[]')"
  printf '{"ticket":%s,"status":"resolved","kind":"validation-evidence","prs":%s,"validationDoc":%s,"evidence":%s,"ts":%s}\n' \
    "$N" "$pr_json" "$(jq -Rn --arg s "$vdoc_rel" '$s')" "$(jq -Rn --arg s "$evidence" '$s')" "$(date +%s)" \
    >> "$HISTORY_FILE" 2>/dev/null \
    && govern::log "bookkeep #$N: recorded validation-evidence pointer → $vdoc_rel in $(basename "$HISTORY_FILE")" || true
fi

echo "bookkept #$N: block deleted; +$count ticket(s); lesson=${target:-none}; validationDoc=${vdoc_rel:-none}; pr=$pr"
