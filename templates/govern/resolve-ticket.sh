#!/usr/bin/env bash
# resolve-ticket.sh — the SESSION-SIDE resolve path for ticket N.
#
# A worker stops at PR-open plus a report; nothing else finishes the job for a plain Claude Code
# session. This script is that missing step: hand it the exact report a worker
# produced, and it awaits CI, merges, refuses any needed prod migration with ONE message,
# and lands the ticket.
#
# Usage:  printf '%s' "$report" | resolve-ticket.sh <N> [--no-merge] [--migration-applied] [--accept-unmet]
#         resolve-ticket.sh <N> [flags]            (no stdin: reads governor/reports/<N>.json)
#   <N>          the ticket number.
#   --no-merge   skip the CI-await + merge steps for a PR the OPERATOR already merged (or
#                deliberately left open) by hand — go straight to landing.
#   --migration-applied   sets MIGRATION_APPLIED=1 for the migration step.
#   --accept-unmet        sets ACCEPT_UNMET=1 for the landing step.
#                Both combine with --no-merge.
#   stdin        optional when governor/reports/<N>.json exists (stdin wins when given). A stdin that
#                sends nothing for GOVERN_RESOLVE_STDIN_WAIT_S seconds (default 10) counts as not given.
#                The worker's JSON report, the EXACT shape land-resolution.sh consumes:
#                .prs[] (a legacy .pr is still read), .status, .lessonPatch, .newTickets[], .validation.*
#                Accepted `.pr` shapes (an ambiguous contract once let a present-but-
#                unparseable `.pr` silently land as "no PR", deleting a queue block with the PR
#                still open, unmerged):
#                  * absent / null            — no PR at all (see `.prs[]`), e.g. omit the field.
#                  * an OBJECT                  {"repo":"alpha","number":42,"url":"https://github.com/acme/alpha/pull/42"}
#                                               — `.repo` + `.number` required, `.url` optional.
#                  * a bare INTEGER             42
#                                               — the shape a worker naturally emits when it only
#                                               knows the number; the repo is resolved from the
#                                               workspace's configured repos (govern::resolve_pr_repo).
#                Anything else present (a non-numeric string, an object missing `.repo`/`.number`,
#                an integer no configured repo has open) is a HARD REFUSAL before any bookkeeping —
#                never treated as "no PR". `.prs[]` entries follow the same OBJECT shape.
#
# What it does, in order:
#   1. A report whose status is not "resolved" lands nothing and exits 2: read the worker's output
#      directly. Its outcome (`failed` or `parked`) is written to ticket-history.jsonl first, one row
#      per ticket a group report names, and the saved report moves to reports/<N>.<epoch>.json.
#   2. Normalize `.pr` into {repo,number,url}, or REFUSE: a `.pr` that is present but not
#      one of the accepted shapes (see the stdin contract above) must never fall through to the
#      "no PR" path — that silent fall-through once deleted a queue block while the PR sat open,
#      unmerged. This runs BEFORE any bookkeeping, so a refusal here leaves tickets.md untouched.
#   3. PR-hygiene backstop: strip a leaked internal #N reference from the PR's title/body, and warn
#      if a Claude spec/plan artifact leaked into the diff. Scoped to the single reported .pr (not
#      every PR a multi-repo ticket opened).
#   4. The validation-evidence gate (no live-test evidence / gate measured a negative):
#      refuse to land, explain which of the two rules tripped, exit non-zero. A refusal here is a
#      product-judgment call the worker must never make for itself.
#   5. Await CI + merge EVERY PR the report names (.pr + .prs[]), via the EXISTING await-ci.sh /
#      merge-pr.sh — never reimplemented here. merge-pr.sh's exit code is honoured exactly:
#        0 merged · 2 human-merge/PR-only · 3 CI red/pending · 4 CI or PR state unverifiable ·
#        5 external-PR-blocked · 6 left-open (GOVERN_AUTONOMY observe/pr-only) ·
#        7 stale-pr-head · 8 wrong-base · 9 ci-refused-account
#      rc 2 and rc 6 are LEFT OPEN BY DESIGN, not refusals: the PR is deliberately not this
#      harness's to merge, so the ticket still lands with the PR surfaced in the history note,
#      and books it resolved. rc 3/4/5/7/8 (and anything unexpected) mean the PR is not
#      known-good: do NOT land, print what happened and why, exit non-zero so the session can act.
#      rc 9 (GitHub refused the CI jobs for an account reason before they ran) PARKS the ticket
#      naming that refusal, exit 3: no code change fixes it, so it is never reported as red CI.
#      On rc 3, also print ci-log.sh's bounded excerpt of the failing run on stderr, alongside the
#      refusal, so the reader gets the actual failure instead of re-dispatching blind to find
#      it. ci-log.sh is fail-open, so this never changes the refusal itself.
#      After a merge succeeds, the post-merge gate (post-merge-check.sh,
#      GOVERN_POST_MERGE_GATE/GOVERN_POST_MERGE_CMD) re-checks the freshly fetched merged ref
#      before the landing is bookkept; a failed or unverifiable check refuses the landing like any
#      other refusal — the PR is already merged, so the disposition says merged-but-blocked, not
#      landed.
#      A refusal is not a failure of this script, it is information: the interactive session (or the
#      operator) decides what to do next, then re-runs this script (plain, once the refusal clears,
#      or with --no-merge once they handled it by hand).
#   6. If the report needs a prod migration, refuse with the ONE message ("needs a prod migration
#      (<name>): apply it by hand, then re-run with --no-merge"). There is no migrate command and
#      no apply path anywhere anymore: every migration is a human's to apply. Exception: an
#      additive migration on a local-first repo ships as auto-applying code in the merged PR, so
#      no refusal fires for it.
#   6b. If the report names `rootScope.commits` (root-only work with no PR of its own — a fix
#       confined to scripts/**, governor/**), cherry-pick them onto local main here; refuse if any
#       commit reaches into a sub-repo path or the cherry-pick fails. Then refuse the WHOLE resolve,
#       before any bookkeeping, if a report claiming "resolved" produced no PR, no landed
#       root-scope commit, no lessonPatch and no applied migration (GOVERN_ALLOW_EMPTY_RESOLVE=1
#       overrides a genuinely deliberate no-op).
#   6c. (before any merge, see step 5) Pre-flight: if queue/tickets.md has uncommitted changes this
#       run did not make, refuse with exit 12 and merge nothing (GOVERN_QUEUE_FOREIGN_GUARD=0
#       disables the check). A refusal after a merge ("PR merged; queue not booked") also exits 12;
#       clear the file and re-run with --no-merge to book it.
#   6d. (before any merge, see step 5) If the report NAMES a PR (.pr or .prs[]) but the merge path
#       collected no PR row for it (the two consumers of the same field disagree — typically a
#       .repo that names no configured repo), refuse with exit 13 and merge nothing: landing would
#       delete the queue block against a PR that never merged. Exit 13, NOT 12, because the 6c
#       guard owns 12; a caller can tell "tickets.md is dirty" from "the reported PR never reached
#       the merge set".
#   6e. (before any merge, see step 5) If the report carries a tickets[] array whose entries are
#       not all objects {ticket:<number>,status:<string>,note?} (or bare numbers equal to THIS
#       ticket: a one-member batch), refuse with exit 14 and merge nothing — a malformed array
#       (observed live: "tickets":["114"], a bare STRING array) can never land, so spending the
#       merge on it only strands a merged PR with an unbooked ticket. The landing-stage classifier
#       (step 7's exit 14) remains as defense-in-depth behind this gate.
#   7. Only once every PR is merged (or --no-merge) and the migration step (if any) succeeded:
#      pipe the report into land-resolution.sh <N> — the actual tickets.md edit + commit + push.
#      A non-empty report `.tickets` array lands PER TICKET (see the loop below). Two shapes refuse
#      BEFORE any bookkeeping rather than land nothing while claiming success:
#        exit 14: the array is non-empty but yields no parseable {ticket,status} entries and is
#                 not a bare-number echo of this ticket (["junk"], [{}]), a shape the loop would
#                 silently zero-iterate. The 6e pre-flight refuses the same shapes BEFORE any
#                 merge; this check is the defense-in-depth backstop at landing time.
#        exit 15: booked nothing: no land-resolution call succeeded (every group member
#                 parked/failed), so no "resolved" history row and no "landed" print.
#        exit 16: the resolve commit is on local main but land-resolution.sh could not push it to
#                 origin/main (its exit 10): origin still shows the ticket open until reconciled.
#      After the landing succeeds (step 7), the report's ROOT-level lessonPatch is applied by the
#      split-off lesson-route.sh, which commits the lesson as its own commit. A routing failure
#      (e.g. an at-budget appendix refusal) is PRINTED to the caller — loud, at resolve's own
#      output level, never buried in a bookkeep log line — but does not fail the resolve: the
#      landing already happened, so the ticket stays booked and the lesson is re-applied by hand
#      or on a --no-merge re-run.
#   8. Worker-boundary cleanup that belongs wherever a worker's resolution actually lands: tear down
#      the ticket's worktree (its dispatch record, else the report's rootScope.worktree). A worktree
#      with a live process inside is KEPT and the process named; `worktree:rm --sweep` takes it
#      once it is idle. The report's PRs are copied into the record first, so a kept worktree's
#      record still says which PRs merged.
#   9. Record the outcome into ticket-history.jsonl, in the
#      {ticket,run,status,ts} shape every reader expects.
#
# Kill switch: GOVERN_RESOLVE_TICKET=0 refuses to run at all (exit 1) — there is no sensible
# "quiet no-op" for the one script that lands a resolution; a silent skip here would look like a
# successful land to anyone not reading stderr.
set -euo pipefail
# The queue, the ledger and the saved reports live in the main checkout; a run from inside a worker's
# worktree would leave them in a tree that is about to be removed.
# shellcheck disable=SC2034  # read by common.sh
GOVERN_USE_MAIN_CHECKOUT=1
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"
govern::require jq

if [[ "${GOVERN_RESOLVE_TICKET:-1}" == "0" ]]; then
  echo "resolve-ticket: disabled (GOVERN_RESOLVE_TICKET=0) — not landing anything" >&2
  exit 1
fi

RT_USAGE="usage: resolve-ticket.sh <N> [--no-merge] [--migration-applied] [--accept-unmet]"
NO_MERGE=0
# shellcheck disable=SC2034  # parsed here for the migration step
MIGRATION_APPLIED=0
# shellcheck disable=SC2034  # parsed here for the landing step
ACCEPT_UNMET=0
N=""
PR_DISPOSITIONS=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-merge) NO_MERGE=1; shift ;;
    --migration-applied) MIGRATION_APPLIED=1; shift ;;
    --accept-unmet)      ACCEPT_UNMET=1; shift ;;
    [0-9]*)     N="$1"; shift ;;
    *)          govern::die "$RT_USAGE" ;;
  esac
done
[[ "$N" =~ ^[0-9]+$ ]] || govern::die "$RT_USAGE (ticket number required)"

# The report comes from stdin when stdin carries one (it always wins), else from the report file the
# SubagentStop capture wrote for this ticket. A terminal stdin is never read: there is nothing to wait for.
REPORT_FILE="$GOVERNOR_DIR/reports/$N.json"
REPORT_SHAPE='{ status, prs: [{ repo, number, url }], validation, newTickets[] }'
report=""
# The seconds govern::read_stdin_bounded waits for the first line, for the message below.
STDIN_WAIT_S="${GOVERN_RESOLVE_STDIN_WAIT_S:-10}"
[[ "$STDIN_WAIT_S" =~ ^[1-9][0-9]*$ ]] || STDIN_WAIT_S=10
if [[ ! -t 0 ]]; then
  if govern::read_stdin_bounded report; then
    [[ -n "${report//[[:space:]]/}" ]] || report=""
  else
    echo "resolve-ticket #$N: nothing arrived on stdin in ${STDIN_WAIT_S}s — looking for the saved report instead" >&2
  fi
fi
report_src="stdin"
if [[ -z "$report" && -s "$REPORT_FILE" ]]; then
  report="$(cat "$REPORT_FILE")"
  report_src="$REPORT_FILE"
fi
[[ -n "$report" ]] || govern::die "resolve-ticket #$N: no report on stdin and none at $REPORT_FILE. Pipe the worker's final JSON message in, or wait for the worker to finish so its report lands in that file. Expected shape: $REPORT_SHAPE"
jq -e . >/dev/null 2>&1 <<<"$report" || govern::die "resolve-ticket #$N: the report from $report_src is not valid JSON (expected the worker's final JSON message, shape: $REPORT_SHAPE)"

# What the worker says it delivered against the ticket's Done-when clauses, printed beside them for
# the advisor to compare before anything lands. Prints only: it never refuses a resolve. A report
# with neither `doneWhen` nor `mainCheckout` prints nothing.
rt_print_delivery_notes() {
  local dw mc clauses
  dw="$(jq -r '(.doneWhen // []) | if type == "array" then .[] else empty end
    | if type == "object" then "  [\(.verdict // "?")] \(.clause // "") -- \(.evidence // "")" else "  \(.)" end' <<<"$report" 2>/dev/null || true)"
  if [[ -n "$dw" ]]; then
    clauses="$(govern::ticket_block "$N" "$TICKETS_FILE" 2>/dev/null \
      | awk '/^[[:space:]]*(-[[:space:]]+)?[*]{0,2}Done when/{g=1; sub(/^[^:]*:[*]{0,2}[[:space:]]*/, ""); if (NF) print; next} g && /^[*][*][A-Za-z][^*]*:?[*][*]/{exit} g && /^---[[:space:]]*$/{exit} g && NF{print}' || true)"
    printf 'resolve-ticket #%s: the ticket'"'"'s Done-when clauses:\n%s\n' "$N" "${clauses:-  (none found in the ticket block)}" >&2
    printf 'resolve-ticket #%s: the worker'"'"'s doneWhen verdicts:\n%s\n' "$N" "$dw" >&2
  fi
  mc="$(jq -r '(.mainCheckout // []) | if type == "array" then .[] else empty end | "  \(.)"' <<<"$report" 2>/dev/null || true)"
  [[ -z "$mc" ]] || printf 'resolve-ticket #%s: the worker edited gitignored files in the main checkout (not committed, review them):\n%s\n' "$N" "$mc" >&2
  return 0
}

# ── ticket-history.jsonl writer ─────────────────────────────────────────────────────────────────
# Writes the cross-run history (ticket-history.jsonl), in the {ticket,run,status,ts} shape plus
# tokens/costUsd/model/effort/attempt/usageSource/churn/repos. "run" falls back to "manual" exactly
# like land-resolution.sh's own --source string does when GOVERN_RUN_DIR is unset.
#
# Usage comes from the worker's own stream when it has one (a worker.jsonl). A worker
# dispatched in-session has none: it is a sidechain whose transcript lives under the advisor's
# session, and worker-report-capture.sh records that transcript's path per ticket in
# governor/agents/<N>/<agent-id>.json. rt_subagent_usage sums those records, oldest agent first,
# so a first attempt and a retry both count. The stream wins when both exist: the same numbers must
# never be counted twice. For the same reason an agent counts on one row only, across all tickets: a
# group's worker is recorded under every member, and a retry's row follows the failed attempt's. A row
# counts the agents no earlier row counted; when there are none left, its token fields are null and
# `spendOf` names the ticket whose row holds them.
rt_subagent_usage() { # -> one usage JSON for every agent recorded against $N (never fails)
  local ts tp usage=()
  while IFS=$'\t' read -r ts tp; do
    [[ -n "$tp" ]] || continue
    usage+=("$(govern::subagent_usage "$tp" 2>/dev/null)")
  done < <(rt_agent_transcripts)
  [[ "${#usage[@]}" -gt 0 ]] || usage=('{"tokens":null,"costUsd":null,"model":null,"usageByModel":{},"usageSource":"none"}')
  govern::usage_merge ${usage[@]+"${usage[@]}"}
  return 0
}

rt_spent_agents() { # <ids-json> -> [{id, ticket}] for each id an earlier row already counted
  local out=""
  if [[ -f "$TICKET_HISTORY_FILE" ]]; then
    out="$(jq -Rnc --argjson ids "$1" '
      [ inputs | fromjson? | objects
        | select(.spendOf == null and .tokens != null and .usageSource != "result" and (.agentIds | type) == "array") ] as $r
      | [ $ids[] as $i | first($r[] | select(.agentIds | index([$i]) != null) | {id: $i, ticket}) ]' \
      "$TICKET_HISTORY_FILE" 2>/dev/null || true)"
  fi
  [[ "$out" == \[* ]] || out='[]'
  printf '%s' "$out"
  return 0
}

# The transcripts of $N's recorded agents, oldest first, as "ts<TAB>path" lines. An agent listed in
# RT_SKIP_AGENTS, a JSON array rt_history_enrich sets, is left out.
RT_SKIP_AGENTS='[]'
rt_agent_transcripts() {
  local f
  for f in "$GOVERNOR_DIR/agents/$N"/*.json; do
    [[ -f "$f" ]] || continue
    jq -r --argjson skip "$RT_SKIP_AGENTS" '(.agent_id // "") as $i | select($skip | index([$i]) == null)
      | [(.ts // 0), (.transcript // "")] | @tsv' "$f" 2>/dev/null || true
  done | sort -n
  return 0
}

# The ticket's elapsed time and turn count, read from the same agent transcripts rt_subagent_usage
# sums: elapsedMs runs from the earliest entry timestamp to the latest across all of them, turns is
# the number of distinct assistant message ids. Both null when no recorded transcript is readable.
rt_agent_timing() { # -> {"elapsedMs": n|null, "turns": n|null} (never fails)
  local ts tp files=()
  while IFS=$'\t' read -r ts tp; do
    [[ -n "$tp" && -s "$tp" ]] && files+=("$tp")
  done < <(rt_agent_transcripts)
  if [[ "${#files[@]}" -gt 0 ]]; then
    { LC_ALL=C tr -d '\000' < <(cat "${files[@]}" 2>/dev/null) | LC_ALL=C grep -a . || true; } \
      | jq -Rcs '
          def epoch: sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null;
          [ split("\n")[] | fromjson? | select(type == "object") ] as $e
          | [ $e[] | .timestamp | select(type == "string") | epoch | select(. != null) ] as $t
          | { elapsedMs: (if ($t | length) > 0 then (($t | max) - ($t | min)) * 1000 else null end),
              turns: (if ($e | length) > 0
                      then ([ $e[] | select(.type == "assistant") | .message.id // empty ] | unique | length)
                      else null end) }' 2>/dev/null \
      || echo '{"elapsedMs":null,"turns":null}'
  else
    echo '{"elapsedMs":null,"turns":null}'
  fi
  return 0
}

# The ticket's first reported PR with its open and merge times: {pr, prCreatedAt, prMergedAt}. The
# number comes from the report; the two times from the PR itself, null when gh cannot answer.
rt_pr_times() { # -> {"pr": n|null, "prCreatedAt": s|null, "prMergedAt": s|null} (never fails)
  local first num repo view='{}'
  first="$(govern::report_prs - <<<"$report" 2>/dev/null | sed -n '1p')"
  num="$(jq -r '.number // ""' <<<"${first:-null}" 2>/dev/null || true)"
  repo="$(jq -r '.repo // ""' <<<"${first:-null}" 2>/dev/null || true)"
  if [[ "$num" =~ ^[0-9]+$ ]]; then
    if declare -F govern::pr_times >/dev/null 2>&1 && [[ -n "$repo" ]]; then
      view="$(govern::pr_times "$repo" "$num" 2>/dev/null || true)"
      [[ "$view" == \{* ]] || view='{}'
    fi
    jq -nc --argjson n "$num" --argjson v "$view" \
      '{pr: $n, prCreatedAt: ($v.createdAt // null), prMergedAt: ($v.mergedAt // null)}' 2>/dev/null \
      || echo '{"pr":null,"prCreatedAt":null,"prMergedAt":null}'
  else
    echo '{"pr":null,"prCreatedAt":null,"prMergedAt":null}'
  fi
  return 0
}

rt_history_enrich() { # -> json extra fields (tokens/costUsd/model/effort/attempt/usageSource/churn/repos/usageByModel/agentIds/elapsedMs/turns/pr times/mode/spendOf)
  local logdir jsonl extra ids='[]' spent='[]' fresh spend_of=null mode=worker attempt=1
  # agentIds name the in-session subagents whose usage the row carries (empty when none are recorded).
  if [[ -d "$GOVERNOR_DIR/agents/$N" ]]; then
    ids="$(for f in "$GOVERNOR_DIR/agents/$N"/*.json; do
             [[ -f "$f" ]] || continue
             jq -r '.agent_id // empty' "$f" 2>/dev/null || true
           done | jq -Rsc 'split("\n") | map(select(length > 0))' 2>/dev/null || echo '[]')"
    [[ -n "$ids" ]] || ids='[]'
  fi
  logdir="$(govern::worker_logdir "$N")"
  jsonl="$logdir/worker.jsonl"
  extra="$(govern::stream_usage "$jsonl" 2>/dev/null || echo '{}')"
  [[ -n "$extra" ]] || extra='{}'
  if [[ "$(printf '%s' "$extra" | jq -r '.usageSource // "none"' 2>/dev/null)" == "none" ]]; then
    # No agent and no stream: the session did the work itself, and its time is the session's.
    [[ "$ids" != "[]" ]] || mode=direct
    spent="$(rt_spent_agents "$ids")"
    fresh="$(jq -nc --argjson i "$ids" --argjson s "$spent" '$i - ($s | map(.id))' 2>/dev/null || printf '%s' "$ids")"
    if [[ "$spent" != "[]" && "$fresh" == "[]" ]]; then
      spend_of="$(jq -r '.[0].ticket' <<<"$spent")"
    elif [[ "$spent" != "[]" ]]; then
      RT_SKIP_AGENTS="$(jq -c 'map(.id)' <<<"$spent")"
      ids="$fresh"
    fi
    extra="$(rt_subagent_usage 2>/dev/null || true)"
    [[ -n "$extra" ]] || extra='{}'
  fi
  if [[ -f "$TICKET_HISTORY_FILE" ]]; then
    attempt="$(jq -Rn --argjson t "$N" '[ inputs | fromjson? | objects | select(.ticket == $t) ] | length + 1' "$TICKET_HISTORY_FILE" 2>/dev/null || echo 1)"
  fi
  local repos nrepos nself _r churn
  repos="$(govern::report_prs - <<<"$report" | jq -sc 'map(.repo // empty) | map(select(. != "")) | unique' 2>/dev/null || echo '[]')"
  [[ "$repos" == "null" || -z "$repos" ]] && repos='[]'
  churn='null'
  nrepos="$(printf '%s' "$repos" | jq 'length' 2>/dev/null || echo 0)"
  if [[ "${nrepos:-0}" -gt 0 ]]; then
    nself=0
    while IFS= read -r _r; do [[ -n "$_r" ]] && govern::is_selfref_repo "$_r" && nself=$((nself+1)); done \
      < <(printf '%s' "$repos" | jq -r '.[]' 2>/dev/null || true)
    if [[ "$nself" -eq "$nrepos" ]]; then churn=true; else churn=false; fi
  fi
  local timing prt
  timing="$(rt_agent_timing 2>/dev/null || echo '{}')"; [[ -n "$timing" ]] || timing='{}'
  prt="$(rt_pr_times 2>/dev/null || echo '{}')"; [[ -n "$prt" ]] || prt='{}'
  jq -nc --argjson e "$extra" --argjson ch "$churn" --argjson rp "$repos" --argjson ids "$ids" \
    --argjson tm "$timing" --argjson pt "$prt" --argjson at "${attempt:-1}" --arg mode "$mode" --argjson so "$spend_of" \
    '{tokens:null, costUsd:null, model:null, effort:null, attempt:null, usageSource:null, usageByModel:null,
      elapsedMs:null, turns:null, pr:null, prCreatedAt:null, prMergedAt:null}
     + $e + {churn:$ch, repos:$rp, agentIds:$ids, attempt:$at, mode:$mode, spendOf:$so} + $tm + $pt
     + (if $so == null then {} else {tokens:null, costUsd:null, usageByModel:null} end)' 2>/dev/null || echo '{}'
  return 0
}

# A caller adds fields to the row through RT_HISTORY_EXTRA, a JSON object; anything else is ignored.
RT_HISTORY_EXTRA='{}'
# Set to 1 when a row could not be written; the append never fails the resolve.
RT_HISTORY_FAILED=0
rt_record_history() { # <status> [note] [ticket]
  local st="$1" note="${2:-}"
  # The helpers above read $N, so a row for another ticket carries that ticket's own usage.
  local N="${3:-$N}"
  local run_label base extra more row
  run_label="$(basename "${GOVERN_RUN_DIR:-manual}")"
  base="$(jq -nc --argjson t "$N" --arg run "$run_label" --arg st "$st" --argjson ts "$(date +%s)" \
    '{ticket:$t, run:$run, status:$st, ts:$ts}' 2>/dev/null \
    || printf '{"ticket":%s,"run":"%s","status":"%s","ts":%s}' "$N" "$run_label" "$st" "$(date +%s)")"
  extra="$(rt_history_enrich 2>/dev/null || echo '{}')"
  more="$(jq -c 'objects' <<<"${RT_HISTORY_EXTRA:-}" 2>/dev/null || true)"
  [[ -n "$more" ]] || more='{}'
  row="$(jq -c --argjson e "$extra" --argjson x "$more" '. + $e + $x' <<<"$base" 2>/dev/null || printf '%s' "$base")"
  if ! { printf '%s\n' "$row" >> "$TICKET_HISTORY_FILE"; } 2>/dev/null; then
    RT_HISTORY_FAILED=1
    echo "resolve-ticket #$N: could not append the '$st' row to $TICKET_HISTORY_FILE: this outcome is missing from the ledger" >&2
  fi
  return 0
}

# ── A report that is not "resolved" ─────────────────────────────────────────────────────────────
# Nothing lands, but the attempt goes on the ledger: pre-dispatch-check.sh's failure streak counts
# rows, so an outcome that is only printed would let a ticket fail forever. The row is written first,
# then the saved report moves to reports/<N>.<epoch>.json, so one report is counted once and the
# ticket's worker still reads as finished.
rt_same_report() { # <file> -> rc 0 when it holds this run's report
  local a b
  [[ -s "$1" ]] || return 1
  a="$(jq -cS . "$1" 2>/dev/null || true)"
  b="$(jq -cS . <<<"$report" 2>/dev/null || true)"
  [[ -n "$a" && "$a" == "$b" ]] || return 1
  return 0
}
# The copy of this report already on the ledger for the ticket's current dispatch, "" when none. A
# worker that stops again after reporting has the same report saved again, and an advisor may pipe one
# in twice. Without a dispatch record two equal reports cannot be told from two attempts: "".
rt_booked_copy() { # <ticket>
  local f at
  at="$(govern::ticket_dispatched_at "$1" 2>/dev/null || true)"
  [[ -n "$at" ]] || return 0
  for f in "$GOVERNOR_DIR/reports/$1".[0-9]*.json; do
    [[ -f "$f" && "$(govern::_facts_mtime "$f")" -ge "$at" ]] || continue
    if rt_same_report "$f"; then printf '%s' "$f"; return 0; fi
  done
  return 0
}
rt_archive_path() { # <ticket> -> a reports/<ticket>.<epoch>.json that does not exist yet
  local e; e="$(date +%s)"
  while [[ -e "$GOVERNOR_DIR/reports/$1.$e.json" ]]; do e=$((e + 1)); done
  printf '%s' "$GOVERNOR_DIR/reports/$1.$e.json"
}
RT_ARCHIVED=""
rt_archive_report() { # <ticket> <copy already booked, or ""> -> RT_ARCHIVED: where the report is now
  local src="$GOVERNOR_DIR/reports/$1.json" dst="$2"
  mkdir -p "$GOVERNOR_DIR/reports" 2>/dev/null || true
  [[ -n "$dst" ]] || dst="$(rt_archive_path "$1")"
  RT_ARCHIVED="$dst"
  if rt_same_report "$src"; then
    mv -f "$src" "$dst" 2>/dev/null || true
    return 0
  fi
  [[ -e "$dst" ]] || printf '%s\n' "$report" > "$dst" 2>/dev/null || true
  # A different unresolved report saved for this ticket is the same attempt, told by the file; the one
  # on stdin won, so the file moves aside too instead of being booked as another attempt.
  if [[ "$1" == "$N" && -s "$src" ]] \
     && jq -e 'type == "object" and .status != "resolved"' "$src" >/dev/null 2>&1; then
    mv -f "$src" "$(rt_archive_path "$1")" 2>/dev/null || true
  fi
  return 0
}
# One row per ticket the report names, each with its own status, and one for <N> when the report does
# not name it. A member the worker calls resolved gets no row: a `resolved` row means landed, and any
# other would touch its failure streak. It is named with its PRs and the command that lands it alone.
rt_book_unresolved() {
  local rows t st copy prs
  prs="$(govern::report_prs - <<<"$report" 2>/dev/null | jq -rs 'map(if (.url // "") != "" then .url else "\(.repo // "?")#\(.number)" end) | join(", ")' 2>/dev/null || true)"
  rows="$(jq -r --argjson n "$N" --arg top "$status" '
    (if type == "object" then .tickets else null end) as $t
    | [ $t | arrays | .[] | objects | select(.ticket | tostring | test("^[0-9]+$"))
        | {t: (.ticket | tonumber), s: (.status // $top)} ]
    | if any(.[]; .t == $n) then . else . + [{t: $n, s: $top}] end
    | unique_by(.t) | .[]
    | "\(.t)\t\(if .s == "resolved" or .s == "parked" then .s else "failed" end)"' <<<"$report" 2>/dev/null || true)"
  [[ -n "$rows" ]] || rows="$N"$'\t'"failed"
  # On its own descriptor: the row writer runs gh, which must not eat the list.
  while IFS=$'\t' read -r -u 3 t st; do
    copy="$(rt_booked_copy "$t")"
    RT_HISTORY_FAILED=0
    if [[ "$st" == "resolved" ]]; then
      rt_archive_report "$t" "$copy"
      echo "resolve-ticket #$N: #$t is reported resolved inside a report that is '$status': NOT landed, no history row. PRs: ${prs:-none named}. Report: $RT_ARCHIVED. To land #$t alone: jq '.status = \"resolved\" | del(.tickets)' '$RT_ARCHIVED' | npm run govern:resolve -- $t" >&2
      continue
    elif [[ -n "$copy" ]]; then
      echo "resolve-ticket #$N: this report is already on the ledger for #$t ($copy)" >&2
    else
      rt_record_history "$st" "" "$t"
    fi
    # A row that could not be written keeps its report in place, so the next run books it.
    [[ "$RT_HISTORY_FAILED" == "1" ]] || rt_archive_report "$t" "$copy"
  done 3<<<"$rows"
  return 0
}
status="$(jq -r '.status // "failed"' <<<"$report" 2>/dev/null || echo failed)"
if [[ "$status" != "resolved" ]]; then
  echo "resolve-ticket #$N: report status is '$status', not 'resolved' — nothing to land. Read the worker's own output/escalation and handle it directly." >&2
  _esc="$(jq -r '.escalation // empty | if type == "object" then (to_entries | map("  \(.key): \(.value | if type == "string" then . else tojson end)") | join("\n")) else tostring end' <<<"$report" 2>/dev/null || true)"
  [[ -z "$_esc" ]] || printf 'resolve-ticket #%s: the worker'"'"'s escalation:\n%s\n' "$N" "$_esc" >&2
  rt_book_unresolved
  exit 2
fi
rt_print_delivery_notes

# ── Normalize/validate the reported `.pr` shape, or REFUSE ─────────────────────────────────────
# A present-but-unparseable `.pr` (a bare integer, a malformed object, any other shape) used to
# fall through to the SAME branch as a genuinely PR-less report, and that branch LANDS — deleting
# the queue block while the real PR sat open, unmerged, with only a stderr line as the signal. This
# runs BEFORE any bookkeeping (no ticket-history write, no land-resolution.sh call), so a refusal
# here leaves tickets.md byte-identical. See the stdin contract at the top of this file for the
# accepted `.pr` shapes.
_norm_report="$(govern::normalize_pr_field "$report")" && report="$_norm_report" || {
  echo "resolve-ticket #$N: .pr is present but not one of the accepted shapes (an object {repo,number,url}, or a bare integer PR number a configured repo has open): refusing BEFORE any bookkeeping rather than silently landing as 'no PR'. Fix the report's .pr field and re-run." >&2
  exit 9
}

# ── 1. PR-hygiene backstop ──────────────────────────────────────────────────────────────────────
# Scoped to the first reported PR: a multi-repo ticket's OTHER PRs are handled by the merge
# loop below, not by this scrub.
_pr_first="$(govern::report_prs - <<<"$report" | sed -n '1p')"
_pr_num="$(jq -r '.number // ""' <<<"${_pr_first:-null}" 2>/dev/null || true)"
_pr_url="$(jq -r '.url // ""' <<<"${_pr_first:-null}" 2>/dev/null || true)"
_pr_repo="$(jq -r '.repo // ""' <<<"${_pr_first:-null}" 2>/dev/null || true)"
if [[ -n "$_pr_num" ]]; then
  _pr_slug="$(printf '%s' "$_pr_url" | sed -nE 's#https?://github.com/([^/]+/[^/]+)/pull/.*#\1#p')"
  [[ -n "$_pr_slug" ]] || _pr_slug="$(govern::repo_slug "$_pr_repo" 2>/dev/null || true)"
  if [[ -n "$_pr_slug" ]]; then
    _scrub=1
    if [[ "${GOVERN_PR_TICKET_REF:-0}" == "1" ]] && ! govern::repo_is_public "$_pr_repo" 2>/dev/null; then
      _scrub=0
    fi
    [[ "$_scrub" == "1" ]] && govern::scrub_pr_ticket_ref "$_pr_slug" "$_pr_num" "$N"
    # Title/body are scrubbed above; a commit SUBJECT carrying the same #N can only be reported
    # (rewriting a pushed commit is a force-push). WARN-only backstop, same guard conditions.
    [[ "$_scrub" == "1" ]] && govern::warn_commit_ticket_ref "$_pr_slug" "$_pr_num" "$N"
    _specs="$(govern::pr_spec_files "$_pr_slug" "$_pr_num" 2>/dev/null || true)"
    [[ -n "$_specs" ]] && echo "resolve-ticket #$N: WARN $_pr_slug#$_pr_num includes Claude spec/plan artifact(s) that must NOT be on a public PR — strip before merge: $(printf '%s' "$_specs" | tr '\n' ' ')" >&2
  fi
fi

# ── 2. The validation-evidence gate ─────────────────────────────────────────────────────────────
# Structured fields only (the heading VALIDATION|SPIKE marker), never the prose tells
# (govern::is_validation_ticket's broader match): those are the advisor's own wording in
# Observed/Done-when text, not something a script should guess dispatch intent from before
# refusing to land a PR. GOVERN_VALIDATION_GATE is the same kill switch ticket-sweep-reminder.sh's
# Stop-hook block already answers to, so one switch disables both blocking call sites at once.
tblock="$(govern::ticket_block "$N" "$TICKETS_FILE" 2>/dev/null || true)"
if [[ "${GOVERN_VALIDATION_GATE:-1}" != "0" ]] && govern::is_validation_ticket_strict "$tblock"; then
  case "$(govern::validation_gate_action "$report")" in
    park-no-evidence)
      echo "resolve-ticket #$N: VALIDATION ticket but the worker gave no live-test evidence (validation.ranLiveTest != true, or no evidence): refusing to auto-resolve. Run the actual test and attach evidence, or confirm it cannot be automated and record a disposition. The PR (if any) is left open for review." >&2
      rt_record_history parked "validation gate: no live-test evidence"
      exit 3
      ;;
    park-gate-failed)
      echo "resolve-ticket #$N: VALIDATION ticket whose gate FAILED (validation.gatePassed == false): refusing to auto-ship a measured-NEGATIVE result. Decide kill / ship-default-off / shelve / rework yourself; do not let a worker self-decide. The PR (if any) is left open for review." >&2
      rt_record_history parked "validation gate: measured negative"
      exit 3
      ;;
  esac
fi

# Print ci-log.sh's bounded excerpt for a refused PR on stderr, alongside the refusal above it.
# the advisor's cheapest next move without it is a full re-dispatch to rediscover what CI already
# knows. ci-log.sh is fail-open by design: a missing `gh`, a network failure, a run still pending
# with no failing check yet, or any other problem prints nothing and exits nonzero, so this call
# can never change what caller prints or how it exits. `|| true` plus the explicit `return 0`
# below keep it that way under `set -euo pipefail`: this function's exit status is never checked
# and must never propagate.
rt_print_ci_excerpt() { # <repo> <pr>
  local excerpt
  excerpt="$("$DIR/ci-log.sh" "$1" "$2" 2>/dev/null || true)"
  [[ -n "$excerpt" ]] && printf '%s\n' "$excerpt" >&2
  return 0
}

# ── 2b. Queue pre-flight: refuse BEFORE any merge when land-resolution.sh would refuse to book. A
#    tickets file with uncommitted changes this run did not make cannot be committed (exit 12), and
#    discovering that after the merge leaves a merged PR with an unbooked ticket. Nothing merges.
#    --no-merge skips it: no merge is at stake, and land-resolution.sh makes the same check itself. ──
if [[ "$NO_MERGE" -ne 1 ]]; then
  _foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
  if [[ -n "$_foreign" ]]; then
    govern::queue_foreign_refusal "resolve-ticket #$N" "$_foreign"
    echo "resolve-ticket #$N: nothing was merged." >&2
    rt_record_history parked "queue has uncommitted changes: refused before merge"
    exit 12
  fi
fi

# ── 2c. Report tickets[] SHAPE pre-flight: refuse BEFORE any merge or gate. A malformed array
#    (observed live 2026-11-25: "tickets":["114"], a bare STRING array) used to slip past the
#    silenced jq in the landing loop — the PR merged, the gate passed, "landed" printed, and
#    land-resolution.sh never ran; the later landing classifier (exit 14) catches the shape but
#    only AFTER the merge is spent. Refusing here keeps a merge from being spent on a report
#    that can never land; the queue block stays intact either way. ────────────────────────────
if [[ "$(jq -r '(.tickets // []) | length == 0 or all(.[]; (type == "object" and (.ticket | type == "number") and (.status | type == "string")) or (type == "number" and . == $n))' --argjson n "$N" <<<"$report" 2>/dev/null || echo false)" != "true" ]]; then
  echo "resolve-ticket #$N: the report's tickets array is malformed (shape: $(printf '%s' "$report" | jq -c '.tickets' 2>/dev/null | cut -c1-200)); refusing BEFORE any merge or bookkeeping: no merge, no landing, no history row, the queue block stays. Accepted shapes: absent/null (single-ticket), [{ticket:<number>,status:<string>,note?}] (group), or a bare-number array equal to this ticket ([$N], a one-member batch). A string array is never coerced into single-ticket semantics. Fix the report's tickets array and re-run." >&2
  exit 14
fi

# ── 3. Await CI + merge every PR the report names. merge-pr.sh calls await-ci.sh internally
#    (never reimplemented here). ────────────────────────────────────────────────────────────────
pr_lines="$(govern::collect_ticket_prs "$N" "$report")"
MERGE_REPO_MERGED=0
if [[ "$NO_MERGE" -eq 1 ]]; then
  echo "resolve-ticket #$N: --no-merge — skipping CI/merge (operator already handled it), landing directly" >&2
  MERGE_REPO_MERGED=1
elif [[ -n "$pr_lines" ]]; then
  # Two DIFFERENT non-zero classes:
  #   LEFT OPEN, still land, rc 2 (human-merge/PR-only repo: a different account merges it) and
  #     rc 6 (GOVERN_AUTONOMY observe/pr-only: PRs are opened and not merged).
  #     Neither is a failure of the resolution: the work is done, the PR is deliberately not ours
  #     to merge, and the ticket is booked resolved with the PR SURFACED as left-open.
  #     Refusing to land here would strand every multi-repo ticket with a human-merge sibling and
  #     every pr-only workspace permanently un-bookkept.
  #   REFUSAL, do not land, rc 3 (CI red/pending), 4 (CI unverifiable), 5 (external-PR guard) and
  #     anything unexpected. Those say "this PR is not known-good", which is exactly the case where
  #     landing edits tickets.md against work that never merged.
  ALL_MERGED=1
  PR_DISPOSITIONS=""
  while IFS=$'\t' read -r _mrepo _mnum _murl; do
    [[ -n "$_mrepo" && -n "$_mnum" ]] || continue
    set +e
    "$DIR/merge-pr.sh" "$_mrepo" "$_mnum" "$N"
    _mrc=$?
    set -e
    case "$_mrc" in
      0)
        echo "resolve-ticket #$N: merged $_mrepo#$_mnum" >&2
        govern::is_merge_repo "$_mrepo" && MERGE_REPO_MERGED=1
        # POST-MERGE CHECK GATE: worktree-green is not merged-green when PRs stack — each PR's
        # CI ran on its OWN branch base, so the squash-merge can silently resolve a stacked
        # conflict to the stale-base side and drop the other PR's lines. Run the configured
        # check against the freshly-fetched POST-MERGE ref; on failure (or on an unverifiable
        # merged ref) do NOT bookkeep "landed" — the merge itself already happened, so surface
        # the merged-PR-with-blocked-landing disposition and refuse like any other refusal.
        set +e
        "$DIR/post-merge-check.sh" "$_mrepo" "$_mnum"
        _pmrc=$?
        set -e
        if [[ "$_pmrc" -ne 0 ]]; then
          echo "resolve-ticket #$N: $_mrepo#$_mnum MERGED but the post-merge check FAILED on the merged ref (rc=$_pmrc) — NOT booking 'landed'. The merge already happened: investigate merged main NOW (later stacked merges land on it) before resolving anything else." >&2
          PR_DISPOSITIONS="$PR_DISPOSITIONS $_mrepo#$_mnum(merged-post-merge-check-failed)"
          ALL_MERGED=0
        else
          PR_DISPOSITIONS="$PR_DISPOSITIONS $_mrepo#$_mnum(merged)"
        fi
        # Opt-in local sync (GOVERN_POST_MERGE_SYNC=1): fast-forward the sub-repo checkout to the
        # just-merged remote so the driver's later reads of it are not stale. Only when the
        # post-merge check passed, no product run is live in the checkout (GOVERN_RUN_PROBE), and the
        # checkout sits on its default branch; ff-only, so a dirty or diverged checkout is left
        # untouched, with a note to sync by hand. Every skip or failure leaves a pending-sync marker
        # for the SessionStart hook, and a successful fast-forward clears it.
        if [[ "${GOVERN_POST_MERGE_SYNC:-0}" == "1" && "$_pmrc" -eq 0 ]]; then
          _ldir="$(govern::repo_localdir "$_mrepo")"
          _defbr="$(govern::subrepo_default_branch "$_ldir")"
          _curbr="$(git -C "$_ldir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
          _pending=""
          if govern::run_live "$_mrepo" "$_ldir"; then
            echo "resolve-ticket #$N: note: LIVE RUN reported by the run probe in local $_mrepo checkout; skipping post-merge sync, run 'npm run sync' when it ends" >&2
            _pending="live-run"
          elif [[ "$_curbr" != "$_defbr" ]]; then
            echo "resolve-ticket #$N: note: local $_mrepo checkout is on '${_curbr:-unknown}', not '$_defbr'; skipping post-merge sync" >&2
            _pending="ff-failed"
          elif ! git -C "$_ldir" pull --ff-only origin "$_defbr" >/dev/null 2>&1; then
            echo "resolve-ticket #$N: note: local $_mrepo checkout not fast-forwarded to origin/$_defbr; run 'npm run sync'" >&2
            _pending="ff-failed"
          fi
          if [[ -n "$_pending" ]]; then
            govern::pending_sync_mark "$_mrepo" "$_ldir" "$_defbr" "$_pending"
          else
            govern::pending_sync_clear "$_mrepo"
          fi
        fi
        ;;
      2)
        echo "resolve-ticket #$N: $_mrepo#$_mnum left open (human-merge repo: PR-only), surfaced, not merged; merge it yourself when ready." >&2
        PR_DISPOSITIONS="$PR_DISPOSITIONS $_mrepo#$_mnum(human-merge-left-open)"
        ;;
      6)
        echo "resolve-ticket #$N: $_mrepo#$_mnum left open, GOVERN_AUTONOMY=$(govern::autonomy) (the governor opens PRs, it does not auto-merge; flip to auto to enable) [autonomy]" >&2
        if [[ "${GOVERN_KEEP_BLOCK_UNTIL_MERGE:-0}" == "1" ]]; then
          echo "resolve-ticket #$N: GOVERN_KEEP_BLOCK_UNTIL_MERGE=1: $_mrepo#$_mnum is still unmerged, so the queue block stays. Merge it yourself: gh pr merge $_mnum --repo $(govern::repo_slug "$_mrepo") --squash --delete-branch ; then re-run: resolve-ticket.sh $N --no-merge." >&2
          ALL_MERGED=0
        else
          PR_DISPOSITIONS="$PR_DISPOSITIONS $_mrepo#$_mnum(autonomy-left-open)"
        fi
        ;;
      3)
        echo "resolve-ticket #$N: $_mrepo#$_mnum refused: CI is red or still pending. Fix CI (or wait for it), then re-run resolve-ticket." >&2
        rt_print_ci_excerpt "$_mrepo" "$_mnum"
        ALL_MERGED=0
        ;;
      4) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: CI or PR state could not be verified (gh network/auth/rate-limit/5xx). Investigate, then re-run." >&2; ALL_MERGED=0 ;;
      5) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: external-PR safety guard blocked it (not this governor's own PR/branch). Merge it by hand via gh/web if trusted, then re-run with --no-merge." >&2; ALL_MERGED=0 ;;
      7) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: stale-pr-head: the PR's head is not the head of the worker's branch in its worktree (commits made after the last push would not land). Re-ship from the worktree (govern:ship), then re-run." >&2; ALL_MERGED=0 ;;
      8) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: wrong-base: the PR targets a branch other than the expected base (the dispatch record's, else the sub-repo's default). Retarget it (gh api -X PATCH repos/<owner>/<repo>/pulls/$_mnum -f base=<branch>), then re-run." >&2; ALL_MERGED=0 ;;
      9) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: ci-refused-account: GitHub refused the CI jobs before they ran (zero steps, no log: billing or a spending limit on the account). Not a code failure: fix the account, re-run CI, then re-run resolve." >&2
         CI_REFUSED="${CI_REFUSED:-}${CI_REFUSED:+, }$_mrepo#$_mnum"; ALL_MERGED=0 ;;
      *) echo "resolve-ticket #$N: $_mrepo#$_mnum — merge-pr.sh exited $_mrc (unexpected)." >&2; ALL_MERGED=0 ;;
    esac
  done <<< "$pr_lines"
  if [[ -n "${CI_REFUSED:-}" ]]; then
    echo "resolve-ticket #$N: PARKED: CI refused for an account reason on $CI_REFUSED (billing / spending limit). Nothing was merged or landed." >&2
    rt_record_history parked "ci refused for an account reason (billing/spending limit) on $CI_REFUSED: not a code failure"
    exit 3
  fi
  if [[ "$ALL_MERGED" != "1" ]]; then
    echo "resolve-ticket #$N: a PR is not known-good, NOT landing the resolution. A refusal above is information, not a failure of this script: fix it (or merge by hand), then re-run." >&2
    exit 5
  fi
else
  # A report that NAMES a PR but produced no merge row is a two-consumers-of-one-field
  # contradiction, not a PR-less resolve: one consumer read `.pr` fine (bookkeeping prints it)
  # while the merge path saw nothing — typically a `.repo` value that matches no configured repo
  # once normalized. Landing here deletes the queue block against a PR that never merged and then
  # prints "landed". REFUSE instead: non-zero, block untouched, no bookkeeping, no history
  # "resolved" row. Exit 13, NOT 12: the queue foreign-changes guard above owns 12 (two different
  # refusals sharing one code would make callers unable to tell "tickets.md is dirty" from "the
  # report's PR never reached the merge set"). Documented in the exit-code table in the header.
  if [[ -n "$(govern::report_prs - <<<"$report")" ]]; then
    echo "resolve-ticket #$N: the report NAMES a PR ($(govern::report_prs - <<<"$report" | jq -rs 'map("\(.repo // "?")#\(.number // "?")") | join(", ")' 2>/dev/null || echo '?')) but the merge path collected no PR to merge: the two consumers of the same field disagree. NOT landing: the queue block stays, nothing was merged. Check the repo name against the configured repos (and any collect_ticket_prs warning above), fix the report, then re-run: or merge by hand and re-run with --no-merge." >&2
    rt_record_history parked "reported PR did not reach the merge set"
    exit 13
  fi
  echo "resolve-ticket #$N: no PR found on the report (.pr/.prs[] empty, none discovered) — nothing to merge; landing the resolution as-is." >&2
fi

# ── 4. Prod migration: ONE refusal for any needed migration ──────────────────────────────────
# There is no apply path: no shipped script applies a migration, and the destructive/additive
# distinction only decided WHICH refusal message a human got. Every
# migration is now the same human step, so every needed migration gets the same message. The one
# carve-out: an additive migration on a local-first repo ships as auto-applying code inside the
# merged PR itself, so for those there is nothing to apply by hand and the resolve proceeds.
mneeded="$(jq -r '.migration.needed // false' <<<"$report" 2>/dev/null || echo false)"
mdestr="$(jq -r '.migration.destructive // false' <<<"$report" 2>/dev/null || echo false)"

# The carve-out is ADDITIVE-ONLY: a destructive migration never ships as auto-applying code, so it
# refuses here even on a local-first repo.
if [[ "$mneeded" == "true" && "$mdestr" != "true" && -n "$pr_lines" ]]; then
  _all_localfirst=1
  while IFS=$'	' read -r _lfr _lfp _lfu; do
    [[ -n "$_lfr" ]] || continue
    govern::is_local_first_repo "$_lfr" || { _all_localfirst=0; break; }
  done <<< "$pr_lines"
  if [[ "$_all_localfirst" == "1" ]]; then
    echo "resolve-ticket #$N: additive migration ships as auto-applying code on local-first repo(s): no prod apply needed; proceeding as a normal resolve" >&2
    mneeded="false"
  fi
fi

if [[ "$mneeded" == "true" ]]; then
  echo "resolve-ticket #$N: needs a prod migration ($(jq -r '.migration.name // "?"' <<<"$report")): apply it by hand, then re-run with --no-merge — NOT landing." >&2
  rt_record_history parked "prod migration needed"
  exit 6
fi

# ── 4b. Root-scope landing: cherry-pick a worker's meta-worktree commits (scripts/**, governor/**
#    work that has no PR of its own — root paths never route through a sub-repo PR) onto local
#    `main` BEFORE land-resolution.sh runs. Ordering is load-bearing: land-resolution.sh is what
#    deletes the queue block, so a landing failure here must refuse the WHOLE resolve while the
#    ticket is still queued, never delete the block against work that never actually landed.
#
#    A remote-less meta-repo root is a first-class supported state, never a precondition: this
#    lands unconditionally on LOCAL main and pushes ONLY when an origin happens to exist, mirroring
#    land-resolution.sh's own publish guard (`GOVERN_NO_PUSH` + `git remote get-url origin`). ─────
ROOT_SCOPE_LANDED=0
_rs_n="$(jq -r '(.rootScope.commits // []) | length' <<<"$report" 2>/dev/null || echo 0)"
if [[ "${_rs_n:-0}" -gt 0 ]]; then
  git -C "$WS_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    echo "resolve-ticket #$N: rootScope.commits reported but $WS_ROOT is not a git repo — NOT landing." >&2
    rt_record_history parked "rootScope: main checkout is not a git repo"
    exit 10
  }
  [[ -z "$(git -C "$WS_ROOT" status --porcelain 2>/dev/null)" ]] || {
    echo "resolve-ticket #$N: rootScope.commits reported but the main checkout has uncommitted changes — NOT landing. Clean it by hand, then re-run." >&2
    rt_record_history parked "rootScope: main checkout dirty"
    exit 10
  }
  _rs_branch="$(git -C "$WS_ROOT" symbolic-ref --short -q HEAD 2>/dev/null || true)"
  [[ "$_rs_branch" == "main" ]] || {
    echo "resolve-ticket #$N: rootScope.commits reported but the main checkout's HEAD is '${_rs_branch:-detached}', not 'main' — NOT landing. Check out main by hand, then re-run." >&2
    rt_record_history parked "rootScope: main checkout not on main"
    exit 10
  }

  _rs_prehead="$(git -C "$WS_ROOT" rev-parse HEAD)"
  declare -a _rs_shas=()
  while IFS= read -r _rs_sha; do [[ -n "$_rs_sha" ]] && _rs_shas+=("$_rs_sha"); done \
    < <(jq -r '.rootScope.commits[]' <<<"$report" 2>/dev/null || true)

  _rs_bad=""
  for _rs_sha in "${_rs_shas[@]}"; do
    if ! git -C "$WS_ROOT" cat-file -e "${_rs_sha}^{commit}" 2>/dev/null; then
      _rs_bad="$_rs_sha (no such commit)"; break
    fi
    _rs_paths="$(git -C "$WS_ROOT" diff-tree --no-commit-id --name-only -r "$_rs_sha" 2>/dev/null || true)"
    while IFS= read -r _rs_p; do
      [[ -n "$_rs_p" ]] || continue
      for _rs_sub in "${REPOS[@]}"; do
        case "$_rs_p" in "$_rs_sub"/*) _rs_bad="$_rs_sha touches sub-repo path $_rs_p"; break 2 ;; esac
      done
    done <<< "$_rs_paths"
    [[ -z "$_rs_bad" ]] || break
  done
  if [[ -n "$_rs_bad" ]]; then
    echo "resolve-ticket #$N: rootScope commit $_rs_bad — only root paths are ever cherry-picked here, never a sub-repo. NOT landing; fix the report and re-run." >&2
    rt_record_history parked "rootScope: bad commit ($_rs_bad)"
    exit 10
  fi

  if ! ( cd "$WS_ROOT" && git cherry-pick -x "${_rs_shas[@]}" ); then
    git -C "$WS_ROOT" cherry-pick --abort >/dev/null 2>&1 || true
    # Narrow rollback, never `reset --hard` a repo this script does not exclusively own — mirrors
    # land-resolution.sh's own sub-repo-lesson rollback (reset --mixed to the captured prehead).
    git -C "$WS_ROOT" reset --mixed "$_rs_prehead" >/dev/null 2>&1 || true
    echo "resolve-ticket #$N: rootScope cherry-pick failed — main checkout rolled back to $_rs_prehead. NOT landing; resolve the conflict by hand, then re-run." >&2
    rt_record_history parked "rootScope: cherry-pick failed"
    exit 10
  fi
  if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]] && git -C "$WS_ROOT" remote get-url origin >/dev/null 2>&1; then
    git -C "$WS_ROOT" push origin HEAD:main >/dev/null 2>&1 \
      || echo "resolve-ticket #$N: rootScope commits landed on local main but push to origin failed — reconcile by hand ('git pull --rebase origin main && git push')" >&2
  fi
  ROOT_SCOPE_LANDED=1
  echo "resolve-ticket #$N: rootScope landed ${#_rs_shas[@]} commit(s) onto main" >&2
fi

# ── 4c. Refuse an EMPTY resolve: a report claiming status "resolved" that produced no PR, no
#    landed root-scope commit and no lessonPatch must not bookkeep the ticket
#    off the queue — that would delete the block while nothing about it actually changed. Escape
#    hatch for a genuinely deliberate no-op: GOVERN_ALLOW_EMPTY_RESOLVE=1. ──────────────────────────
_rs_changed=0
# The report's OWN claim, not this script's discovery/verification pipeline: `pr_lines` folds in
# `gh`-verified/discovered PRs (govern::collect_ticket_prs), which can legitimately come back empty
# in an environment that can't reach `gh` even though the worker genuinely reported a PR — that is
# an environment limit, never evidence the resolve was empty.
[[ -z "$(govern::report_prs - <<<"$report")" ]] || _rs_changed=1
[[ "$ROOT_SCOPE_LANDED" == "1" ]] && _rs_changed=1
[[ "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" == "true" ]] && _rs_changed=1
if [[ "$_rs_changed" -ne 1 && "${GOVERN_ALLOW_EMPTY_RESOLVE:-0}" != "1" ]]; then
  echo "resolve-ticket #$N: report claims status 'resolved' but nothing actually changed (no PR, no landed root-scope commit, no lessonPatch) — refusing BEFORE bookkeeping so the ticket stays queued. If this is a deliberate no-op, re-run with GOVERN_ALLOW_EMPTY_RESOLVE=1." >&2
  rt_record_history parked "empty resolve refused: nothing changed"
  exit 11
fi

# ── 5. Land: pipe the report into the EXISTING land-resolution.sh (the real tickets.md edit +
#    commit + BK_LOCK/CAS push). Never reimplemented here.
#
#    A GROUP report (a non-empty `.tickets` array, a worker batched onto one branch/one PR as a
#    named group) lands PER TICKET instead of once: loop the array, and for each entry
#    read govern::batch_ticket_status (fail-closed: "" for a missing entry, an empty array, an
#    absent array, unparseable JSON, or an entry with no status). A "resolved" entry lands via
#    land-resolution.sh for THAT ticket number; "parked"/"failed" record the outcome in ticket
#    history and leave the queue block in place; anything else (including a ticket the array never
#    names) is left untouched too, never a guess at what the worker meant. `newTickets`/
#    `lessonPatch` are group-wide findings the worker states once, so only the PRIMARY ticket's
#    (the $N this script was invoked with) landing call carries them through; every other group
#    member's call gets them stripped so a filed ticket or a promoted lesson is never applied twice
#    for one worker run.
#
#    An EMPTY or absent `.tickets` array is the single-ticket path and lands exactly as it always
#    has: a worker that never named a group must not have to remember to omit the field. ─────────
# The ticket's worktree still exists at landing time (step 6 tears it down), and cited evidence files
# live in it untracked. Hand its path to land-resolution.sh so the validation record copies them into
# the tracked sink first. No worktree found (already removed, a --no-merge re-run): nothing is passed.
# rt_ticket_worktree: the ticket's worktree as "name<TAB>path": its dispatch record first, else the
# report's own rootScope.worktree (the one name a root-scope-only worker states itself). Empty when
# neither resolves to a registered directory.
rt_ticket_worktree() {
  local name path
  if govern::ticket_worktree "$N" 2>/dev/null; then return 0; fi
  name="$(jq -r '.rootScope.worktree // ""' <<<"$report" 2>/dev/null || true)"
  [[ -n "$name" ]] || return 0
  govern::_facts_registry 2>/dev/null || return 0
  path="$(wt_registry_path_for "$name" 2>/dev/null || true)"
  [[ -n "$path" && -d "$path" ]] && printf '%s\t%s\n' "$name" "$path"
  return 0
}
if [[ -z "${GOVERN_EVIDENCE_ROOT:-}" ]]; then
  _ev_path="$(rt_ticket_worktree | cut -f2)"
  [[ -z "$_ev_path" ]] || export GOVERN_EVIDENCE_ROOT="$_ev_path"
fi
_group_tickets_n="$(jq -r '(.tickets // []) | length' <<<"$report" 2>/dev/null || echo 0)"
LAND_SUCCEEDED=0
_is_group=0
if [[ "${_group_tickets_n:-0}" -gt 0 ]]; then
  # A `.tickets` entry that is a BARE NUMBER (`"tickets":[115]`, the shape a worker emits for a
  # single-member batch) makes the `.tickets[].ticket` walk below error ("Cannot index number with
  # ..."); the error is swallowed, the loop runs zero times, and the tail books "landed" and
  # "resolved" while land-resolution.sh never runs. Classify the shape BEFORE any landing: every
  # entry a bare number equal to THIS ticket N -> the single-ticket path; any other non-parseable
  # shape -> refuse, the same before-bookkeeping contract every other refusal here honors.
  _group_parseable_n="$(jq -r '[.tickets[] | select(type == "object" and (.ticket != null))] | length' <<<"$report" 2>/dev/null || echo 0)"
  _group_bare_n="$(jq -r --argjson n "$N" '[.tickets[] | select(type == "number" and . == $n)] | length' <<<"$report" 2>/dev/null || echo 0)"
  if [[ "${_group_parseable_n:-0}" -gt 0 ]]; then
    _is_group=1
  elif [[ "${_group_bare_n:-0}" -eq "${_group_tickets_n:-0}" ]]; then
    _is_group=0  # every entry is a bare number equal to N: a one-member batch, land it singly
  else
    # cut (never exits early) not head: a byte-bounded slice must drain the producer, or a large
    # report can SIGPIPE the jq under pipefail.
    echo "resolve-ticket #$N: the report's tickets array is non-empty but yields no parseable {ticket,status} entries (shape: $(printf '%s' "$report" | jq -c '.tickets' 2>/dev/null | cut -c1-200)); refusing BEFORE any bookkeeping: no landing, no history row, the queue block stays. Fix the report's tickets array (each entry an object {ticket,status}) and re-run." >&2
    exit 14
  fi
fi

if [[ "$_is_group" -eq 1 ]]; then
  _group_stripped_report="$(jq -c '.newTickets = [] | .lessonPatch = null' <<<"$report" 2>/dev/null || echo "$report")"
  while IFS= read -r _gt; do
    [[ "$_gt" =~ ^[0-9]+$ ]] || continue
    _gstatus="$(govern::batch_ticket_status "$report" "$_gt")"
    _gnote="$(govern::batch_ticket_note "$report" "$_gt")"
    case "$_gstatus" in
      resolved)
        _lreport="$_group_stripped_report"
        [[ "$_gt" == "$N" ]] && _lreport="$report"
        _gland_rc=0
        printf '%s' "$_lreport" | "$DIR/land-resolution.sh" "$_gt" || _gland_rc=$?
        if [[ "$_gland_rc" -eq 10 ]]; then
          echo "resolve-ticket #$N: group member #$_gt's resolve commit is on local main but its push to origin/main failed. Reconcile ('git pull --rebase origin main && git push') before the next ticket." >&2
          exit 16
        elif [[ "$_gland_rc" -ne 0 ]]; then
          echo "resolve-ticket #$N: land-resolution.sh failed for group member #$_gt, ticket NOT bookkept. Check the error above and retry." >&2
          exit 8
        fi
        LAND_SUCCEEDED=1
        ;;
      parked|failed)
        echo "resolve-ticket #$N: group member #$_gt reported '$_gstatus', left in the queue" >&2
        rt_record_history "$_gstatus" "${_gnote:-group landing: reported $_gstatus, not resolved}"
        ;;
      *)
        echo "resolve-ticket #$N: group member #$_gt has no explicit 'resolved' entry in the report's tickets array, left in the queue" >&2
        ;;
    esac
  done < <(jq -r '.tickets[].ticket // empty' <<<"$report" 2>/dev/null || true)
else
  _land_rc=0
  printf '%s' "$report" | "$DIR/land-resolution.sh" "$N" || _land_rc=$?
  if [[ "$_land_rc" -eq 12 ]]; then
    echo "resolve-ticket #$N: PR merged; queue not booked: the tickets file gained uncommitted changes after the pre-flight. Clean it, then re-run resolve-ticket.sh $N --no-merge with the same report." >&2
    exit 12
  elif [[ "$_land_rc" -eq 10 ]]; then
    echo "resolve-ticket #$N: PR merged and the resolve commit is on local main, but its push to origin/main failed: origin still shows the ticket open. Reconcile ('git pull --rebase origin main && git push') before the next ticket." >&2
    exit 16
  elif [[ "$_land_rc" -ne 0 ]]; then
    echo "resolve-ticket #$N: land-resolution.sh failed, ticket NOT bookkept. Check the error above and retry." >&2
    exit 8
  fi
  LAND_SUCCEEDED=1
fi

# ── 5b. Root-level lesson routing, via the split-off lesson-route.sh (called AFTER the landing:
#    the resolve commit is already in, so a lesson failure can never cost the booking, but it MUST
#    be visible where the advisor reads, not only in a log line). Group reports carry lessonPatch
#    once (the primary ticket's landing call), so this runs exactly once per resolve, keyed on $N. ──
#    The lesson pipeline is an install component (SHIPLOOP_LESSONS, off in a thin install): switched
#    off, the lesson is printed for the advisor instead of written into CLAUDE.md.
if [[ "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" == "true" ]] && [[ "${SHIPLOOP_LESSONS:-1}" == "0" ]]; then
  echo "resolve-ticket #$N: the report carries a lessonPatch, not routed (the lesson pipeline is off: SHIPLOOP_LESSONS=0). Apply it by hand if it is worth keeping:" >&2
  jq -r '.lessonPatch | if type == "object" then "  \(.file // "CLAUDE.md") \(.anchor // ""): \(.text // "")" else "  \(tostring)" end' <<<"$report" >&2 2>/dev/null || true
elif [[ "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" == "true" ]]; then
  _lesson_title="$(govern::ticket_title "$N" "$TICKETS_FILE")"
  if ! printf '%s' "$report" | "$DIR/lesson-route.sh" "$N" ${_lesson_title:+--title "$_lesson_title"}; then
    echo "resolve-ticket #$N: LESSON ROUTING FAILED (nothing landed; the queue block and booking are unaffected). The refusal is printed above: fix the report's lessonPatch and re-run resolve with --no-merge, or apply the lesson by hand." >&2
  fi
fi

# ── 6. Worker-boundary cleanup that belongs wherever a resolution lands: worktree teardown. ──
if [[ -z "${GOVERN_WORKTREE_CMD:-}" ]]; then
  # Which worktree: the ticket's dispatch record, else the report's rootScope.worktree (the ONLY
  # signal a root-scope-only ticket with no packet carries). A non-destructive lookup first, so the
  # worktree can be inspected before rm.sh --force ever runs.
  _wt_name=""; _wt_path=""
  IFS=$'\t' read -r _wt_name _wt_path < <(rt_ticket_worktree) || true

  if [[ -z "$_wt_path" ]]; then
    echo "resolve-ticket #$N: no worktree on record for #$N (no dispatch record, no rootScope.worktree); nothing to tear down here, clean up manually if one exists under another name." >&2
  else
    # The PR link's one owner is the report; copy it into the record so a worktree kept below still
    # tells worktree:rm --sweep which PRs merged (git ancestry cannot, after a squash).
    _rep_prs="$(govern::report_prs_json - <<<"$report")"
    if govern::ticket_record "$N" >/dev/null 2>&1 && [[ "$_rep_prs" != "[]" ]]; then
      wt_registry_with_lock wt_registry_ticket_set_prs "$N" "$_rep_prs" >/dev/null 2>&1 \
        || echo "resolve-ticket #$N: note: could not copy the report's PRs into the dispatch record" >&2
    fi

    # Safety net: a worker that forgot to report root-scope commits must not lose them silently to
    # the teardown below. Compare the worktree's commits ahead of local main against what
    # rootScope.commits named; leave the worktree INTACT (never --force it) if anything is
    # unaccounted for — the ticket's own resolution already landed above, this only protects
    # whatever ELSE is sitting on that worktree's detached HEAD.
    declare -a _wt_reported=()
    while IFS= read -r _wt_c; do [[ -n "$_wt_c" ]] && _wt_reported+=("$_wt_c"); done \
      < <(jq -r '.rootScope.commits[]?' <<<"$report" 2>/dev/null || true)
    _wt_unreported=""
    if git -C "$_wt_path" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      while IFS= read -r _wt_sha; do
        [[ -n "$_wt_sha" ]] || continue
        _wt_known=0
        for _wt_c in ${_wt_reported[@]+"${_wt_reported[@]}"}; do
          [[ "$_wt_sha" == "$_wt_c"* ]] && { _wt_known=1; break; }
        done
        [[ "$_wt_known" -eq 1 ]] || _wt_unreported="$_wt_unreported $_wt_sha"
      done < <(git -C "$_wt_path" rev-list main..HEAD 2>/dev/null || true)
    fi
    _wt_unreported="${_wt_unreported# }"
    # A process running inside the worktree (a long job the worker started, a shell) loses its
    # directory, and whatever it was doing, the moment rm.sh removes it. Keep the worktree instead and
    # name the process; worktree:rm --sweep removes it once nothing runs there.
    _wt_busy="$(govern::worktree_busy "$_wt_path" 2>/dev/null || true)"
    if [[ -n "$_wt_unreported" ]]; then
      echo "resolve-ticket #$N: worktree '$_wt_name' has commit(s) not reachable from local main and not named in rootScope.commits ($_wt_unreported) — refusing to tear it down. Recover them by hand from $_wt_path, then run 'npm run worktree:rm -- $_wt_name --force' yourself once they're safe." >&2
    elif [[ -n "$_wt_busy" ]]; then
      echo "resolve-ticket #$N: worktree '$_wt_name' kept: a process is running inside $_wt_path ($(printf '%s' "$_wt_busy" | awk '{printf "%spid %s (%s)", sep, $1, $2; sep=", "}')). The ticket is landed; 'npm run worktree:rm -- --sweep' removes the worktree once it is idle." >&2
    else
      ( cd "$WS_ROOT" && bash "$GOVERN_MECH_DIR/worktree/rm.sh" "$_wt_name" --force >/dev/null 2>&1 ) \
        || echo "resolve-ticket #$N: worktree:rm $_wt_name failed — clean up manually" >&2
    fi
  fi
fi

# ── 7. Record the outcome into the cross-run history ──────────────────────────────────────────
# Only a resolve whose landing actually happened records "resolved" and prints "landed": a group
# report whose every member is parked/failed (or unparseable) books nothing, and booking a resolve
# that landed nothing is exactly the silent failure this script exists to refuse. "booked nothing"
# exits non-zero so the caller knows the queue blocks named in the per-member lines above are live.
if [[ "$LAND_SUCCEEDED" -ne 1 ]]; then
  echo "resolve-ticket #$N: booked nothing: no land-resolution call succeeded on this report (every group member parked/failed, or none parseable). NOT recording 'resolved'." >&2
  exit 15
fi
# Record EVERY PR with its disposition (merged / human-merge-left-open / autonomy-left-open) so
# nothing a multi-repo ticket opened is silently dropped from the history row.
_rnote="${PR_DISPOSITIONS:-}"
_rnote="${_rnote# }"
[[ -n "$_rnote" ]] || _rnote="$(printf '%s\n' "$pr_lines" | awk -F'\t' 'NF>=2{printf "%s%s#%s",sep,$1,$2; sep=", "}')"
[[ -n "$_rnote" ]] || _rnote="$(govern::report_prs - <<<"$report" | jq -rs '.[0].url // ""' 2>/dev/null || true)"
rt_record_history resolved "$_rnote"

# ── 5c. Post-landing state cleanup: the per-ticket runtime records this resolve just consumed.
#    Everything here is gitignored, per-machine state whose owning ticket has now LANDED, so it
#    is dead weight the moment the booking commits — and it never was: reports/<N>.json and
#    agents/<N>/ piled up per ticket forever. Best-effort and silent about absence: a --no-merge
#    re-run, or a workspace that never captured a report, simply has nothing to remove. ─────────
rt_state_cleanup() { # <ticket-number>...
  local t aid f
  for t in "$@"; do
    [[ "$t" =~ ^[0-9]+$ ]] || continue
    rm -f "$GOVERNOR_DIR/reports/$t.json" 2>/dev/null || true
    if [[ -d "$GOVERNOR_DIR/agents/$t" ]]; then
      # The ticket's background-task ledger entries are keyed by the agent ids that ran it
      # (governor/agents/<t>/<agent-id>.json); their wait guards are done once the ticket lands.
      for f in "$GOVERNOR_DIR/agents/$t"/*.json; do
        [ -f "$f" ] || continue
        aid="$(basename "$f" .json)"
        rm -f "$GOVERNOR_DIR/.bg-ledger/$aid.tsv" 2>/dev/null || true
      done
      rm -rf "$GOVERNOR_DIR/agents/$t" 2>/dev/null || true
    fi
  done
  return 0
}
if [[ "$_is_group" -eq 1 ]]; then
  rt_state_cleanup $N $(jq -r '[.tickets[] | select(type == "object" and .status == "resolved") | .ticket] | join(" ")' <<<"$report" 2>/dev/null || true)
else
  rt_state_cleanup "$N"
fi

echo "resolve-ticket #$N: landed${_rnote:+ — PRs: $_rnote}" >&2
# One fact line on what the ticket cost, read from the history row just written; nothing prints
# when the row has no elapsed time or the spend component is off.
if [[ "${SHIPLOOP_SPEND_AWARENESS:-1}" != "0" ]] && declare -F govern::spend_ticket_line >/dev/null 2>&1; then
  _spend_line="$(govern::spend_ticket_line "$N" 2>/dev/null || true)"
  [[ -z "$_spend_line" ]] || echo "$_spend_line" >&2
fi
exit 0
