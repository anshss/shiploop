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
#   --no-merge   skip the PR gates and the merge for a PR the OPERATOR already merged (or
#                deliberately left open) by hand. The other checks of step 5 still run, except 12 and
#                13: the landing makes the first itself, and the second is about the merge set.
#   --migration-applied   the prod migration the report needs has been applied by hand (step 5).
#   --accept-unmet        close the ticket even with unmet Done-when clauses (step 7).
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
# What it does, in order (an exit code is explained at the step that owns it; 1 is a usage error, an
# unreadable report or the kill switch):
#   1. A report whose status is not "resolved" lands nothing and exits 2: read the worker's output
#      directly. Its outcome (`failed` or `parked`) is written to ticket-history.jsonl first, one row
#      per ticket a group report names, and the saved report moves to reports/<N>.<epoch>.json.
#   2. Normalize `.pr` into {repo,number,url}, or REFUSE: a `.pr` that is present but not
#      one of the accepted shapes (see the stdin contract above) must never fall through to the
#      "no PR" path — that silent fall-through once deleted a queue block while the PR sat open,
#      unmerged. This runs BEFORE any bookkeeping, so a refusal here (exit 9) leaves tickets.md
#      untouched.
#   3. PR-hygiene backstop: strip a leaked internal #N reference from the PR's title/body, and warn
#      if a Claude spec/plan artifact leaked into the diff. Scoped to the single reported .pr (not
#      every PR a multi-repo ticket opened).
#   4. The validation-evidence gate (no live-test evidence / gate measured a negative):
#      refuse to land, explain which of the two rules tripped, exit 3. A refusal here is a
#      product-judgment call the worker must never make for itself.
#   5. Every check that can refuse, before the first merge. Exit codes, in this order:
#        14  the report's tickets[] is not a list of {ticket:<number>,status:<string>,note?} objects
#            (or bare numbers equal to this ticket: a one-member batch). It could never land.
#        18  the main checkout is not on the branch main. Checked with --no-merge too: the landing
#            commits there and pushes main.
#        12  queue/tickets.md has uncommitted changes this run did not make
#            (GOVERN_QUEUE_FOREIGN_GUARD=0 disables it).
#        13  the report NAMES a PR that never reached the merge set, typically a .repo that names no
#            configured repo. Not 12, so a caller can tell the two apart.
#        11  no real work: the report names no PR, none is open on the ticket's branch, none merged
#            there with the head the worker's checkout holds, and there is no rootScope commit and no
#            lessonPatch (GOVERN_ALLOW_EMPTY_RESOLVE=1 overrides a deliberate no-op).
#        6   the report needs a prod migration and --migration-applied was not given, with or without
#            --no-merge. No script applies one: a human does, before the code merges. Exception: an
#            additive migration whose PRs all sit on local-first repos ships as auto-applying code.
#        10  a rootScope commit cannot be picked: not a git repo, uncommitted changes to tracked
#            files, no such commit, or it reaches into a sub-repo. Commits already on main (the same
#            commit or the same patch) are counted as landed.
#        5   a PR failed its gates; 3, as in step 4, when GitHub refused its CI jobs for an account
#            reason, which PARKS the ticket naming that. The gates are merge-pr.sh <repo> <pr> <N> --check, run for
#            every PR (it awaits CI through await-ci.sh):
#              0 mergeable or already merged · 2 human-merge/PR-only · 3 CI red/pending · 4 CI or PR
#              state unverifiable · 5 external-PR-blocked · 6 left-open (GOVERN_AUTONOMY
#              observe/pr-only) · 7 stale-pr-head · 8 wrong-base · 9 ci-refused-account
#            2 and 6 are LEFT OPEN BY DESIGN: the PR is deliberately not this harness's to merge, so
#            the ticket still lands with the PR surfaced. Any other non-zero code merges NONE of the
#            ticket's PRs. On 3, ci-log.sh's bounded excerpt of the failing run is printed too; it is
#            fail-open and never changes the refusal.
#   6. Merge, repo by repo in the configured order, stopping at the first failure (exit 5) and listing
#      what merged and what did not. An already merged PR counts as merged. For each other one,
#      post-merge-check.sh runs the configured check on origin/main plus that PR, and only a pass is
#      merged. Then rootScope commits are cherry-picked onto local main and pushed; a conflict rolls
#      main back and exits 10, naming the PRs that already merged. Every refusal here leaves the ticket
#      queued, and a re-run is safe: what is already on main is counted, not merged again.
#   7. Only once nothing above refused: pipe the report into land-resolution.sh <N>, the actual
#      tickets.md edit + commit + push. A non-empty report `.tickets` array lands PER TICKET;
#      the first member that lands carries newTickets, and when none lands they are filed on their own.
#      A Done-when clause the report grades "not met" keeps the ticket in the queue with only the
#      unmet clauses (land-resolution.sh --keep-unmet, "unmet":<count> on the history row);
#      --accept-unmet deletes the block regardless. Exit codes, all after any merge:
#        12 and 18  as in step 5, met here because the checkout changed since, or because --no-merge
#            skipped 12 there. Nothing was edited.
#        8   land-resolution.sh failed for a reason with no code of its own here.
#        15  booked nothing: every group member was parked/failed, so no "resolved" history row and
#            no "landed" print.
#        16  the resolve commit is on local main but land-resolution.sh could not push it to
#            origin/main (its exit 10): origin still shows the ticket open until reconciled.
#        19  the bookkeeping commit failed; the edit is still in the tickets file.
#      After the landing succeeds, the report's ROOT-level lessonPatch is applied by the
#      split-off lesson-route.sh, which commits the lesson as its own commit. A routing failure
#      (e.g. an at-budget appendix refusal) is PRINTED to the caller — loud, at resolve's own
#      output level, never buried in a bookkeep log line — but does not fail the resolve: the
#      landing already happened, so the ticket stays booked, and the line says whether the lesson
#      reached its file (its exits 10 and 19: never apply it again) or not (18, and any other code).
#      Each ticket's outcome goes into ticket-history.jsonl under its own number as it is booked, in
#      the {ticket,run,status,ts} shape every reader expects.
#   8. Worker-boundary cleanup that belongs wherever a worker's resolution actually lands: tear down
#      the ticket's worktree (its dispatch record, else the report's rootScope.worktree) with
#      `rm.sh --landed`, which never discards work: a worktree holding anything unshipped is KEPT and
#      what it holds is printed. Also kept: one holding a root commit the report never
#      named, one with a live process inside (the process is named; `worktree:rm --sweep` takes it once
#      it is idle), and a group's while any member did not land.
#      The report's PRs are copied into the record first, so a kept worktree's record still says which
#      PRs merged. The report and agent records of the tickets that landed are removed; one
#      that stays open with unmet clauses keeps its reports as reports/<N>.<epoch>.json.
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

# ── 2b. Everything that can refuse, before the first merge. A merge cannot be taken back, so every
#    check runs first and a refusal in this part always leaves every PR as it was. ─────────────────
#
# Report tickets[] SHAPE: a malformed array (for example "tickets":["114"], strings) can never land,
# so no merge is spent on it.
if [[ "$(jq -r '(.tickets // []) | length == 0 or all(.[]; (type == "object" and (.ticket | type == "number") and (.status | type == "string")) or (type == "number" and . == $n))' --argjson n "$N" <<<"$report" 2>/dev/null || echo false)" != "true" ]]; then
  echo "resolve-ticket #$N: the report's tickets array is malformed (shape: $(printf '%s' "$report" | jq -c '.tickets' 2>/dev/null | cut -c1-200)); refusing BEFORE any merge or bookkeeping: no merge, no landing, no history row, the queue block stays. Accepted shapes: absent/null (single-ticket), [{ticket:<number>,status:<string>,note?}] (group), or a bare-number array equal to this ticket ([$N], a one-member batch). A string array is never coerced into single-ticket semantics. Fix the report's tickets array and re-run." >&2
  exit 14
fi

# The main checkout must be on main: the landing commits there and pushes main, with or without a
# merge, so --no-merge does not skip this.
_guard_rc=0
govern::publish_guard "$WS_ROOT" || _guard_rc=$?
if [[ "$_guard_rc" -ne 0 ]]; then
  echo "resolve-ticket #$N: refused before any merge or bookkeeping. Nothing was merged." >&2
  exit "$_guard_rc"
fi

# A tickets file with uncommitted changes this run did not make cannot be booked (exit 12), and
# finding that out after the merge leaves a merged PR with an unbooked ticket. --no-merge skips it:
# no merge is at stake, and land-resolution.sh makes the same check itself.
if [[ "$NO_MERGE" -ne 1 ]]; then
  _foreign="$(govern::queue_foreign_changes "$TICKETS_FILE")"
  if [[ -n "$_foreign" ]]; then
    govern::queue_foreign_refusal "resolve-ticket #$N" "$_foreign"
    echo "resolve-ticket #$N: nothing was merged." >&2
    rt_record_history parked "queue has uncommitted changes: refused before merge"
    exit 12
  fi
fi

# ── 2c. Is there real work? Collect the ticket's PRs once; everything below reads this list. ─────
# The merged PRs on the ticket's branch whose head is exactly what the worker's checkout holds: the
# work of a report that names no PR, when the PR was merged by hand or by an earlier run. The head
# must match, or an old PR on a reused branch would pass for this worker's work.
rt_merged_branch_prs() { # -> "repo<TAB>number<TAB>url" lines
  local rec path primary repo head num state url _rest
  rec="$(govern::ticket_record "$N" 2>/dev/null || true)"
  path="$(jq -r '.path // ""' <<<"${rec:-null}" 2>/dev/null || true)"
  [[ -n "$path" ]] || return 0
  primary="$(jq -r '.primary // empty' <<<"$rec" 2>/dev/null || true)"
  [[ "$primary" =~ ^[0-9]+$ ]] || primary="$N"
  while IFS= read -r repo; do
    [[ -n "$repo" && -e "$path/$repo/.git" ]] || continue
    head="$(git -C "$path/$repo" rev-parse -q --verify HEAD 2>/dev/null || true)"
    [[ -n "$head" ]] || continue
    while IFS=$'\t' read -r num state url _rest; do
      [[ -n "$num" && "$state" == "MERGED" ]] || continue
      if govern::pr_head_is "$repo" "$num" "$head" >/dev/null 2>&1; then
        printf '%s\t%s\t%s\n' "$repo" "$num" "$url"
      fi
    done < <(govern::branch_prs "$repo" "$(govern::ticket_branch "$primary" "$repo")" 2>/dev/null || true)
  done < <(govern::_repos_merge_first)
  return 0
}

pr_lines="$(govern::collect_ticket_prs "$N" "$report")"
_report_names_pr="$(govern::report_prs - <<<"$report")"
if [[ -z "$pr_lines" && -n "$_report_names_pr" && "$NO_MERGE" -ne 1 ]]; then
  # The report NAMES a PR but the merge set is empty: a contradiction, not a PR-less resolve
  # (typically a repo that matches nothing configured). Landing would delete the queue block against
  # a PR that never merged. Exit 13, not 12: a caller can tell this from a dirty tickets.md.
  echo "resolve-ticket #$N: the report NAMES a PR ($(jq -rs 'map("\(.repo // "?")#\(.number // "?")") | join(", ")' <<<"$_report_names_pr" 2>/dev/null || echo '?')) but the merge path collected no PR to merge: the two consumers of the same field disagree. NOT landing: the queue block stays, nothing was merged. Check the repo name against the configured repos (and any collect_ticket_prs warning above), fix the report, then re-run: or merge by hand and re-run with --no-merge." >&2
  rt_record_history parked "reported PR did not reach the merge set"
  exit 13
fi
if [[ -z "$pr_lines" && -z "$_report_names_pr" ]]; then
  pr_lines="$(rt_merged_branch_prs)"
  [[ -z "$pr_lines" ]] || echo "resolve-ticket #$N: the report names no PR; found already merged on the ticket's branch: $(awk -F'\t' '{printf "%s%s#%s", sep, $1, $2; sep=", "}' <<<"$pr_lines")" >&2
fi
# Found PRs go into the report, so the landing, the dispatch record and the history row name them too.
if [[ -n "$pr_lines" && -z "$_report_names_pr" ]]; then
  report="$(jq -c --arg l "$pr_lines" '.prs = ($l | split("\n") | map(select(length > 0) | split("\t")
    | {repo: .[0], number: (.[1] | tonumber), url: (.[2] // "")}))' <<<"$report" 2>/dev/null || printf '%s' "$report")"
fi
_rs_n="$(jq -r '(.rootScope.commits // []) | length' <<<"$report" 2>/dev/null || echo 0)"

# A report that claims "resolved" with nothing behind it must not take the ticket off the queue.
# GOVERN_ALLOW_EMPTY_RESOLVE=1 is the way through for a deliberate no-op.
if [[ -z "$pr_lines" && -z "$_report_names_pr" && "${_rs_n:-0}" -eq 0 && "${GOVERN_ALLOW_EMPTY_RESOLVE:-0}" != "1" \
      && "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" != "true" ]]; then
  echo "resolve-ticket #$N: report claims status 'resolved' but nothing actually changed (no PR, no root-scope commit, no lessonPatch): refusing BEFORE bookkeeping so the ticket stays queued. If this is a deliberate no-op, re-run with GOVERN_ALLOW_EMPTY_RESOLVE=1." >&2
  rt_record_history parked "empty resolve refused: nothing changed"
  exit 11
fi

# ── 3. Prod migration: no shipped script applies one, so a needed migration is a human step that
#    comes BEFORE the merge: code that expects the new schema must not reach main ahead of it.
#    --migration-applied is the operator saying it is done. The one exception is an additive migration
#    whose PRs all sit on local-first repos: it ships as auto-applying code inside the PR. ──────────
mneeded="$(jq -r '.migration.needed // false' <<<"$report" 2>/dev/null || echo false)"
mdestr="$(jq -r '.migration.destructive // false' <<<"$report" 2>/dev/null || echo false)"
if [[ "$mneeded" == "true" && "$mdestr" != "true" && -n "$pr_lines" ]]; then
  _all_localfirst=1
  while IFS=$'\t' read -r _lfr _lfp _lfu; do
    [[ -n "$_lfr" ]] || continue
    govern::is_local_first_repo "$_lfr" || { _all_localfirst=0; break; }
  done <<< "$pr_lines"
  if [[ "$_all_localfirst" == "1" ]]; then
    echo "resolve-ticket #$N: additive migration ships as auto-applying code on local-first repo(s): no prod apply needed; proceeding as a normal resolve" >&2
    mneeded="false"
  fi
fi
if [[ "$mneeded" == "true" && "$MIGRATION_APPLIED" -ne 1 ]]; then
  echo "resolve-ticket #$N: needs a prod migration ($(jq -r '.migration.name // "?"' <<<"$report")): apply it by hand, then re-run with --migration-applied. Nothing was merged." >&2
  rt_record_history parked "prod migration needed"
  exit 6
fi

# ── 3b. Root scope: can the worker's meta-worktree commits (scripts/**, governor/**: root paths have
#    no PR of their own) be picked onto local main? The guard above already proved HEAD is main.
#    Untracked files are no obstacle: git itself refuses a pick that would overwrite one. ───────────
rt_root_scope_refuse() { # <message> <history note>
  echo "resolve-ticket #$N: $1 NOT landing. Nothing was merged." >&2
  rt_record_history parked "rootScope: $2"
  exit 10
}
# Is <full-sha> already on main, itself or as a commit with the same patch? A second run after a
# partial landing meets the commits the first one picked.
rt_commit_on_main() { # <full-sha>
  git -C "$WS_ROOT" merge-base --is-ancestor "$1" HEAD 2>/dev/null && return 0
  local marks
  marks="$(git -C "$WS_ROOT" cherry HEAD "$1" 2>/dev/null || true)"
  grep -qxF -- "- $1" <<<"$marks"
}
_rs_pick=()
_rs_already=0
if [[ "${_rs_n:-0}" -gt 0 ]]; then
  git -C "$WS_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || rt_root_scope_refuse "rootScope.commits reported but $WS_ROOT is not a git repo." "main checkout is not a git repo"
  [[ -z "$(git -C "$WS_ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]] \
    || rt_root_scope_refuse "rootScope.commits reported but the main checkout has uncommitted changes to tracked files. Clean it by hand, then re-run." "main checkout dirty"
  while IFS= read -r _rs_sha; do
    [[ -n "$_rs_sha" ]] || continue
    _rs_full="$(git -C "$WS_ROOT" rev-parse -q --verify "${_rs_sha}^{commit}" 2>/dev/null || true)"
    _rs_bad=""
    if [[ -z "$_rs_full" ]]; then
      _rs_bad="$_rs_sha (no such commit)"
    else
      _rs_paths="$(git -C "$WS_ROOT" diff-tree --no-commit-id --name-only -r "$_rs_full" 2>/dev/null || true)"
      while IFS= read -r _rs_p; do
        [[ -n "$_rs_p" ]] || continue
        for _rs_sub in ${REPOS[@]+"${REPOS[@]}"}; do
          case "$_rs_p" in "$_rs_sub"/*) _rs_bad="$_rs_sha touches sub-repo path $_rs_p"; break 2 ;; esac
        done
      done <<< "$_rs_paths"
    fi
    [[ -z "$_rs_bad" ]] \
      || rt_root_scope_refuse "rootScope commit $_rs_bad: only root paths are ever cherry-picked here, never a sub-repo. Fix the report and re-run." "bad commit ($_rs_bad)"
    if rt_commit_on_main "$_rs_full"; then
      _rs_already=$((_rs_already + 1))
    else
      _rs_pick+=("$_rs_full")
    fi
  done < <(jq -r '.rootScope.commits[]' <<<"$report" 2>/dev/null || true)
  [[ $(( _rs_already + ${#_rs_pick[@]} )) -gt 0 ]] \
    || rt_root_scope_refuse "rootScope.commits is not a list of commit ids. Fix the report and re-run." "commits is not a list"
  [[ "$_rs_already" -eq 0 ]] \
    || echo "resolve-ticket #$N: rootScope: $_rs_already commit(s) already on main, counted as landed" >&2
fi

# ── 3c. Every PR's gates, merging nothing: merge-pr.sh --check, which awaits CI itself. Its exit
#    codes fall in two classes:
#      LEFT OPEN BY DESIGN, still lands: 2 (human-merge repo, another account merges it) and 6
#        (GOVERN_AUTONOMY observe/pr-only). The work is done and the PR is surfaced; refusing here
#        would strand every ticket with a human-merge sibling and every pr-only workspace.
#      REFUSAL: 3, 4, 5, 7, 8, 9 and anything unexpected. The PR is not known to be good, and no
#        sibling merges either: half a multi-repo change on main is worse than none. ───────────────
_pr_repos=(); _pr_nums=(); _pr_rcs=()
_merged_now=""      # merged by this run
_merged_before=""   # found merged already
_unmerged=""        # refused, or never reached
rt_pr_is_merged() { # <repo> <pr>: rc 1 also when GitHub cannot say, and the merge gates decide then
  jq -e '(.mergedAt // "") != ""' >/dev/null 2>&1 < <(govern::pr_times "$1" "$2" 2>/dev/null || true)
}
rt_print_merge_state() { # what is on main and what is not, for a refusal
  if [[ -n "$_merged_now" ]]; then
    echo "resolve-ticket #$N: merged by this run: $_merged_now." >&2
  elif [[ -z "$_merged_before" ]]; then
    echo "resolve-ticket #$N: Nothing was merged." >&2
  fi
  [[ -z "$_merged_before" ]] || echo "resolve-ticket #$N: already merged before this run: $_merged_before." >&2
  [[ -z "$_unmerged" ]] || echo "resolve-ticket #$N: not merged: $_unmerged." >&2
  return 0
}

if [[ "$NO_MERGE" -eq 1 ]]; then
  echo "resolve-ticket #$N: --no-merge: skipping CI/merge (operator already handled it), landing directly" >&2
elif [[ -z "$pr_lines" ]]; then
  echo "resolve-ticket #$N: no PR found on the report (.pr/.prs[] empty, none discovered): nothing to merge; landing the resolution as-is." >&2
else
  while IFS=$'\t' read -r _mrepo _mnum _murl; do
    [[ -n "$_mrepo" && -n "$_mnum" ]] || continue
    _pr_repos+=("$_mrepo"); _pr_nums+=("$_mnum")
  done <<< "$pr_lines"
  _refused=0
  _ci_refused=""
  # Every PR is checked even after a refusal, so one run names everything there is to fix. The
  # scripts get no stdin: this one's may be an open pipe, and a check command may read it.
  for (( _i = 0; _i < ${#_pr_repos[@]}; _i++ )); do
    _mrepo="${_pr_repos[$_i]}"; _mnum="${_pr_nums[$_i]}"
    _mrc=0
    "$DIR/merge-pr.sh" "$_mrepo" "$_mnum" "$N" --check </dev/null || _mrc=$?
    _pr_rcs+=("$_mrc")
    _bad=1
    case "$_mrc" in
      0) _bad=0 ;;
      2) echo "resolve-ticket #$N: $_mrepo#$_mnum left open (human-merge repo: PR-only), surfaced, not merged; merge it yourself when ready." >&2
         _bad=0 ;;
      6) echo "resolve-ticket #$N: $_mrepo#$_mnum left open, GOVERN_AUTONOMY=$(govern::autonomy) (the governor opens PRs, it does not auto-merge; flip to auto to enable) [autonomy]" >&2
         if [[ "${GOVERN_KEEP_BLOCK_UNTIL_MERGE:-0}" == "1" ]]; then
           echo "resolve-ticket #$N: GOVERN_KEEP_BLOCK_UNTIL_MERGE=1: $_mrepo#$_mnum is still unmerged, so the queue block stays. Merge it yourself: gh pr merge $_mnum --repo $(govern::repo_slug "$_mrepo") --squash --delete-branch ; then re-run: resolve-ticket.sh $N --no-merge." >&2
         else
           _bad=0
         fi ;;
      3) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: CI is red or still pending. Fix CI (or wait for it), then re-run resolve-ticket." >&2
         rt_print_ci_excerpt "$_mrepo" "$_mnum" ;;
      4) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: CI or PR state could not be verified (gh network/auth/rate-limit/5xx). Investigate, then re-run." >&2 ;;
      5) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: external-PR safety guard blocked it (not this governor's own PR/branch). Merge it by hand via gh/web if trusted, then re-run with --no-merge." >&2 ;;
      7) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: stale-pr-head: the PR's head is not the head of the worker's branch in its worktree (commits made after the last push would not land). Re-ship from the worktree (govern:ship), then re-run." >&2 ;;
      8) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: wrong-base: the PR targets a branch other than the expected base (the dispatch record's, else the sub-repo's default). Retarget it (gh api -X PATCH repos/<owner>/<repo>/pulls/$_mnum -f base=<branch>), then re-run." >&2 ;;
      9) echo "resolve-ticket #$N: $_mrepo#$_mnum refused: ci-refused-account: GitHub refused the CI jobs before they ran (zero steps, no log: billing or a spending limit on the account). Not a code failure: fix the account, re-run CI, then re-run resolve." >&2
         _ci_refused="$_ci_refused${_ci_refused:+, }$_mrepo#$_mnum" ;;
      *) echo "resolve-ticket #$N: $_mrepo#$_mnum: merge-pr.sh --check exited $_mrc (unexpected)." >&2 ;;
    esac
    [[ "$_bad" -eq 0 ]] || _refused=1
  done
  if [[ "$_refused" -eq 1 ]]; then
    for (( _i = 0; _i < ${#_pr_repos[@]}; _i++ )); do
      _mref="${_pr_repos[$_i]}#${_pr_nums[$_i]}"
      if [[ "${_pr_rcs[$_i]}" -eq 0 ]] && rt_pr_is_merged "${_pr_repos[$_i]}" "${_pr_nums[$_i]}"; then
        _merged_before="$_merged_before${_merged_before:+, }$_mref"
      else
        _unmerged="$_unmerged${_unmerged:+, }$_mref"
      fi
    done
    rt_print_merge_state
    if [[ -n "$_ci_refused" ]]; then
      echo "resolve-ticket #$N: PARKED: CI refused for an account reason on $_ci_refused (billing / spending limit). Nothing was landed." >&2
      rt_record_history parked "ci refused for an account reason (billing/spending limit) on $_ci_refused: not a code failure"
      exit 3
    fi
    echo "resolve-ticket #$N: a PR is not known-good, NOT landing the resolution. A refusal above is information, not a failure of this script: fix it (or merge by hand), then re-run." >&2
    exit 5
  fi
fi

# ── 4. Merge, in the collected order (auto-merge repos before human-merge ones), and stop at the
#    first failure. ─────────────────────────────────────────────────────────────────────────────────
# Opt-in local sync (GOVERN_POST_MERGE_SYNC=1): fast-forward the sub-repo checkout to the just-merged
# remote so the driver's later reads of it are not stale. Only when no product run is live in the
# checkout (GOVERN_RUN_PROBE) and it sits on its default branch; ff-only, so a dirty or diverged
# checkout is left untouched, with a note to sync by hand. Every skip or failure leaves a pending-sync
# marker for the SessionStart hook, and a successful fast-forward clears it.
rt_post_merge_sync() { # <repo>
  [[ "${GOVERN_POST_MERGE_SYNC:-0}" == "1" ]] || return 0
  local repo="$1" ldir defbr curbr pending=""
  ldir="$(govern::repo_localdir "$repo")"
  defbr="$(govern::subrepo_default_branch "$ldir")"
  curbr="$(git -C "$ldir" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if govern::run_live "$repo" "$ldir"; then
    echo "resolve-ticket #$N: note: LIVE RUN reported by the run probe in local $repo checkout; skipping post-merge sync, run 'npm run sync' when it ends" >&2
    pending="live-run"
  elif [[ "$curbr" != "$defbr" ]]; then
    echo "resolve-ticket #$N: note: local $repo checkout is on '${curbr:-unknown}', not '$defbr'; skipping post-merge sync" >&2
    pending="ff-failed"
  elif ! git -C "$ldir" pull --ff-only origin "$defbr" >/dev/null 2>&1; then
    echo "resolve-ticket #$N: note: local $repo checkout not fast-forwarded to origin/$defbr; run 'npm run sync'" >&2
    pending="ff-failed"
  fi
  if [[ -n "$pending" ]]; then
    govern::pending_sync_mark "$repo" "$ldir" "$defbr" "$pending"
  else
    govern::pending_sync_clear "$repo"
  fi
  return 0
}

_merge_failed=0
for (( _i = 0; _i < ${#_pr_repos[@]}; _i++ )); do
  _mrepo="${_pr_repos[$_i]}"; _mnum="${_pr_nums[$_i]}"; _mref="$_mrepo#$_mnum"
  case "${_pr_rcs[$_i]}" in
    2) PR_DISPOSITIONS="$PR_DISPOSITIONS $_mref(human-merge-left-open)"; continue ;;
    6) PR_DISPOSITIONS="$PR_DISPOSITIONS $_mref(autonomy-left-open)"; continue ;;
  esac
  if [[ "$_merge_failed" -eq 1 ]]; then
    _unmerged="$_unmerged${_unmerged:+, }$_mref"
    continue
  fi
  if rt_pr_is_merged "$_mrepo" "$_mnum"; then
    # Its merged tree is main itself, so there is no prospective tree left to check.
    echo "resolve-ticket #$N: $_mref was already merged" >&2
    _merged_before="$_merged_before${_merged_before:+, }$_mref"
  else
    # Green on its own branch is not green once merged: each PR's CI ran on its own base. Check the
    # tree this merge would produce, on top of the siblings merged just above, while the PR is open.
    _pmrc=0
    "$DIR/post-merge-check.sh" "$_mrepo" "$_mnum" </dev/null || _pmrc=$?
    if [[ "$_pmrc" -ne 0 ]]; then
      echo "resolve-ticket #$N: $_mref NOT merged: the merged-tree check FAILED (rc=$_pmrc; 7 = the check command failed on origin/main plus this PR, 8 = that tree could not be built or verified). The PR stays open: fix it, then re-run." >&2
      _merge_failed=1
      _unmerged="$_unmerged${_unmerged:+, }$_mref"
      continue
    fi
    # CI was confirmed by the check above; the base and the head are read again right before the merge.
    _mrc=0
    GOVERN_SKIP_CI=1 "$DIR/merge-pr.sh" "$_mrepo" "$_mnum" "$N" </dev/null || _mrc=$?
    if [[ "$_mrc" -ne 0 ]]; then
      echo "resolve-ticket #$N: $_mref NOT merged: it passed every gate, then merge-pr.sh exited $_mrc at the merge (its own message is above)." >&2
      _merge_failed=1
      _unmerged="$_unmerged${_unmerged:+, }$_mref"
      continue
    fi
    echo "resolve-ticket #$N: merged $_mref" >&2
    _merged_now="$_merged_now${_merged_now:+, }$_mref"
  fi
  PR_DISPOSITIONS="$PR_DISPOSITIONS $_mref(merged)"
  rt_post_merge_sync "$_mrepo"
done
if [[ "$_merge_failed" -eq 1 ]]; then
  rt_print_merge_state
  echo "resolve-ticket #$N: NOT landing the resolution: the queue block stays. Fix the failure above, then re-run: a PR that is already merged is counted as merged." >&2
  exit 5
fi

# ── 4b. Root scope: pick the worker's root commits onto local main, after the merges and BEFORE
#    land-resolution.sh, which deletes the queue block: a failed pick must leave the ticket queued.
#    A root with no remote is a supported state: push_main then has nothing to do. ─────────────────
if [[ "${_rs_n:-0}" -gt 0 ]]; then
  if [[ "${#_rs_pick[@]}" -gt 0 ]]; then
    _rs_prehead="$(git -C "$WS_ROOT" rev-parse HEAD)"
    if ! ( cd "$WS_ROOT" && git cherry-pick -x "${_rs_pick[@]}" </dev/null ); then
      git -C "$WS_ROOT" cherry-pick --abort >/dev/null 2>&1 || true
      # Narrow rollback, never `reset --hard`: this script does not own everything in the checkout.
      [[ "$(git -C "$WS_ROOT" rev-parse HEAD)" == "$_rs_prehead" ]] \
        || git -C "$WS_ROOT" reset --mixed "$_rs_prehead" >/dev/null 2>&1 || true
      echo "resolve-ticket #$N: rootScope cherry-pick failed: main checkout rolled back to $_rs_prehead. NOT landing; the queue block stays. Resolve the conflict by hand, then re-run." >&2
      [[ -z "$_merged_now$_merged_before" ]] \
        || echo "resolve-ticket #$N: these PRs are already merged: $_merged_now${_merged_now:+${_merged_before:+, }}$_merged_before. A re-run is safe: it counts them as merged and skips a root commit that is already on main." >&2
      rt_record_history parked "rootScope: cherry-pick failed"
      exit 10
    fi
    echo "resolve-ticket #$N: rootScope landed ${#_rs_pick[@]} commit(s) onto main" >&2
  fi
  govern::push_main "$WS_ROOT" \
    || echo "resolve-ticket #$N: rootScope commits are on local main but were not pushed; the landing below tries again" >&2
fi

# ── 5. Land: pipe the report into the EXISTING land-resolution.sh (the real tickets.md edit +
#    commit + BK_LOCK/CAS push). Never reimplemented here.
#
#    A GROUP report (a non-empty `.tickets` array, a worker batched onto one branch/one PR as a
#    named group) lands PER TICKET instead of once: loop the array, and for each entry
#    read govern::batch_ticket_status (fail-closed: "" for a missing entry, an empty array, an
#    absent array, unparseable JSON, or an entry with no status). A "resolved" entry lands via
#    land-resolution.sh for THAT ticket number; "parked"/"failed" record the outcome in that
#    ticket's own history and leave its queue block in place; anything else (including a ticket the
#    array never names) is left untouched too, never a guess at what the worker meant. `newTickets`/
#    `lessonPatch` are group-wide findings the worker states once, so only the FIRST member that lands
#    carries them; every later member's call gets them stripped, so a filed ticket or a promoted
#    lesson is never applied twice for one worker run. The first that lands, not the primary: a parked
#    primary would otherwise take the findings down with it.
#
#    An EMPTY or absent `.tickets` array is the single-ticket path: a worker that never named a group
#    must not have to remember to omit the field. ─────────
# The ticket's worktree still exists at landing time (the teardown further down removes it), and cited evidence files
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

# The history note names EVERY PR with its disposition (merged / human-merge-left-open /
# autonomy-left-open), so nothing a multi-repo ticket opened is silently dropped from the row.
_rnote="${PR_DISPOSITIONS:-}"
_rnote="${_rnote# }"
[[ -n "$_rnote" ]] || _rnote="$(printf '%s\n' "$pr_lines" | awk -F'\t' 'NF>=2{printf "%s%s#%s",sep,$1,$2; sep=", "}')"
[[ -n "$_rnote" ]] || _rnote="$(govern::report_prs - <<<"$report" | jq -rs '.[0].url // ""' 2>/dev/null || true)"

LANDED=""   # the ticket numbers booked by this run, space separated
KEPT_OPEN="" # those of them that stay in the queue with unmet clauses

# Run land-resolution.sh and turn its exit code into this script's. Returns only on success.
rt_land_call() { # <who, for messages> <report body> <land-resolution args>...
  local who="$1" body="$2" rc=0 again
  shift 2
  printf '%s' "$body" | "$DIR/land-resolution.sh" "$@" || rc=$?
  [[ "$rc" -ne 0 ]] || return 0
  again="re-run resolve-ticket.sh $N --no-merge with the same report and flags"
  [[ -z "$LANDED" ]] || again="$again (already booked in this run, with the report's newTickets: ${LANDED}; take both out of the report first)"
  case "$rc" in
    10) echo "resolve-ticket #$N: $who is committed on local main, but its push to origin/main failed: origin does not show it yet. Reconcile ('git pull --rebase origin main && git push') before the next ticket." >&2
        exit 16 ;;
    12) echo "resolve-ticket #$N: PR merged; queue not booked: the tickets file has uncommitted changes this run did not make. Clean it, then $again." >&2
        exit 12 ;;
    18) echo "resolve-ticket #$N: $who NOT booked: the main checkout is not on main (named above). Any PR merged above stays merged. Switch it to main, then $again." >&2
        exit 18 ;;
    19) echo "resolve-ticket #$N: $who NOT booked: the commit failed (git's reason is above) and the edit is still in the tickets file. Fix the cause and restore that file, then $again." >&2
        exit 19 ;;
    *)  echo "resolve-ticket #$N: land-resolution.sh failed (exit $rc) for $who, NOT booked. Check the error above, then $again." >&2
        exit 8 ;;
  esac
}

# Land one ticket and write its history row. The call gets only the doneWhen clauses that belong to
# this ticket (a clause's own `ticket`, else the primary), each stamped with its number, so nothing
# downstream has to know which member was the primary. A clause graded "not met" keeps the block, cut
# down to what is unmet, unless --accept-unmet closes the ticket anyway.
rt_land_ticket() { # <ticket> <who, for messages>
  local t="$1" who="$2" body unmet carry=true flags=()
  [[ -z "$LANDED" ]] || carry=false
  body="$(jq -c --arg p "$N" --argjson t "$t" --argjson carry "$carry" '
    (if $carry then . else .newTickets = [] | .lessonPatch = null end)
    | if (.doneWhen | type) == "array" then
        .doneWhen |= map(select(type == "object" and ((.ticket // $p) | tostring | ltrimstr("#")) == ($t | tostring))
                         | .ticket = $t)
      else . end' <<<"$report")" || {
    echo "resolve-ticket #$N: could not prepare the report for $who, NOT booked." >&2
    exit 8
  }
  # Read as land-resolution.sh reads it (any case and spacing): a grade it would keep the block for
  # must never be missed here, or the flag is not passed and the block is deleted.
  unmet="$(jq '[(.doneWhen // []) | arrays | .[]
    | select(.verdict | tostring | gsub("[[:space:]]+"; " ") | sub("^ "; "") | sub(" $"; "") | ascii_downcase == "not met")]
    | length' <<<"$body")" || {
    echo "resolve-ticket #$N: could not read the doneWhen verdicts for $who, NOT booked." >&2
    exit 8
  }
  if [[ "$unmet" -gt 0 && "$ACCEPT_UNMET" -eq 0 ]]; then
    flags=(--keep-unmet)
    RT_HISTORY_EXTRA="{\"unmet\":$unmet}"
  fi
  rt_land_call "$who" "$body" "$t" ${flags[@]+"${flags[@]}"}
  if [[ "${#flags[@]}" -gt 0 ]]; then
    echo "resolve-ticket #$N: #$t stays in the queue with only its $unmet unmet Done-when clause(s); --accept-unmet closes a ticket regardless." >&2
    KEPT_OPEN="${KEPT_OPEN:+$KEPT_OPEN }$t"
  fi
  LANDED="${LANDED:+$LANDED }$t"
  rt_record_history resolved "$_rnote" "$t"
  RT_HISTORY_EXTRA='{}'
  return 0
}

# The pre-flight already refused every array that is not made of {ticket,status} objects and bare
# numbers equal to this ticket. Bare numbers alone are a one-member batch and land singly; beside
# objects, a bare number is this ticket reported resolved.
_is_group=0
if [[ "$(jq -r '[(.tickets // [])[] | objects] | length > 0' <<<"$report" 2>/dev/null || echo false)" == "true" ]]; then
  _is_group=1
  report="$(jq -c '.tickets |= map(if type == "number" then {ticket: ., status: "resolved"} else . end)' <<<"$report")"
fi

if [[ "$_is_group" -eq 1 ]]; then
  while IFS= read -r _gt; do
    [[ "$_gt" =~ ^[0-9]+$ ]] || continue
    _gstatus="$(govern::batch_ticket_status "$report" "$_gt")"
    _gnote="$(govern::batch_ticket_note "$report" "$_gt")"
    case "$_gstatus" in
      resolved)
        rt_land_ticket "$_gt" "group member #$_gt"
        ;;
      parked|failed)
        echo "resolve-ticket #$N: group member #$_gt reported '$_gstatus', left in the queue" >&2
        rt_record_history "$_gstatus" "${_gnote:-group landing: reported $_gstatus, not resolved}" "$_gt"
        ;;
      *)
        echo "resolve-ticket #$N: group member #$_gt has no explicit 'resolved' entry in the report's tickets array, left in the queue" >&2
        ;;
    esac
  done < <(jq -r '.tickets[].ticket // empty' <<<"$report" 2>/dev/null || true)
  # No member landed, so none carried the group's findings: file them on their own.
  # A newTickets of the wrong shape counts too, so land-resolution.sh refuses it out loud.
  _new_n="$(jq -r '(.newTickets // []) | if type == "array" then length else 1 end' <<<"$report" 2>/dev/null || true)"
  if [[ -z "$LANDED" && "${_new_n:-0}" -gt 0 ]]; then
    rt_land_call "the report's newTickets" "$report" "$N" --new-tickets-only
    echo "resolve-ticket #$N: no group member landed; the report's $_new_n new ticket(s) were filed on their own. Take them out of the report before any re-run." >&2
  fi
else
  rt_land_ticket "$N" "ticket #$N"
fi

# ── 5b. Root-level lesson routing, via the split-off lesson-route.sh (called AFTER the landing:
#    the resolve commit is already in, so a lesson failure can never cost the booking, but it MUST
#    be visible where the advisor reads, not only in a log line). It reads the whole report, so it
#    runs exactly once per resolve, keyed on $N, whichever group members landed. ──
#    The lesson pipeline is an install component (SHIPLOOP_LESSONS, off in a thin install): switched
#    off, the lesson is printed for the advisor instead of written into CLAUDE.md.
if [[ "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" == "true" ]] && [[ "${SHIPLOOP_LESSONS:-1}" == "0" ]]; then
  echo "resolve-ticket #$N: the report carries a lessonPatch, not routed (the lesson pipeline is off: SHIPLOOP_LESSONS=0). Apply it by hand if it is worth keeping:" >&2
  jq -r '.lessonPatch | if type == "object" then "  \(.file // "CLAUDE.md") \(.anchor // ""): \(.text // "")" else "  \(tostring)" end' <<<"$report" >&2 2>/dev/null || true
elif [[ "$(jq -r '.lessonPatch != null' <<<"$report" 2>/dev/null || echo false)" == "true" ]]; then
  _lesson_title="$(govern::ticket_title "$N" "$TICKETS_FILE")"
  # What to do next depends on whether the lesson reached its file: applying it again on top of an edit
  # or a commit that is already there would write it twice. The ticket stays booked in every case.
  _lesson_rc=0
  printf '%s' "$report" | "$DIR/lesson-route.sh" "$N" ${_lesson_title:+--title "$_lesson_title"} || _lesson_rc=$?
  case "$_lesson_rc" in
    0) ;;
    10) echo "resolve-ticket #$N: LESSON NOT PUSHED: it is committed on local main, but the push to origin/main failed. The ticket is booked. Reconcile ('git pull --rebase origin main && git push'); do not apply the lesson again." >&2 ;;
    18) echo "resolve-ticket #$N: LESSON NOT WRITTEN: the main checkout is not on main (named above). The ticket is booked. Switch it to main, then re-run only this step, from the workspace root, with the JSON below on stdin: bash scripts/lib/hub-resolve.sh --run govern/lesson-route.sh $N" >&2
        jq -c '{lessonPatch}' <<<"$report" >&2 || true ;;
    19) echo "resolve-ticket #$N: LESSON NOT COMMITTED: it is written in its file, but the commit failed (git's reason is above). The ticket is booked. Fix the cause, then commit that edit or restore the file; do not apply the lesson again on top of it." >&2 ;;
    *) echo "resolve-ticket #$N: LESSON ROUTING FAILED (nothing landed; the queue block and booking are unaffected). The refusal is printed above: fix the report's lessonPatch and re-run resolve with --no-merge, or apply the lesson by hand." >&2 ;;
  esac
fi

# ── 6. Worker-boundary cleanup that belongs wherever a resolution lands: worktree teardown. ──
if [[ -z "${GOVERN_WORKTREE_CMD:-}" ]]; then
  # Which worktree: the ticket's dispatch record, else the report's rootScope.worktree (the ONLY
  # signal a root-scope-only ticket with no packet carries). A non-destructive lookup first, so the
  # worktree can be inspected before rm.sh ever runs.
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
    # the teardown below, and rm.sh --landed leaves root commits to its caller. Compare the
    # worktree's commits ahead of local main against what rootScope.commits named; leave the worktree
    # INTACT if anything is unaccounted for: the ticket's own resolution already landed above, this
    # only protects whatever ELSE is sitting on that worktree's detached HEAD.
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
    # A group shares one worktree, and a member that did not land still needs it: its notes and
    # half-done work are there for the retry. That is every member the report names, and every open
    # ticket whose dispatch record points here though the report never mentions it.
    _wt_open=""
    if [[ "$_is_group" -eq 1 ]]; then
      while IFS= read -r _wt_t; do
        [[ "$_wt_t" =~ ^[0-9]+$ ]] || continue
        case " $LANDED $_wt_open " in *" $_wt_t "*) continue ;; esac
        _wt_open="${_wt_open:+$_wt_open }$_wt_t"
      done < <(jq -r '.tickets[].ticket // empty' <<<"$report" 2>/dev/null || true
               for _wt_t in $(govern::worktree_tickets "$_wt_name" 2>/dev/null || true); do
                 if govern::ticket_exists "$_wt_t" "$TICKETS_FILE"; then echo "$_wt_t"; fi
               done)
    fi
    if [[ -n "$_wt_unreported" ]]; then
      echo "resolve-ticket #$N: worktree '$_wt_name' has commit(s) not reachable from local main and not named in rootScope.commits ($_wt_unreported) — refusing to tear it down. Recover them by hand from $_wt_path, then run 'npm run worktree:rm -- $_wt_name --force' yourself once they're safe." >&2
    elif [[ -n "$_wt_busy" ]]; then
      echo "resolve-ticket #$N: worktree '$_wt_name' kept: a process is running inside $_wt_path ($(printf '%s' "$_wt_busy" | awk '{printf "%spid %s (%s)", sep, $1, $2; sep=", "}')). The ticket is landed; 'npm run worktree:rm -- --sweep' removes the worktree once it is idle." >&2
    elif [[ -n "$_wt_open" ]]; then
      echo "resolve-ticket #$N: worktree '$_wt_name' kept at $_wt_path: group member(s) $_wt_open did not land and their work and notes are there. Remove it with 'npm run worktree:rm -- $_wt_name' once they are done." >&2
    elif ! ( cd "$WS_ROOT" && bash "$GOVERN_MECH_DIR/worktree/rm.sh" --landed "$_wt_name" </dev/null >&2 ); then
      # rm.sh has just printed every reason. The booking stands either way.
      echo "resolve-ticket #$N: worktree '$_wt_name' kept at $_wt_path: it holds what is listed above, which never shipped. The landing itself is done. Ship or save that work, then run 'npm run worktree:rm -- $_wt_name'." >&2
    fi
  fi
fi

# ── 7. Refuse to claim a landing that did not happen ──────────────────────────────────────────
# Each landed ticket wrote its own "resolved" history row when it was booked. A group report whose
# every member is parked/failed booked nothing, and printing "landed" for it is exactly the silent
# failure this script exists to refuse: exit non-zero so the caller knows the queue blocks named in
# the per-member lines above are live.
if [[ -z "$LANDED" ]]; then
  echo "resolve-ticket #$N: booked nothing: no group member on this report was resolved. NOT recording 'resolved'." >&2
  exit 15
fi

# ── 5c. Post-landing state cleanup: the per-ticket runtime records this resolve just consumed.
#    Everything here is gitignored, per-machine state whose owning ticket has now LANDED, so it
#    is dead weight the moment the booking commits — and it never was: reports/<N>.json and
#    agents/<N>/ piled up per ticket forever. Best-effort and silent about absence: a --no-merge
#    re-run, or a workspace that never captured a report, simply has nothing to remove.
#    An unresolved attempt's report is saved as reports/<N>.<epoch>.json, and those go too once the
#    ticket closes. A ticket kept open by unmet clauses gets another attempt, and these files are the
#    only place the earlier ones say what went wrong, so they stay; the report just landed joins them,
#    because the queue block keeps the unmet clauses but not the evidence given for them. It must not
#    stay as reports/<N>.json, which the next resolve would read as a new report. ─────────
rt_state_cleanup() { # <ticket-number>...
  local t aid f e
  for t in "$@"; do
    [[ "$t" =~ ^[0-9]+$ ]] || continue
    if [[ " $KEPT_OPEN " == *" $t "* ]]; then
      if [[ -f "$GOVERNOR_DIR/reports/$t.json" ]]; then
        e="$(date +%s)"
        while [[ -e "$GOVERNOR_DIR/reports/$t.$e.json" ]]; do e=$((e + 1)); done
        mv -f "$GOVERNOR_DIR/reports/$t.json" "$GOVERNOR_DIR/reports/$t.$e.json" 2>/dev/null || true
      fi
    else
      rm -f "$GOVERNOR_DIR/reports/$t.json" 2>/dev/null || true
      for f in "$GOVERNOR_DIR/reports/$t".*.json; do
        e="${f#"$GOVERNOR_DIR/reports/$t."}"; e="${e%.json}"
        if [[ "$e" =~ ^[0-9]+$ ]]; then rm -f "$f" 2>/dev/null || true; fi
      done
    fi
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
# Only what landed: a parked member's report and agent records are what its retry reads.
# shellcheck disable=SC2086  # a space-separated list of ticket numbers
rt_state_cleanup $LANDED

_rlanded=""
[[ "$_is_group" -eq 0 ]] || _rlanded=" #${LANDED// / #}"
echo "resolve-ticket #$N: landed$_rlanded${_rnote:+, PRs: $_rnote}" >&2
# One fact line on what the ticket cost, read from the history row just written; nothing prints
# when the row has no elapsed time or the spend component is off.
if [[ "${SHIPLOOP_SPEND_AWARENESS:-1}" != "0" ]] && declare -F govern::spend_ticket_line >/dev/null 2>&1; then
  _spend_line="$(govern::spend_ticket_line "${LANDED%% *}" 2>/dev/null || true)"
  [[ -z "$_spend_line" ]] || echo "$_spend_line" >&2
fi
exit 0
