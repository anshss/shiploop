#!/usr/bin/env bash
# Append ONE ticket to tickets.md with a collision-safe number AND persist it atomically —
# commit + CAS-push to origin/main under the SAME bookkeep lock the governor's land-resolution.sh uses.
# The number comes from the LIVE max via govern::next_ticket_number — max(tickets.md's
# highest `## #N`, governor/.ticket-seq) + 1, allocated under the bookkeep lock and persisted to
# .ticket-seq — so a manual filing can never silently reuse a number a concurrent session (or the
# governor) already took. This is THE supported manual-filing path: never hand-append `## #N` with a
# guessed/hardcoded number, and never let two sessions append to tickets.md unserialized.
#
# Atomic persist: the append used to be left UNCOMMITTED for the caller to stage, which made
# it trivial to lose. While a governor run is active, a concurrent driver's land-resolution.sh
# rewrites and pushes tickets.md on its OWN base; an uncommitted manual append was silently
# clobbered by that rewrite. Now file-ticket.sh holds the bookkeep lock for the whole
# allocate→append→commit→push, syncs onto the freshest origin/main before appending, and CAS-pushes
# its append-only commit with rebase-retry — exactly like land-resolution.sh — so the filed ticket is
# published before the lock is released
# and can never be clobbered.
#
# Usage:
#   scripts/govern/file-ticket.sh [--flow <id[,id…]>] [--flow-op validate|remove] \
#     "Short title" [Severity] < body.md
#   printf 'Where: ...\nObserved: ...\nDone when: ...\n' | scripts/govern/file-ticket.sh "Title" Low
#
# `--model` / `--effort` are NOT filing-time inputs. Model choice is made at dispatch, by the advisor:
# `npm run govern:dispatch -- <N> --model <alias>` (default sonnet), because only at dispatch is there
# evidence of how hard the work is. Both flags are still ACCEPTED and ignored with one log line so an
# older caller (or a `/setup` doc a fleet copied) degrades cleanly instead of consuming its value as
# the ticket title; queue entries carrying `**Model:**` / `**Effort:**` are likewise inert: nothing on
# the dispatch path reads them. Any OTHER leading `--flag` is rejected with a non-zero exit and
# nothing filed: the title and severity are positional, so an unrecognized flag has no meaning here
# and silently consuming it as the title files a broken ticket.
#
# Prints the allocated ticket number to stdout. Commits tickets.md + governor/.ticket-seq and pushes
# to origin/main by default. Set GOVERN_FILE_TICKET_NO_COMMIT=1 to revert to the legacy append-only
# behavior (leaves the append uncommitted for the caller to stage inside a larger filing commit) —
# but be aware that path reopens the race described above and must only be used when no governor
# run is active.
# Honors GOVERN_NO_PUSH=1 (commit locally, skip the push) and no-ops the commit entirely outside a
# git repo (tests / offline), in which case the append is left on disk like the legacy path.
# Exit 12: in commit mode, queue/tickets.md already has uncommitted changes this script did not make
# (govern::queue_foreign_changes; GOVERN_QUEUE_FOREIGN_GUARD=0 disables the check). Nothing is appended.
#
# NOTHING in this script may exit silently: an ERR trap names the failing line and cause, and one
# EXIT trap reports any exit that filed nothing (forcing it non-zero) — a silent no-op is not
# reachable. The append is only "filed" once the heading is READ BACK out of the file on disk
# (govern::_ft_verify_appended): until that runs, any exit — zero or not — is reported as a failed
# filing, so a caller can never mistake a no-op for a filed ticket number.
set -Eeuo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"

ft_filed=""   # set once the ticket is verifiably on disk; an EXIT while this is empty is a failure
ft_lock=""    # bookkeep lock to release on exit, once held
govern::_ft_err() {
  local rc="$1" line="$2" cmd="$3"
  printf '[govern ERROR] file-ticket: FAILED (exit %s) at line %s: %s\n' "$rc" "$line" "$cmd" >&2
  if [[ "$rc" == "141" ]]; then
    printf '[govern ERROR] file-ticket: exit 141 is SIGPIPE — a consumer closed a pipe while its producer was still writing. Report this: the shape is supposed to be gone.\n' >&2
  fi
}
govern::_ft_exit() {
  local rc=$?
  [[ -n "$ft_lock" ]] && govern::lock_release "$ft_lock"
  if [[ -z "$ft_filed" ]]; then
    printf '[govern ERROR] file-ticket: EXITED WITHOUT FILING (exit %s) — no ticket was appended. Do NOT record a ticket number from this run.\n' "$rc" >&2
    [[ "$rc" == "0" ]] && rc=1   # never let a no-op filing look like a success to the caller
  fi
  exit "$rc"
}
trap 'govern::_ft_err "$?" "$LINENO" "$BASH_COMMAND"' ERR
trap 'govern::_ft_exit' EXIT

flow_field=""
flow_op_field=""
# --flow, --flow-op may appear in any order before the title. --flow <id[,id…]> tags this ticket as
# a flow-registry validation; the worker is handed the flow block(s) and land-resolution.sh stamps
# the registry. --flow-op remove marks it a KILL removal ticket (land-resolution.sh tombstones the
# flow on resolve). --model/--effort are accepted-and-ignored (see the header).
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --model|--effort)
      # Deprecated: sizing is measured, not guessed at filing time. Swallow the value so it can
      # never be mistaken for the title, say so once, and carry on.
      govern::log "file-ticket: $1 is not a filing-time input, the model is chosen at dispatch (govern:dispatch --model); ignoring '${2:-}'"
      shift 2 ;;
    --flow)
      [[ -n "${2:-}" ]] || govern::die "--flow requires a value (flow-id[,flow-id…])"
      # Normalize whitespace around commas → a clean comma-list; reject spaces inside the value.
      flow_field="$(printf '%s' "$2" | tr -s ' ' | sed -E 's/ *, */,/g; s/^ +//; s/ +$//')"
      shift 2 ;;
    --flow-op)
      case "${2:-}" in
        validate) flow_op_field="" ;;                 # the default — no field emitted
        remove)   flow_op_field="remove" ;;
        "") govern::die "--flow-op requires a value (validate|remove)" ;;
        *) govern::log "file-ticket: unknown flow-op '$2' — ignoring (allowlist: validate|remove)" ;;
      esac
      shift 2 ;;
    *)
      # Unknown leading --flag: reject loudly and exit non-zero BEFORE anything is filed. The old
      # fall-through broke out of the loop instead, so the flag was consumed as the title (every
      # later positional shifted by one) and the ticket filed "successfully" with the flag as its
      # heading. The title and severity are positional; there is no --title and no --body-file.
      govern::die "unknown flag '$1'. Positional usage: file-ticket.sh \"Short title\" [Severity] < body.md (there is no --title and no --body-file: the title and severity are positional args, the body arrives on stdin)"
      ;;
  esac
done

title="${1:?ticket title required (arg 1)}"
sev="${2:-Medium}"
body="$(cat)"
[[ -n "${body//[[:space:]]/}" ]] || govern::die "ticket body required on stdin"
# Field markers are line-anchored: every extractor that reads one (govern::ticket_proposal,
# govern::ticket_precision, the Flow: latch, the severity regex) anchors on line start, so a
# bullet-prefixed marker (`- **Proposed solution:**`) was invisible to all of them, and a
# fully-specified ticket read back as "no proposed solution" through the pre-dispatch gate. The
# extractors stay STRICT; the filer normalizes instead: strip the bullet, keep the marker, so the
# stored file is always in the canonical form the extractors see. Only labels a strict reader
# consumes are normalized (GOVERN_STRICT_FIELD_LABELS): a prose bullet with a bold label stays a
# bullet. lint-tickets.sh backstops the stored file against hand-edits and older filers
# (govern::bullet_prefixed_fields).
_ft_has_bullet_field=0
while IFS= read -r _ft_line || [[ -n "$_ft_line" ]]; do
  [[ "$_ft_line" =~ $GOVERN_FIELD_MARKER_BULLET_RE ]] && { _ft_has_bullet_field=1; break; }
done <<< "$body"
if [[ "$_ft_has_bullet_field" -eq 1 ]]; then
  govern::log "file-ticket: de-bulleted bullet-prefixed field marker(s) to the canonical line-anchored form"
  body="$(printf '%s\n' "$body" | awk -v re="$GOVERN_FIELD_MARKER_BULLET_RE" '
    $0 ~ re { sub(/^[[:space:]]*[-*][[:space:]]+/, "") }
    { print }
  ')"
fi
# The emitter owns the `**Severity:**` field (it is arg 2 here), so strip any copy the caller also
# put in the body: callers routinely open a body with `**Severity:** High — <rationale>`; that
# shipped a SECOND field on open tickets, and whatever renders the ticket reads the FIRST, so the
# second is invisible dead text that can disagree with it. Any rationale is preserved as prose:
# only the marker is dropped, never the sentence after it. Line-anchored via
# GOVERN_SEVERITY_FIELD_RE, so a backticked or mid-sentence mention of the field is untouched.
# Detection runs in pure bash (line-by-line `[[ =~ ]]`), never a body piped into a quiet-mode grep:
# such a consumer exits at its first match, and on a body past the pipe buffer that SIGPIPEs the
# still-writing producer under `set -o pipefail` — silently skipping the strip on precisely the
# large bodies most likely to carry the field. The awk pipes below are unaffected: awk never exits
# before EOF here, so it can't close the pipe on its producer.
_ft_has_sev_field=0
while IFS= read -r _ft_line || [[ -n "$_ft_line" ]]; do
  [[ "$_ft_line" =~ $GOVERN_SEVERITY_FIELD_RE ]] && { _ft_has_sev_field=1; break; }
done <<< "$body"
if [[ "$_ft_has_sev_field" -eq 1 ]]; then
  govern::log "file-ticket: body carried its own \`**Severity:**\` field — the emitter writes that field, so the marker is stripped and any rationale kept as prose"
  body="$(printf '%s\n' "$body" | awk -v re="$GOVERN_SEVERITY_FIELD_RE" '
    $0 ~ re {
      sub(re, "")                                    # drop the field marker
      sub(/^[[:space:]]*/, "")
      lc = tolower($0)
      if (lc ~ /^(severe|high|medium|low)([^a-z]|$)/) {   # drop the level word the emitter re-states
        sub(/^[A-Za-z]+/, ""); sub(/^[[:space:]]*(—|–|-|:)?[[:space:]]*/, "")
      }
      if ($0 ~ /^[[:space:]]*$/) next                     # field was level-only → drop the line
    }
    { print }
  ')"
  # Collapse a leading blank line left behind by a dropped level-only field.
  body="$(printf '%s\n' "$body" | awk 'NR==1 && $0 ~ /^[[:space:]]*$/ {next} {print}')"
  [[ -n "${body//[[:space:]]/}" ]] || govern::die "file-ticket: body was nothing but a **Severity:** field — give the ticket a real body"
fi
# Kept as an empty splice slot so the two printf call sites below (legacy append-only path and the
# atomic path) stay identical in shape. No sizing field is ever emitted any more.
model_block=""
# Flow: field. Emitted in the leading field block so govern::ticket_flow_ids' anchored latch reads it.
flow_block=""
if [[ -n "$flow_field" ]]; then
  flow_block="**Flow:** $flow_field
"
fi
# Flow-op: field (only emitted for a non-default "remove" — a KILL removal ticket). Sits in the same
# leading field block so that same anchored latch + land-resolution.sh's pre-capture read it.
if [[ -n "$flow_op_field" ]]; then
  flow_block="${flow_block}**Flow-op:** $flow_op_field
"
fi

# Proposed-solution + Precision placeholder.
# Filing is not specifying: the advisor fills these in AT DISPATCH TIME, after reading the ticket,
# never at filing time — so every newly filed ticket carries the placeholder, not a guess. The
# sentinel text ("(advisor: fill in before dispatch") is what govern::ticket_proposal /
# govern::ticket_precision (lib/common.sh) recognise as "still unfilled," so an untouched
# placeholder reads as NO proposal to the pre-dispatch gate rather than as one. Appended AFTER
# the body (unlike Flow/Flow-op above): the proposal is the advisor's decision layered on top of the
# problem description, not part of the filer's own field block, and this placement keeps it well
# clear of the leading-field-block scan the Model:/Effort:/Flow: latches use.
#
# A body that already carries its own `**Proposed solution` field gets NO proposal placeholder:
# the placeholder would sit beside a real proposal in one block, and the pre-dispatch gate's
# extractor (govern::ticket_proposal) refuses a block holding more than one real proposal: an
# unfilled placeholder reads as absent there, so the duplicate would turn a gate-passing body into
# a ticket the gate refuses at dispatch. The Precision placeholder follows the same rule so a body
# stating its own precision keeps it. Detection reuses the pure-bash line scan of the Severity
# strip above (never a body piped into a quiet-mode grep: the consumer's early exit SIGPIPEs the
# producer on exactly the large bodies most likely to carry the field), and the header regex is the
# same one govern::ticket_proposal matches, so what files as "has its own" is what the gate reads.
_ft_proposed_re='^\*\*Proposed solution[^A-Za-z]'
_ft_precision_re='^\*\*Precision[^A-Za-z]'
_ft_has_prop=0
_ft_has_prec=0
while IFS= read -r _ft_line || [[ -n "$_ft_line" ]]; do
  [[ "$_ft_line" =~ $_ft_proposed_re ]] && _ft_has_prop=1
  [[ "$_ft_line" =~ $_ft_precision_re ]] && _ft_has_prec=1
done <<< "$body"
proposal_block=""
if [[ "$_ft_has_prop" -eq 1 ]]; then
  govern::log "file-ticket: body carries its own Proposed solution; placeholder not appended"
else
  proposal_block="
**Proposed solution:** _(advisor: fill in before dispatch — filing is not specifying)_"
fi
if [[ "$_ft_has_prec" -ne 1 ]]; then
  proposal_block="$proposal_block
**Precision:** _(advisor: stated | scoped | open — filled at dispatch time)_"
fi
proposal_block="$proposal_block
"

commit_dir="$(cd "$(dirname "$TICKETS_FILE")" && pwd)"
SEQ_FILE="${GOVERN_TICKET_SEQ_FILE:-$GOVERNOR_DIR/.ticket-seq}"
BK_LOCK="${GOVERN_BOOKKEEP_LOCK:-$GOVERNOR_DIR/.bookkeep.lock}"

# Outcome assertion, not a proxy: the append is only "filed" once the heading is READ BACK out of
# the file on disk. This is also what arms $ft_filed — until it runs, the EXIT trap above treats
# any exit, zero or not, as a failed filing and says so.
govern::_ft_verify_appended() { # $1 = allocated number
  local n="$1" heads
  heads="$(grep -cE "^## #$n[[:space:]]" "$TICKETS_FILE" 2>/dev/null || true)"
  [[ "$heads" == "1" ]] || govern::die "file-ticket: append verification FAILED — $TICKETS_FILE holds $heads headings matching '## #$n' (expected exactly 1). NOTHING was filed under that number."
  ft_filed="$n"
  govern::log "file-ticket: filed #$n — '$title' [$sev], $(printf '%s\n' "$body" | wc -l | tr -d ' ') body lines appended to $TICKETS_FILE"
}

if [[ "${GOVERN_FILE_TICKET_NO_COMMIT:-0}" == "1" ]]; then
  # Legacy append-only path (explicit opt-in). Still routes numbering through the shared allocator
  # (which takes the bookkeep lock itself) so the number stays collision-safe; just leaves the
  # append uncommitted for the caller to stage. Prefer the default atomic path while a run is active.
  n="$(govern::next_ticket_number "$TICKETS_FILE")"
  printf '\n## #%s — %s\n\n**Severity:** %s\n%s%s\n%s\n%s\n---\n' "$n" "$title" "$sev" "$model_block" "$flow_block" "$body" "$proposal_block" >> "$TICKETS_FILE"
  govern::_ft_verify_appended "$n"
  echo "$n"
  exit 0
fi

# Hold the bookkeep lock across the ENTIRE allocate→append→commit→push so a concurrent
# land-resolution.sh run can't read tickets.md on a stale base and clobber our append.
# mkdir-mutex; reclaim a crashed holder's lock after 5min. Non-fatal if busy >60s — proceed degraded,
# same as land-resolution.sh.
govern::lock_acquire "$BK_LOCK" 60 300 || govern::log "file-ticket: bookkeep lock busy >60s — proceeding (degraded)"
ft_lock="$BK_LOCK"   # released by govern::_ft_exit (the single EXIT trap installed at the top)

# Refuse to commit a tickets file that already carries uncommitted changes: the pathspec commit below
# takes the whole on-disk file, so a block something else wrote would be published as part of this
# filing. Checked before the pre-edit sync (the pull would carry the foreign edit through). Exit 12;
# nothing is appended, stashed, discarded or committed. The NO_COMMIT path above leaves the commit
# (and this check) to its caller.
_stale="$(govern::queue_stale_copy "$TICKETS_FILE")"
if [[ -n "$_stale" ]]; then
  govern::queue_stale_refusal "file-ticket" "$_stale"
  exit 12
fi
_foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
if [[ -n "$_foreign" ]]; then
  govern::queue_foreign_refusal "file-ticket" "$_foreign"
  exit 12
fi

# Informational: a live governor run holds the run lock. We commit+push atomically under the
# bookkeep lock, so the filing is SAFE — but surface it so the operator knows a driver is active.
RUN_LOCK="${GOVERN_LOCK:-$GOVERNOR_DIR/.govern.lock}"
if [[ -d "$RUN_LOCK" ]]; then
  _hpid="$(sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' "$RUN_LOCK/holder" 2>/dev/null || true)"
  if [[ -n "$_hpid" ]] && kill -0 "$_hpid" 2>/dev/null; then
    govern::log "file-ticket: a live governor run holds $RUN_LOCK (pid $_hpid) — filing under the bookkeep lock and committing+pushing atomically so the new ticket survives its resolve"
  fi
fi

# Pre-edit sync: rebase local main onto origin/main BEFORE appending so the new block is computed
# against the FRESHEST origin/main and the CAS-push below replays cleanly (mirrors land-resolution.sh step 0).
# Guarded + non-fatal: skipped in a remoteless test repo and under GOVERN_NO_PUSH=1.
if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git -C "$commit_dir" remote get-url origin >/dev/null 2>&1; then
  git -C "$commit_dir" pull --ff-only origin main >/dev/null 2>&1 \
    || git -C "$commit_dir" pull --rebase origin main >/dev/null 2>&1 \
    || { git -C "$commit_dir" rebase --abort >/dev/null 2>&1 || true
         govern::log "file-ticket: pre-edit ff-pull AND rebase-pull failed — local main diverged from origin/main; reconcile ('git pull --rebase origin main && git push') before filing"; }
fi

# Allocate the next number under the already-held lock (the mkdir mutex is NOT reentrant, so tell the
# allocator to skip re-acquiring it), then append the block.
n="$(GOVERN_BOOKKEEP_LOCK_HELD=1 govern::next_ticket_number "$TICKETS_FILE")"

# Cheap word-overlap duplicate flag — NEVER blocks filing, purely advisory. Confirmed gap: zero
# dedup existed before this (only collision-safe numbering + a heading-collision lint), which is
# exactly how two tickets got filed for the identical root cause before, needing a manual supervisor
# merge. Tokenize the new title and every existing `## #N — Title` heading
# (lowercase, non-alnum stripped, short/stopword tokens dropped); if over half the new title's
# words already appear in one existing heading, prepend a `⚠ possible duplicate of #M` marker to
# the body — read-only against TICKETS_FILE, no lock/append semantics touched.
govern::_dup_title_words() { # title -> sorted unique lowercase words, len>2, common stopwords dropped
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9' '\n' \
    | awk 'length($0)>2 && !/^(the|and|for|with|from|this|that|into|onto|over|your|have|does|when|only|ever|never|both)$/' \
    | sort -u
}
# Scan an ALREADY-COLLECTED `<num>\t<title>` stream; echo "<label>#N" on the first hit, nothing on
# no match. Every caller below collects its producer into a variable FIRST and feeds it here as a
# here-string, so an early hit has no live producer left to SIGPIPE (a `break`/`return` on the
# first hit would close a still-writing pipe: exit 141 under pipefail).
govern::_dup_scan() { # $1 = label prefix (""|"parked "|"previously-filed "), $2 = the stream
  local label="$1" stream="$2" hnum htitle ex_words shared
  [[ -n "$stream" ]] || return 0
  while IFS=$'\t' read -r hnum htitle; do
    [[ -n "$hnum" ]] || continue
    ex_words="$(govern::_dup_title_words "$htitle")"
    shared="$(comm -12 <(printf '%s\n' "$new_words") <(printf '%s\n' "$ex_words") | grep -c . || true)"
    if [[ "$shared" -gt 0 ]] && awk -v s="$shared" -v n="$new_count" 'BEGIN{exit !(s/n >= 0.5)}'; then
      printf '%s#%s' "$label" "$hnum"; return 0
    fi
  done <<< "$stream"
  return 0
}
govern::_dup_headings() { # $1 = queue file -> "<num>\t<title>" stream
  grep -E '^##[[:space:]]+#[0-9]+[[:space:]]*[—-]' "$1" 2>/dev/null \
    | sed -E 's/^##[[:space:]]+#([0-9]+)[[:space:]]*[—-][[:space:]]*/\1\t/' || true
}
# Path overlap: the same file named in the new ticket's Where line and an open ticket's Where line
# is a duplicate signal even when the titles share no words. A path is a token with a slash and a
# file extension; echoes "#M (both name <path>)" on the first open ticket sharing one.
govern::_dup_where_blocks() { # stdin: text -> "<num>\t<Where field joined on spaces>" per ticket (num 0 before any heading)
  awk 'BEGIN { num=0; inw=0 }
    function flush() { if (inw) { print num "\t" blk; inw=0 } }
    /^##[[:space:]]+#[0-9]+/ { flush(); match($0, /#[0-9]+/); num=substr($0, RSTART+1, RLENGTH-1); next }
    /^##[[:space:]]/ || /^---[[:space:]]*$/ { flush(); next }
    /^[[:space:]]*(\*\*)?Where:/ { flush(); inw=1; blk=$0; next }
    inw && (/^[[:space:]]*\*\*[^*]+:\*\*/ || /^[A-Z][A-Za-z -]{0,30}:/) { flush(); next }
    inw { blk = blk " " $0 }
    END { flush() }'
}
govern::_dup_paths_in() { # stdin: text -> sorted unique paths
  grep -oE '[A-Za-z0-9_.~@-]+(/[A-Za-z0-9_.@~-]+)+\.[A-Za-z0-9]+' | sort -u || true
}
govern::_dup_path_scan() { # $1 = queue file, $2 = the new ticket's paths
  local hnum wline shared
  [[ -n "$2" ]] || return 0
  while IFS=$'\t' read -r hnum wline; do
    [[ -n "$hnum" ]] || continue
    shared="$(comm -12 <(printf '%s\n' "$2") <(printf '%s\n' "$wline" | govern::_dup_paths_in) | sed -n 1p)"
    if [[ -n "$shared" ]]; then printf '#%s (both name %s)' "$hnum" "$shared"; return 0; fi
  done <<< "$(govern::_dup_where_blocks < "$1")"
  return 0
}
dup_of=""
new_words="$(govern::_dup_title_words "$title")"
new_count="$(printf '%s\n' "$new_words" | grep -c . || true)"
if [[ "$new_count" -gt 0 ]]; then
  [[ -f "$TICKETS_FILE" ]] && dup_of="$(govern::_dup_scan '' "$(govern::_dup_headings "$TICKETS_FILE")")"
  [[ -z "$dup_of" && -f "$TICKETS_PARKED_FILE" ]] \
    && dup_of="$(govern::_dup_scan 'parked ' "$(govern::_dup_headings "$TICKETS_PARKED_FILE")")"
  if [[ -z "$dup_of" ]] && git -C "$commit_dir" rev-parse --git-dir >/dev/null 2>&1; then
    # Closed-ticket ledger, for free: every ticket ever filed left a commit subject behind, and
    # numbers are monotonic so a hit is unambiguous even though the block itself was deleted.
    # Collected first — `git log` over thousands of commits is the biggest producer in this
    # script, and it is the one an early hit would SIGPIPE if the scan streamed it live.
    ledger="$(git -C "$commit_dir" log --max-count=4000 --format=%s -- "$(basename "$TICKETS_FILE")" 2>/dev/null \
                | sed -nE 's/^docs\(tickets\): file #([0-9]+)[[:space:]]*[—-][[:space:]]*(.+)$/\1\t\2/p' || true)"
    dup_of="$(govern::_dup_scan 'previously-filed ' "$ledger")"
  fi
fi
if [[ -z "$dup_of" && -f "$TICKETS_FILE" ]]; then
  dup_of="$(govern::_dup_path_scan "$TICKETS_FILE" "$(printf '%s\n' "$body" | govern::_dup_where_blocks | cut -f2- | govern::_dup_paths_in)")"
fi
if [[ -n "$dup_of" ]]; then
  govern::log "file-ticket: new ticket #$n overlaps existing $dup_of — flagging as a possible duplicate (still filing)"
  body="⚠ possible duplicate of $dup_of — read that entry before working this one, and merge into it rather than working both. A \`parked\`/\`previously-filed\` hit is NOT in the live queue: look in the parked tickets file, or \`git log -S'## #N' -- <tickets-file>\` for a ticket already resolved and deleted.

$body"
fi

printf '\n## #%s — %s\n\n**Severity:** %s\n%s%s\n%s\n%s\n---\n' "$n" "$title" "$sev" "$model_block" "$flow_block" "$body" "$proposal_block" >> "$TICKETS_FILE"
govern::_ft_verify_appended "$n"

# Commit tickets.md + .ticket-seq and CAS-push to origin/main with rebase-retry, so the filed ticket
# can never be left uncommitted (and thus clobbered by a concurrent land-resolution.sh run). Mirrors
# land-resolution.sh's step-4/5. pathspec-scoped commit — never sweeps up unrelated staged changes. Guarded + non-fatal:
# no-op outside a git repo (tests/offline; append stays on disk), commits locally but skips the push
# under GOVERN_NO_PUSH=1 / no origin.
if git -C "$commit_dir" rev-parse --git-dir >/dev/null 2>&1; then
  ( cd "$commit_dir"
    git add -- "$(basename "$TICKETS_FILE")" >/dev/null 2>&1 || true
    git add -- "$SEQ_FILE" >/dev/null 2>&1 || true   # absolute path; no-op if outside the repo (tests)
    # A pathspec git cannot match fails the WHOLE commit, and the `|| true` below would hide that:
    # a seq file outside this repo (or ignored by it) left the filing uncommitted, and the next
    # filing's foreign-changes guard then refused with exit 12. So when git does not track the seq
    # file here, the commit names the tickets file alone (named twice, which git accepts). This
    # runs inside the subshell, so SEQ_FILE outside it is untouched.
    git ls-files --error-unmatch -- "$SEQ_FILE" >/dev/null 2>&1 || SEQ_FILE="$(basename "$TICKETS_FILE")"
    git commit -q -m "docs(tickets): file #$n — $title" -- "$(basename "$TICKETS_FILE")" "$SEQ_FILE" >/dev/null 2>&1 || true
    if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git remote get-url origin >/dev/null 2>&1; then
      # CAS-with-retry: if origin advanced under us (a concurrent driver's land-resolution.sh run / another filing
      # pushed), rebase our append-only commit onto the new origin/main and retry — a LOOP, not a
      # single try, so two+ racers can't exhaust one retry and leave our append unpushed. The append
      # is at end-of-file and the seq bump is monotonic, so the rebase replays cleanly. NEVER
      # force-push; exhausting all retries logs one clear reconcile message.
      pushed=0
      for _attempt in 1 2 3 4 5; do
        if git push origin HEAD:main >/dev/null 2>&1; then pushed=1; break; fi
        git pull --rebase origin main >/dev/null 2>&1 || { git rebase --abort >/dev/null 2>&1 || true; break; }
      done
      if [[ "$pushed" != "1" ]]; then
        govern::log "file-ticket #$n: push to origin/main failed after 5 rebase-retries — local main now ahead/diverged; reconcile ('git pull --rebase origin main && git push'). The ticket IS committed locally, so it is not lost."
      fi
    fi )
fi

echo "$n"
