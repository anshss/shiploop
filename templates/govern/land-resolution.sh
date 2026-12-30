#!/usr/bin/env bash
# Deterministically apply a resolved worker's report (read from stdin) for ticket N:
#   delete the ## #N block, append newTickets[] (numbered by govern::next_ticket_number),
#   commit + CAS-push to origin/main under BK_LOCK. No Claude context involved. This is the
#   RESOLVE path that lands a ticket resolution. Two split-off siblings own the rest:
#   doctor.sh reports the CLAUDE.md/learnings.md context-ratchet budgets, and
#   lesson-route.sh applies a root-level lessonPatch (resolve-ticket.sh calls it right after
#   this script's landing succeeds) — the three share nothing but the lib/common.sh helpers,
#   and none of them calls another.
# Usage:  printf '%s' "$report" | land-resolution.sh <N> [--keep-unmet]
#         printf '%s' "$report" | land-resolution.sh [<N>] --new-tickets-only
#   stdin  the worker's JSON report. Accepted `.pr` shapes: absent/null (no PR); an OBJECT
#          {"repo":"alpha","number":42,"url":"https://github.com/acme/alpha/pull/42"} (`.repo`+
#          `.number` required); or a bare INTEGER `42` (repo resolved from workspace config, see
#          govern::resolve_pr_repo). Anything else present is a hard refusal, before ANY edit.
#   --keep-unmet  when the report's doneWhen grades a clause of this ticket "not met", keep the block
#          instead of deleting it: its Done when becomes the unmet clauses, followed by a line
#          `**Landed:** <PR links>, <date>; the clauses above remain`. "not applicable" never holds a
#          ticket. An entry belongs to the ticket in its `ticket` field, else to the report's primary:
#          the first ticket of its `tickets` array, or <N> without one. With nothing unmet the block
#          is deleted as usual.
#   --new-tickets-only  file the report's newTickets and touch no ticket block.
# newTickets entries: an object with a string `title` (severity defaults to Medium, body to the
#   title), or a bare string, which is both title and body.
# Exit 9:  the report cannot be landed as written: `.pr`, or a newTickets entry, has no accepted shape.
#   Nothing is edited.
# Exit 12: queue/tickets.md has uncommitted changes this script did not make (see
#   govern::queue_foreign_changes; GOVERN_QUEUE_FOREIGN_GUARD=0 disables the check). Nothing is edited.
# Exit 10: the commit landed on local main but the push to origin/main failed after every
#   rebase-retry. Reconcile by hand before the next ticket.
# Exit 18: the checkout is not on main. Nothing is edited.
# Exit 19: git refused the commit. The edit is in the tickets file, uncommitted; stderr names the file
#   to commit or restore.
# Exit 1:  the bookkeep lock stayed busy past 60s, or a kept block could not be rewritten. Nothing is
#   edited.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Run from a linked worktree, work on the main checkout: the queue lives there.
GOVERN_USE_MAIN_CHECKOUT=1
source "$DIR/lib/common.sh"
govern::require jq

N=""; KEEP_UNMET=0; NEW_ONLY=0
for _arg in "$@"; do
  case "$_arg" in
    --keep-unmet) KEEP_UNMET=1 ;;
    --new-tickets-only) NEW_ONLY=1 ;;
    *) [[ -z "$N" && "$_arg" =~ ^[0-9]+$ ]] \
         || govern::die "usage: land-resolution.sh <N> [--keep-unmet] | [<N>] --new-tickets-only   (report on stdin), got '$_arg'"
       N="$_arg" ;;
  esac
done
[[ -n "$N" || "$NEW_ONLY" == "1" ]] || govern::die "ticket number required: land-resolution.sh <N> [--keep-unmet] < report.json"
LABEL="land-resolution${N:+ #$N}"
report="$(cat)"
# This script is the one that actually deletes the queue block and commits — normalize/
# refuse on `.pr` HERE too, not just in resolve-ticket.sh's caller, since land-resolution.sh is
# also a documented standalone entry point (the usage line above). A present-but-unparseable `.pr`
# must never reach the commit-message builder below (it degraded to the literal string "?#0").
if [[ "$NEW_ONLY" != "1" ]]; then
  _norm_report="$(govern::normalize_pr_field "$report")" && report="$_norm_report" || {
    echo "land-resolution #$N: .pr is present but not one of the accepted shapes (see the usage comment above); refusing before any edit." >&2
    exit 9
  }
fi
# Everything the edit needs from the report is read and checked here, while a refusal still costs
# nothing. One new ticket per line, as {title, severity, body}; a title is one line, or it would break
# its own heading.
new_tickets="$(jq -c '
  def line: tostring | gsub("[[:space:]]+"; " ") | sub("^ "; "") | sub(" $"; "");
  def entry:
    (if type == "string" then {title: ., body: .} else . end)
    | if type == "object" and (.title | type) == "string" and (.title | line) != ""
      then {title: (.title | line), severity: (.severity // "Medium" | line), body: (.body // .title | tostring)}
      else error("a newTickets entry needs a string title, got: " + (tojson | .[0:200])) end;
  (.newTickets // []) | if type == "array" then map(entry) | .[] else error("newTickets is not an array") end' <<<"$report" 2>&1)" || {
  echo "$LABEL: the report's newTickets cannot be filed: $new_tickets. Each entry is an object with a string title, or a bare string. Refusing before any edit." >&2
  exit 9
}
if [[ "$NEW_ONLY" == "1" && -z "$new_tickets" ]]; then
  echo "$LABEL: the report carries no newTickets, nothing to file"
  exit 0
fi
# This ticket's unmet clauses, one per line. A list bullet and a leading bold are dropped: inside the
# block they would read as another field.
unmet=""; unmet_n=0
if [[ "$KEEP_UNMET" == "1" ]]; then
  unmet="$(jq -r --arg n "$N" '
    def line: tostring | gsub("[[:space:]]+"; " ") | sub("^ "; "") | sub(" $"; "");
    ((first(.tickets[]? | objects | .ticket | values) // $n) | tostring | ltrimstr("#")) as $primary
    | .doneWhen[]? | objects
    | select((.verdict | line | ascii_downcase) == "not met")
    | select(((.ticket // $primary) | tostring | ltrimstr("#")) == $n)
    | (.clause // .evidence // "a clause the report did not name") | line
    | sub("^[-*] +"; "") | sub("^[*][*](?<t>[^*]+)[*][*]"; "\(.t)")' <<<"$report")" || {
    echo "$LABEL: the report's doneWhen cannot be read, so the unmet clauses are unknown. Refusing before any edit." >&2
    exit 9
  }
  [[ -z "$unmet" ]] || unmet_n="$(grep -c . <<<"$unmet")"
fi
# '|| true' so a MISSING queue dir yields "" (not an unreliable set -e abort with a confusing cd error);
# the explicit assert below is the deterministic fail-closed guard.
commit_dir="$(cd "$(dirname "$TICKETS_FILE")" 2>/dev/null && pwd || true)"   # the queue/ folder (holds tickets.md)
govern::assert_commit_dir "$commit_dir"                  # fail closed if the queue dir is missing
_rerun_hint() {
  [[ "$NEW_ONLY" == "1" ]] \
    || echo "$LABEL: if the PR was already merged, the queue is NOT booked: once $1, re-run resolve-ticket.sh <N> --no-merge with the same report." >&2
}
land_rc=0; govern::publish_guard "$commit_dir" || land_rc=$?
if [[ "$land_rc" -ne 0 ]]; then _rerun_hint "the checkout is on main"; exit "$land_rc"; fi
# Serialize the whole tickets.md read-modify-write + commit. Two concurrent govern drivers
# (parallel sessions on disjoint tickets) would otherwise race the mktemp→mv (lost
# block-delete) and the git index. mkdir-mutex; reclaim if a crashed holder left it >5min. A lock
# that stays busy past 60s refuses the landing (nothing edited) rather than racing the holder.
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"
govern::lock_acquire "$BK_LOCK" 60 300 \
  || govern::die "$LABEL: bookkeep lock $BK_LOCK busy >60s ($(govern::lock_holder_desc "$BK_LOCK")); refusing to edit the queue without it. Nothing was changed: re-run once the holder finishes."
work=""   # the new tickets file while it is being built, beside the real one
trap '[[ -z "$work" ]] || rm -f "$work"; govern::lock_release "$BK_LOCK"' EXIT

# 0-pre. Refuse to commit a tickets file that already carries uncommitted changes: the commit below
# stages the whole on-disk file, so a block something else wrote (an operator edit, a product's own
# runtime) would be published under this resolve's message. Checked before the pre-edit sync because
# the autostash pull would carry the foreign edit straight through. Exit 12; nothing is stashed,
# discarded or committed. A caller that merged the PR first (resolve-ticket.sh) is told so here.
_stale="$(govern::queue_stale_copy "$TICKETS_FILE")"
if [[ -n "$_stale" ]]; then
  govern::queue_stale_refusal "$LABEL" "$_stale"
  _rerun_hint "the file is restored"
  exit 12
fi
_foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
if [[ -n "$_foreign" ]]; then
  govern::queue_foreign_refusal "$LABEL" "$_foreign"
  _rerun_hint "the file is clean"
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
    || govern::log "$LABEL: pre-edit ff-pull AND rebase-pull failed: local main diverged from origin/main; reconcile manually ('git pull --rebase origin main && git push') before the next ticket"
fi

# 0b. Read what the later steps need from the block before it goes: the TITLE (the validation
# summary's file name, ticket-<N>-<slug>.md, is derived from it) and the paths the ticket named
# (Files, then Where), which become the validation record's covered paths, so validation-find.sh can
# later say whether a commit has touched what the record proved.
ticket_title=""; ticket_paths=""; pr=""
if [[ "$NEW_ONLY" != "1" ]]; then
  ticket_title="$(govern::ticket_title "$N" "$TICKETS_FILE")"
  ticket_paths="$(govern::ticket_paths "$N" "$TICKETS_FILE" | paste -sd' ' -)"
  # A multi-repo ticket reports several PRs (govern::report_prs); name them all.
  pr="$(govern::report_prs - <<<"$report" | jq -rs '
    map(select((.repo // "") != ""))
    | (map("\(.repo)#\(.number)") | join(", "))
    | if . == "" then "?#0" else . end' 2>/dev/null || echo '?#0')"
fi

# 1. Build the new tickets file beside the real one and move it into place once, complete: a run that
# dies part way leaves the queue as it was. The seq file is raised first: it is the only memory of a
# deleted number, so it must cover #N (and any other number the file holds above it) before the block
# goes, or a later filing could mint #N again.
SEQ_FILE="${GOVERN_TICKET_SEQ_FILE:-$GOVERNOR_DIR/.ticket-seq}"
work="$(mktemp "$commit_dir/.tickets-landing.XXXXXX")"
cat "$TICKETS_FILE" > "$work"
kept=0
if [[ "$NEW_ONLY" != "1" ]]; then
  if ! govern::ticket_exists "$N" "$work"; then
    # After the origin sync above a missing block means a concurrent driver already landed it: say so
    # rather than silently booking it twice.
    govern::log "bookkeep #$N: block already absent from tickets.md after origin sync (resolved by a concurrent driver?): delete is a no-op"
  elif [[ "$unmet_n" -gt 0 ]]; then
    # The Landed line goes straight after the clauses, where the field writer cannot put it (a second
    # label ends the field it is writing), so the writer places a marker line and awk swaps it.
    landed_links="$(govern::report_prs - <<<"$report" | jq -rs '
      map(if (.url // "") != "" then .url elif (.repo // "") != "" then "\(.repo)#\(.number)" else empty end)
      | if length == 0 then "no PR" else join(", ") end' 2>/dev/null || echo "no PR")"
    landed_mark="@@landed-line@@"
    clauses="$unmet"
    [[ "$unmet_n" -eq 1 ]] || clauses=$'\n'"$(awk '{ print "- " $0 }' <<<"$unmet")"
    printf '%s\n\n%s\n' "$clauses" "$landed_mark" | govern::ticket_set_field "$N" "Done when" "$work" \
      || govern::die "$LABEL: the block could not be rewritten to its unmet clauses (above). Nothing was changed."
    _swapped="$(_LR_MARK="$landed_mark" _LR_LINE="**Landed:** $landed_links, $(date +%F); the clauses above remain" \
      awk '$0 == ENVIRON["_LR_MARK"] { print ENVIRON["_LR_LINE"]; next } { print }' "$work")"
    printf '%s\n' "$_swapped" > "$work"
    kept=1
  else
    # The boundary is the next ticket heading (or EOF), the block's trailing `---` included.
    govern::ticket_block_delete "$N" "$work"
  fi
  # Each deleted block leaves its surrounding blank lines behind; `cat -s` squeezes a run to one.
  _squeezed="$(cat -s "$work")"
  printf '%s\n' "$_squeezed" > "$work"
fi
govern::ticket_seq_raise "$TICKETS_FILE" "$SEQ_FILE"

# 2. Append newTickets, each numbered by the shared monotonic allocator: deleting the highest
# `## #N` then filing leaves a GAP instead of reclaiming the number. The bookkeep lock is already held
# (it is not reentrant), and $N is the floor, because its block may be gone from the file being read.
count=0; filed=""
while IFS= read -r _nt; do
  [[ -n "$_nt" ]] || continue
  maxn="$(GOVERN_BOOKKEEP_LOCK_HELD=1 govern::next_ticket_number "$work" "${N:-0}")"
  printf '\n## #%s — %s\n\n**Severity:** %s\n\n%s\n\n---\n' "$maxn" \
    "$(jq -r '.title' <<<"$_nt")" "$(jq -r '.severity' <<<"$_nt")" "$(jq -r '.body' <<<"$_nt")" >> "$work"
  filed="${filed:+$filed, }#$maxn"
  count=$((count+1))
done <<<"$new_tickets"
mv "$work" "$TICKETS_FILE"; work=""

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
if [[ "$NEW_ONLY" != "1" && "$ranlive" == "true" && -n "$evidence" ]]; then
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

# 4. Commit ONLY the paths this landing wrote, then publish main. An operator's unrelated staged work
# stays staged and out of the commit. The record's attachments can match an ignore rule (a log file),
# so they are staged by force first. A kept block is not a resolve, and its message must not say so:
# govern::queue_stale_copy reads a `resolve #N` commit as proof that #N is gone for good.
if [[ "$NEW_ONLY" == "1" ]]; then msg="docs(tickets): file $filed from the report${N:+ on #$N}"
elif [[ "$kept" == "1" ]]; then msg="docs(tickets): land #$N in part ($pr), $unmet_n clause(s) remain"
else msg="docs(tickets): resolve #$N ($pr)"; fi
declare -a commit_paths=("$(basename "$TICKETS_FILE")" "$SEQ_FILE")
if [[ -n "$vdoc" ]]; then commit_paths+=("$vdoc"); fi
if [[ -n "$vdoc_att" && -d "$vdoc_att" ]]; then
  git -C "$commit_dir" add -f -- "$vdoc_att" || govern::log "$LABEL: could not stage the validation attachments in $vdoc_att"
  commit_paths+=("$vdoc_att")
fi
govern::publish_main "$commit_dir" "$msg" "${commit_paths[@]}" || land_rc=$?
case "$land_rc" in
  0) : ;;
  10)
    echo "$LABEL: push to origin/main failed: the commit ($msg) is on local main only and origin still carries the old queue. Reconcile ('git pull --rebase origin main && git push') before the next ticket. Do not land this report again: it would file its newTickets twice." >&2
    exit 10 ;;
  *)
    printf '%s: NOT booked: the edit is in %s but not committed, and every queue writer refuses with exit 12 while that file has uncommitted changes. Fix the cause above, then either commit the file, or restore it (git -C %q restore --staged --worktree -- %q) and land again.\n' "$LABEL" "$TICKETS_FILE" "$commit_dir" "$(basename "$TICKETS_FILE")" >&2
    _rerun_hint "the file is restored"
    exit "$land_rc" ;;
esac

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

if [[ "$NEW_ONLY" == "1" ]]; then
  echo "filed $filed from the report; no ticket block touched"
elif [[ "$kept" == "1" ]]; then
  echo "bookkept #$N: block kept with $unmet_n unmet clause(s); +$count ticket(s); validationDoc=${vdoc_rel:-none}; pr=$pr"
else
  echo "bookkept #$N: block deleted; +$count ticket(s); validationDoc=${vdoc_rel:-none}; pr=$pr"
fi
