#!/usr/bin/env bash
# Deterministically apply a resolved worker's report (read from stdin) for ticket N:
#   delete the ## #N block, append newTickets[] (numbered by govern::next_ticket_number),
#   commit + CAS-push to origin/main under BK_LOCK. No Claude context involved. This is the
#   RESOLVE path that lands a ticket resolution. Two split-off siblings own the rest:
#   doctor.sh reports the CLAUDE.md/learnings.md context-ratchet budgets, and
#   lesson-route.sh applies a root-level lessonPatch (resolve-ticket.sh calls it right after
#   this script's landing succeeds) — the three share nothing but the lib/common.sh helpers,
#   and none of them calls another.
# Usage:  printf '%s' "$report" | land-resolution.sh <N>
#   stdin  the worker's JSON report. Accepted `.pr` shapes: absent/null (no PR); an OBJECT
#          {"repo":"alpha","number":42,"url":"https://github.com/acme/alpha/pull/42"} (`.repo`+
#          `.number` required); or a bare INTEGER `42` (repo resolved from workspace config, see
#          govern::resolve_pr_repo). Anything else present is a hard refusal, before ANY edit.
# Exit 12: queue/tickets.md has uncommitted changes this script did not make (see
#   govern::queue_foreign_changes; GOVERN_QUEUE_FOREIGN_GUARD=0 disables the check). Nothing is edited.
# Exit 10: the resolve commit landed on local main but the push to origin/main failed after every
#   rebase-retry. Reconcile by hand before the next ticket.
# Exit 1:  the bookkeep lock stayed busy past 60s. Nothing is edited.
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
# Serialize the whole tickets.md read-modify-write + commit. Two concurrent govern drivers
# (parallel sessions on disjoint tickets) would otherwise race the mktemp→mv (lost
# block-delete) and the git index. mkdir-mutex; reclaim if a crashed holder left it >5min. A lock
# that stays busy past 60s refuses the landing (nothing edited) rather than racing the holder.
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"
govern::lock_acquire "$BK_LOCK" 60 300 \
  || govern::die "land-resolution #$N: bookkeep lock $BK_LOCK busy >60s ($(govern::lock_holder_desc "$BK_LOCK")); refusing to edit the queue without it. Nothing was changed: re-run once the holder finishes."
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
# (and any newTickets appends) are computed against the FRESHEST origin/main — never a stale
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
ticket_title="$(govern::ticket_title "$N" "$TICKETS_FILE")"
# The paths the ticket named (Files, then Where), read for the same reason and at the same moment:
# they become the validation record's covered paths, so validation-find.sh can later say whether a
# commit has touched what the record proved.
ticket_paths="$(govern::ticket_paths "$N" "$TICKETS_FILE" | paste -sd' ' -)"

# 1. Delete the ## #N block via the shared parser (govern::ticket_block_delete): boundary is
# the next ticket heading (or EOF), consuming the block's trailing `---`
# separator so a doubled separator is never left behind AND a bare `---` inside the body no
# longer terminates the delete early (leaving orphaned body lines under the next heading).
# CAS check: after the origin sync above, verify the block is still present. If a
# concurrent driver already resolved+deleted it, the delete is a harmless no-op — but log it
# so a double-processed ticket is VISIBLE here rather than silently re-bookkept.
if ! govern::ticket_exists "$N" "$TICKETS_FILE"; then
  govern::log "bookkeep #$N: block already absent from tickets.md after origin sync (resolved by a concurrent driver?) — delete is a no-op"
fi
# The seq file is the only memory of a deleted number: raise it to cover #N (and any other number
# the file holds above it) before the block goes, so a later filing can never mint #N again.
SEQ_FILE="${GOVERN_TICKET_SEQ_FILE:-$GOVERNOR_DIR/.ticket-seq}"
govern::ticket_seq_raise "$TICKETS_FILE" "$SEQ_FILE"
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
count="$(printf '%s' "$report" | jq '.newTickets | length' 2>/dev/null || echo 0)"
i=0
while [[ "$i" -lt "$count" ]]; do
  # Floor at $N: the block is deleted above, so when the seq high-water mark the allocator reads is
  # stale-low the file no longer shows $N and an unfloored allocation would mint #$N again for a
  # newTicket filed by the very run resolving it.
  maxn="$(GOVERN_BOOKKEEP_LOCK_HELD=1 govern::next_ticket_number "$TICKETS_FILE" "$N")"
  title="$(printf '%s' "$report" | jq -r ".newTickets[$i].title")"
  sev="$(printf '%s' "$report" | jq -r ".newTickets[$i].severity // \"Medium\"")"
  body="$(printf '%s' "$report" | jq -r ".newTickets[$i].body")"
  printf '\n## #%s — %s\n\n**Severity:** %s\n\n%s\n\n---\n' "$maxn" "$title" "$sev" "$body" >> "$TICKETS_FILE"
  i=$((i+1))
done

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
  done < <(govern::report_prs - <<<"$report" | jq -r '
    select((.repo // "") != "")
    | "\(.repo)#\(.number)" + (if (.url // "") != "" then " \(.url)" else "" end)' 2>/dev/null || true)
  # The structured fields the record is reused by: one --sha per sub-repo the report's
  # validatedShas maps, the environment, the ticket's paths, and what was proved (the report's
  # measured line, else the first evidence line). Each is passed only when the report carries it,
  # and a sha that is not hex is dropped here rather than handed on: validation-record.sh refuses
  # a malformed --sha, and a report typo must never cost the record itself.
  declare -a vr_field_args=()
  while IFS= read -r vr_sha; do
    [[ -n "$vr_sha" ]] || continue
    vr_field_args+=(--sha "$vr_sha")
  done < <(jq -r '(.validation.validatedShas // {}) | select(type == "object")
    | to_entries[] | select((.value | type) == "string" and (.value | test("^[0-9a-fA-F]{4,64}$")))
    | "\(.key)=\(.value)"' <<<"$report" 2>/dev/null || true)
  vr_env="$(jq -r '.validation.environment // "" | select(type == "string")' <<<"$report" 2>/dev/null || true)"
  [[ -n "$vr_env" ]] && vr_field_args+=(--env "$vr_env")
  [[ -n "$ticket_paths" ]] && vr_field_args+=(--paths "$ticket_paths")
  vr_proved="$(jq -r '(.validation.measured // "") | select(type == "string")' <<<"$report" 2>/dev/null || true)"
  if [[ -z "$vr_proved" ]]; then vr_proved="$(printf '%s\n' "$evidence" | sed -n '/./{p;q;}')"; fi
  [[ -n "$vr_proved" ]] && vr_field_args+=(--proved "$vr_proved")
  # set -e safety: validation-record.sh calls govern::die on a bad argument and exits 0 printing
  # NOTHING when its kill switch (GOVERN_VALIDATION_RECORD=0) is set. Either would abort this whole
  # resolve mid-bookkeep -- BEFORE the tickets.md commit in step 4 -- if we let the failure or an
  # empty-value `[[ ]] &&` tail propagate (the hub's set -euo pipefail rule). A missing sink record
  # must never cost the operator the resolve itself, so failure is logged and swallowed here.
  vdoc_rel="$(bash "$DIR/validation-record.sh" \
    --ticket "$N" --title "${ticket_title:-validation}" --evidence "$evidence" \
    --source "governor resolve (run $(basename "${GOVERN_RUN_DIR:-manual}"))" --gating machine \
    ${GOVERN_EVIDENCE_ROOT:+--evidence-root "$GOVERN_EVIDENCE_ROOT"} \
    ${vr_pr_args[@]+"${vr_pr_args[@]}"} ${vr_field_args[@]+"${vr_field_args[@]}"})" \
    || { govern::log "bookkeep #$N: validation-record.sh failed, continuing the resolve without a sink record"; vdoc_rel=""; }
  if [[ -n "$vdoc_rel" ]]; then
    vdoc="$meta_root/$vdoc_rel"
    # attachments the record copied in (cited evidence files) sit beside it and ride the same commit
    vdoc_att="${vdoc%.md}"
  fi
fi

# 4. Commit (in the dir holding tickets.md — the main checkout in real use), then publish.
# A multi-repo ticket reports several PRs (govern::report_prs); list them all in the commit message
# so the resolve commit records every PR, not just the first.
pr="$(govern::report_prs - <<<"$report" | jq -rs '
  map(select((.repo // "") != ""))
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
  git add "$SEQ_FILE" 2>/dev/null && commit_paths+=("$SEQ_FILE")  # high-water mark (absolute path; no-op if outside repo, e.g. tests)
  [[ -n "$vdoc" ]] && git add "$vdoc" 2>/dev/null && commit_paths+=("$vdoc")  # promoted validation summary (absolute path)
  if [[ -n "$vdoc_att" && -d "$vdoc_att" ]]; then git add -f -- "$vdoc_att" && commit_paths+=("$vdoc_att"); fi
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
  # overlap to conflict on. A pure no-op without an origin (local-only / test repo) or under
  # GOVERN_NO_PUSH=1. Exhausting all retries exits 10: the resolve commit sits on local main only,
  # origin still carries the block, and a caller that read a 0 here would book a landing that no
  # other checkout can see.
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
      echo "land-resolution #$N: push to origin/main failed after 5 rebase-retries: the resolve commit is on local main only and origin still carries the block. Reconcile ('git pull --rebase origin main && git push') before the next ticket." >&2
      exit 10
    fi
  fi
) || exit $?

# 6. POINTER ON RESOLVE. The ticket block is now gone; reconstructing the evidence path from
# the slug later is fragile. Persist an explicit, greppable pointer to the cross-run history file
# recording the PR(s) AND the promoted validation-summary path, so a resolved validation ticket keeps
# a durable, machine-readable link to its evidence even though the block was deleted. Append-only,
# best-effort (gitignored runtime state).
# Only emitted when a validation summary was involved — ordinary code tickets already have their PR#
# in the resolve-commit message (greppable via `git log`).
if [[ -n "$vdoc_rel" ]]; then
  HISTORY_FILE="$GOVERNOR_DIR/ticket-history.jsonl"
  pr_json="$(govern::report_prs - <<<"$report" | jq -sc 'map(select((.repo // "") != ""))' 2>/dev/null || echo '[]')"
  printf '{"ticket":%s,"status":"resolved","kind":"validation-evidence","prs":%s,"validationDoc":%s,"evidence":%s,"ts":%s}\n' \
    "$N" "$pr_json" "$(jq -Rn --arg s "$vdoc_rel" '$s')" "$(jq -Rn --arg s "$evidence" '$s')" "$(date +%s)" \
    >> "$HISTORY_FILE" 2>/dev/null \
    && govern::log "bookkeep #$N: recorded validation-evidence pointer → $vdoc_rel in $(basename "$HISTORY_FILE")" || true
fi

echo "bookkept #$N: block deleted; +$count ticket(s); validationDoc=${vdoc_rel:-none}; pr=$pr"
