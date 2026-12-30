#!/usr/bin/env bash
# facts.sh: the one owner of each fact the harness reads from GitHub, git or the process table about
# a PR, its CI, a worktree or a ticket. Source, don't execute. lib/common.sh sources it for every
# govern script; worktree/rm.sh, worktree/reap.sh and lib/landed.sh source it directly. It sets no
# shell options, so a caller running without `set -e` (the worktree scripts) sources it unchanged,
# and every function ends with an explicit return so a caller's `set -e` never trips on a test.
#
#   govern::pr_times <repo> <pr>           {createdAt,mergedAt} of one PR; rc 1 when gh gives no object
#   govern::pr_view <repo> <pr>            one `gh pr view` shape: {number,state,mergedAt,headRefName,
#                                          headRefOid,baseRefName,url}; rc 1 when gh gives no object
#   govern::pr_state <repo> <pr>           OPEN | MERGED | CLOSED, squash-aware; rc 1 + empty when
#                                          the lookup fails ("not known", never "not merged")
#   govern::pr_head_is <repo> <pr> <sha>   rc 0 head matches, 1 differs (prints the PR's head), 2
#                                          unverifiable
#   govern::pr_base_is <repo> <pr> <br>    rc 0 base matches, 1 differs (prints the PR's base), 2
#                                          unverifiable
#   govern::branch_prs <repo> <branch>     every PR whose head is <branch>, one
#                                          "number<TAB>state<TAB>url<TAB>mergedAt<TAB>base<TAB>head"
#                                          line each (head = the PR's head commit)
#   govern::ci_state <repo> <pr>           one CI snapshot: green | red | pending | refused | empty |
#                                          error (await-ci.sh owns polling)
#   govern::worktree_busy <path>           rc 0 when a process has its cwd inside, one "pid comm" line
#                                          each; rc 1 idle
#   govern::ticket_record <N>              the dispatch record (worktree/lib/registry.sh) as JSON
#   govern::ticket_worktree <N>            "name<TAB>path" of the ticket's worktree; rc 1 none
#   govern::worktree_tickets <name>        ticket numbers whose record names worktree <name>
#   govern::ticket_resolved <N>            rc 0 the ticket was filed and is gone from the queue on
#                                          origin/main, 1 still there, 2 unknown
#   govern::spend_project_dir              the workspace's Claude project dir (its transcripts), "" none
#   govern::ticket_worker_live <N>         rc 0 and "<minutes> <worktree>" when a worker on the ticket
#                                          wrote its transcript in the last 45 minutes; rc 1 otherwise
#   govern::record_open_prs <N>            the ticket's open PRs on its own head branches, for a report
#                                          that names none: "repo<TAB>number<TAB>url" lines
#   govern::record_pr_landed <dir> <repo> <N> [commit]
#                                          rc 0 when the record's PR for <repo> MERGED with the head
#                                          <dir> holds (or with <commit>), so those commits landed
#                                          whatever git ancestry says after a squash
#   govern::worktree_branch_unsaved <repo-dir> <repo> <name> [checkout]
#                                          rc 0 when deleting local branch <name> would lose commits:
#                                          prints how many are neither pushed nor landed ("?" when git
#                                          cannot say); rc 1 nothing to lose

GOVERN_FACTS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GOVERN_FACTS_WS_ROOT="${GOVERN_WS_ROOT:-$(cd "$GOVERN_FACTS_LIB_DIR/../../.." && pwd)}"
# The mechanism tree this lib sits in: a workspace copy's scripts/, or the plugin's templates/ when
# the runner serves it (SHIPLOOP_PLUGIN_ROOT exported).
GOVERN_FACTS_MECH_DIR="$(cd "$GOVERN_FACTS_LIB_DIR/../.." && pwd)"
# The ticket format (govern::ticket_exists, govern::ticket_heading_pickaxe) for ticket_resolved: a
# caller that sourced lib/common.sh already has it; the worktree scripts get it here.
if ! declare -F govern::ticket_exists >/dev/null 2>&1 && [ -f "$GOVERN_FACTS_LIB_DIR/tickets.sh" ]; then
  # shellcheck source=tickets.sh
  source "$GOVERN_FACTS_LIB_DIR/tickets.sh"
fi

# A squash merge reports MERGED like any other merge, and a PR GitHub reports CLOSED with a merge
# time is also merged; that time is the fact that decides. The one normalization every PR state
# read applies, as a jq expression over a `gh pr view`/`gh pr list` object.
GOVERN_PR_STATE_JQ='if ((.mergedAt // "") != "") then "MERGED" else (.state // "") end'

# owner/repo for a short repo name; a value that already holds a slash is a slug and passes through.
govern::_facts_slug() { # <repo>
  case "$1" in
    */*) printf '%s' "$1" ;;
    *) if declare -F govern::repo_slug >/dev/null 2>&1; then govern::repo_slug "$1"
       elif declare -F wsp_repo_slug >/dev/null 2>&1; then wsp_repo_slug "$1"
       fi ;;
  esac
  return 0
}

# Every gh read here is bounded when common.sh's bounded runner is loaded: a hung gh must read as
# "unverifiable", never hang the resolve or the status view that asked.
govern::_facts_gh() { # <gh args...>
  if declare -F govern::run_bounded >/dev/null 2>&1; then
    govern::run_bounded 30 gh "$@"
  else
    gh "$@"
  fi
}

# When a PR was opened and merged, for the history row: {createdAt, mergedAt}, either null while
# unknown. A separate reader from pr_view so asking for the times never asks for anything else.
govern::pr_times() { # <repo> <pr> -> compact JSON object; rc 1 when gh gives no object
  local slug out
  command -v gh >/dev/null 2>&1 || return 1
  slug="$(govern::_facts_slug "$1")"
  [[ -n "$slug" && -n "${2:-}" ]] || return 1
  out="$(govern::_facts_gh pr view "$2" --repo "$slug" --json createdAt,mergedAt 2>/dev/null || true)"
  jq -ce 'select(type == "object")' <<<"$out" 2>/dev/null || return 1
  return 0
}

govern::pr_view() { # <repo> <pr> -> compact JSON object
  local slug out
  command -v gh >/dev/null 2>&1 || return 1
  slug="$(govern::_facts_slug "$1")"
  [[ -n "$slug" && -n "${2:-}" ]] || return 1
  out="$(govern::_facts_gh pr view "$2" --repo "$slug" \
    --json number,state,mergedAt,headRefName,headRefOid,baseRefName,url 2>/dev/null || true)"
  jq -ce 'select(type == "object")' <<<"$out" 2>/dev/null || return 1
  return 0
}

govern::pr_state() { # <repo> <pr> -> OPEN|MERGED|CLOSED
  local v st
  v="$(govern::pr_view "$1" "$2")" || return 1
  st="$(jq -r "$GOVERN_PR_STATE_JQ" <<<"$v" 2>/dev/null || true)"
  [[ -n "$st" ]] || return 1
  printf '%s\n' "$st"
  return 0
}

govern::pr_head_is() { # <repo> <pr> <sha> -> rc 0 match, 1 mismatch (prints head), 2 unverifiable
  local v head
  [[ -n "${3:-}" ]] || return 2
  v="$(govern::pr_view "$1" "$2")" || return 2
  head="$(jq -r '.headRefOid // ""' <<<"$v" 2>/dev/null || true)"
  [[ -n "$head" ]] || return 2
  [[ "$head" == "$3" ]] && return 0
  printf '%s\n' "$head"
  return 1
}

govern::pr_base_is() { # <repo> <pr> <branch> -> rc 0 match, 1 mismatch (prints base), 2 unverifiable
  local v base
  [[ -n "${3:-}" ]] || return 2
  v="$(govern::pr_view "$1" "$2")" || return 2
  base="$(jq -r '.baseRefName // ""' <<<"$v" 2>/dev/null || true)"
  [[ -n "$base" ]] || return 2
  [[ "$base" == "$3" ]] && return 0
  printf '%s\n' "$base"
  return 1
}

# Every state at once (one query), so a caller filtering for open, merged or any never needs a second
# call shape. state is normalized the same way pr_state normalizes it. rc 1 when gh gave no array.
govern::branch_prs() { # <repo> <branch> -> "number\tstate\turl\tmergedAt\tbase\thead" lines
  local slug out
  command -v gh >/dev/null 2>&1 || return 1
  slug="$(govern::_facts_slug "$1")"
  [[ -n "$slug" && -n "${2:-}" ]] || return 1
  out="$(govern::_facts_gh pr list --repo "$slug" --head "$2" --state all --limit 20 \
    --json number,state,url,mergedAt,baseRefName,headRefName,headRefOid 2>/dev/null || true)"
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$out" || return 1
  jq -r --arg b "$2" '.[] | select((.headRefName // $b) == $b)
    | [ (.number | tostring),
        ('"$GOVERN_PR_STATE_JQ"'),
        (.url // ""), (.mergedAt // ""), (.baseRefName // ""), (.headRefOid // "") ] | @tsv' <<<"$out" 2>/dev/null || true
  return 0
}

# One CI snapshot for a PR. `gh pr checks` buckets come first. A pending bucket is then checked
# against the check runs GitHub holds for the PR's head commit: a run carrying a conclusion and a
# completed_at is finished with that conclusion, whatever status GitHub left beside it (a run can
# stay `in_progress` after it concluded, and its bucket stays pending forever). A failing check whose
# Actions job ran zero steps and left no log never started: GitHub refused it for an account reason
# (billing, a spending limit), which no code change fixes, so when every failing check looks like
# that the snapshot is `refused` rather than `red`. Anything this cannot look up keeps its bucket.
#   green   every check passed          red     a check failed or was cancelled
#   pending a check is still running    refused every failing check was refused before running
#   empty   no checks reported          error   gh returned no parseable checks
govern::ci_state() { # <repo> <pr> -> token
  local slug checks sha runs id nfail nref
  slug="$(govern::_facts_slug "$1")"
  [[ -n "$slug" ]] || { echo error; return 0; }
  checks="$(govern::_facts_gh pr checks "$2" --repo "$slug" --json name,bucket,link 2>/dev/null || true)"
  jq -e 'type == "array"' >/dev/null 2>&1 <<<"$checks" || { echo error; return 0; }
  [[ "$(jq 'length' <<<"$checks")" -gt 0 ]] || { echo empty; return 0; }

  if [[ "$(jq '[.[] | select(.bucket == "pending")] | length' <<<"$checks")" -gt 0 ]]; then
    sha="$(govern::pr_view "$1" "$2" 2>/dev/null | jq -r '.headRefOid // ""' 2>/dev/null || true)"
    if [[ -n "$sha" ]]; then
      runs="$(govern::_facts_gh api "repos/$slug/commits/$sha/check-runs?per_page=100" 2>/dev/null || true)"
      if jq -e '(.check_runs // null) | type == "array"' >/dev/null 2>&1 <<<"$runs"; then
        # The newest run per name decides (a re-run supersedes the run it replaced).
        checks="$(jq -c --argjson runs "$runs" '
          ($runs.check_runs | group_by(.name) | map(max_by(.id)) | map({key: .name, value: .}) | from_entries) as $latest
          | map(if .bucket == "pending" and ($latest[.name] // null) != null
                   and (($latest[.name].conclusion // "") != "") and (($latest[.name].completed_at // "") != "")
                then .bucket = (if ($latest[.name].conclusion as $c | ($c == "success" or $c == "neutral" or $c == "skipped")) then "pass"
                                elif $latest[.name].conclusion == "cancelled" then "cancel" else "fail" end)
                else . end)' <<<"$checks" 2>/dev/null || printf '%s' "$checks")"
      fi
    fi
  fi

  nfail="$(jq '[.[] | select(.bucket == "fail" or .bucket == "cancel")] | length' <<<"$checks")"
  if [[ "$nfail" -gt 0 ]]; then
    nref=0
    while IFS= read -r id; do
      govern::_facts_job_refused "$slug" "$id" && nref=$((nref + 1))
    done < <(jq -r '.[] | select(.bucket == "fail") | (.link // "") | capture("/job/(?<id>[0-9]+)").id // empty' <<<"$checks" 2>/dev/null || true)
    if [[ "$nref" -gt 0 && "$nref" -eq "$nfail" ]]; then echo refused; else echo red; fi
    return 0
  fi
  if [[ "$(jq '[.[] | select(.bucket == "pending")] | length' <<<"$checks")" -gt 0 ]]; then
    echo pending
  else
    echo green
  fi
  return 0
}

# rc 0 when Actions job <id> failed having run zero steps and written no log.
govern::_facts_job_refused() { # <slug> <job-id>
  local job log
  job="$(govern::_facts_gh api "repos/$1/actions/jobs/$2" 2>/dev/null || true)"
  jq -e 'type == "object" and .conclusion == "failure" and ((.steps // []) | length) == 0' >/dev/null 2>&1 <<<"$job" || return 1
  log="$(govern::_facts_gh api "repos/$1/actions/jobs/$2/logs" 2>/dev/null || true)"
  [[ -z "${log//[[:space:]]/}" ]] || return 1
  return 0
}

# Every process whose cwd is inside <path>, as "pid comm" lines. `lsof -d cwd` reports the recorded
# cwd even for an unlinked directory, and lsof reports the PHYSICAL path, so a symlinked worktree
# root is compared both ways. The calling shell itself is never counted.
govern::worktree_busy() { # <path> -> rc 0 busy (lines on stdout), 1 idle
  local root="$1" root_p out
  [[ -n "$root" ]] || return 1
  root_p="$(cd "$root" 2>/dev/null && pwd -P)" || root_p=""
  [[ -n "$root_p" ]] || root_p="$root"
  out="$(lsof -d cwd -Fpn 2>/dev/null | awk -v r="$root" -v rp="$root_p" -v self="$$" '
    /^p/ { pid = substr($0, 2); next }
    /^n/ { d = substr($0, 2)
           if ((d == r || index(d, r "/") == 1 || d == rp || index(d, rp "/") == 1) && pid != self && pid != "")
             print pid }' | sort -u)"
  [[ -n "$out" ]] || return 1
  local pid
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    printf '%s %s\n' "$pid" "$(ps -o comm= -p "$pid" 2>/dev/null | awk '{n = split($1, a, "/"); print a[n]}')"
  done <<<"$out"
  return 0
}

# The registry library, loaded on first use. It refuses to load inside a linked worktree (only the
# main checkout owns the registry), so a lookup from there reads as "no record".
govern::_facts_registry() {
  declare -F wt_registry_ticket_get >/dev/null 2>&1 && return 0
  local lib="$GOVERN_FACTS_WS_ROOT/scripts/worktree/lib/registry.sh"
  if [[ -n "${SHIPLOOP_PLUGIN_ROOT:-}" && ! -f "$GOVERN_FACTS_MECH_DIR/../scripts/lib/workspace.sh" ]]; then
    lib="$GOVERN_FACTS_MECH_DIR/worktree/lib/registry.sh"
  fi
  [[ -f "$lib" ]] || return 1
  # shellcheck source=../../worktree/lib/registry.sh
  source "$lib" 2>/dev/null || return 1
  declare -F wt_registry_ticket_get >/dev/null 2>&1 || return 1
  return 0
}

govern::ticket_record() { # <N> -> compact JSON record; rc 1 none
  [[ "${1:-}" =~ ^[0-9]+$ ]] || return 1
  govern::_facts_registry || return 1
  wt_registry_ticket_get "$1"
}

govern::ticket_worktree() { # <N> -> "name\tpath"; rc 1 when no record or its path is gone
  local rec name path
  rec="$(govern::ticket_record "$1")" || return 1
  name="$(jq -r '.worktree // ""' <<<"$rec" 2>/dev/null || true)"
  path="$(jq -r '.path // ""' <<<"$rec" 2>/dev/null || true)"
  [[ -n "$name" && -n "$path" && -d "$path" ]] || return 1
  printf '%s\t%s\n' "$name" "$path"
  return 0
}

govern::worktree_tickets() { # <worktree-name> -> ticket numbers, one per line
  govern::_facts_registry || return 0
  wt_registry_tickets_for "$1"
  return 0
}

# Resolved = the ticket's heading is absent from the queue at the tip of origin/main (local main for a
# remote-less root) AND that ref's history once carried it. The second half keeps a stale or
# just-filed case honest: a ticket a ref has never seen is unknown there, not resolved.
govern::ticket_resolved() { # <N> -> rc 0 resolved, 1 open, 2 unknown
  local n="$1" root ref rel content
  [[ "$n" =~ ^[0-9]+$ ]] || return 2
  root="$GOVERN_FACTS_WS_ROOT"
  git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || return 2
  if git -C "$root" rev-parse --verify -q origin/main >/dev/null 2>&1; then ref=origin/main
  elif git -C "$root" rev-parse --verify -q main >/dev/null 2>&1; then ref=main
  else return 2
  fi
  rel="queue/tickets.md"
  content="$(git -C "$root" show "$ref:$rel" 2>/dev/null)" || return 2
  govern::ticket_exists "$n" - <<<"$content" && return 1
  [[ -n "$(git -C "$root" log -1 --format=%H -S"$(govern::ticket_heading_pickaxe "$n")" "$ref" -- "$rel" 2>/dev/null)" ]] || return 2
  return 0
}

# The workspace's Claude project dir: the workspace path with every non-alphanumeric as a dash.
govern::spend_project_dir() { # -> path, "" when it does not exist
  local enc proj
  enc="$(printf '%s' "$GOVERN_FACTS_WS_ROOT" | sed 's/[^A-Za-z0-9]/-/g')"
  proj="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$enc"
  [[ -d "$proj" ]] && printf '%s' "$proj"
  return 0
}

govern::_facts_mtime() { # <file> -> epoch seconds, 0 when unreadable
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0
}

# The epoch second ticket <N> was last dispatched at (its record's createdAt); rc 1 when unknown.
govern::ticket_dispatched_at() { # <N>
  local rec at
  rec="$(govern::ticket_record "$1" 2>/dev/null)" || return 1
  at="$(jq -r '.createdAt // "" | try fromdateiso8601 catch ""' <<<"$rec" 2>/dev/null || true)"
  [[ "$at" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$at"
  return 0
}

# What is known about the worker of ticket <N>'s last dispatch, as "<state> <minutes> <worktree>":
#   live      its transcript was written <minutes> ago, at most 45
#   starting  dispatched <minutes> ago, under 10, and no transcript names its packet yet
# rc 1 for anything else: no dispatch record, a report as new as the record (the worker finished,
# whatever it reported), a quiet transcript, or transcripts that cannot be read. A saved report moves
# to reports/<N>.<epoch>.json once its outcome is on the ledger, so both names count.
# A worker's transcript is found by its first user message, which names the packet's path: a group's
# members share one packet, so each of them reads as live.
govern::_ticket_worker_state() { # <N>
  local n="$1" rec name path at now f m proj list first
  rec="$(govern::ticket_record "$n" 2>/dev/null)" || return 1
  at="$(govern::ticket_dispatched_at "$n")" || return 1
  name="$(jq -r '.worktree // ""' <<<"$rec" 2>/dev/null || true)"
  path="$(jq -r '.path // ""' <<<"$rec" 2>/dev/null || true)"
  [[ -n "$name" && -n "$path" ]] || return 1
  for f in "$GOVERN_FACTS_WS_ROOT/governor/reports/$n.json" "$GOVERN_FACTS_WS_ROOT/governor/reports/$n".[0-9]*.json; do
    [[ -f "$f" ]] || continue
    [[ "$(govern::_facts_mtime "$f")" -ge "$at" ]] && return 1
  done
  proj="$(govern::spend_project_dir)"
  [[ -n "$proj" ]] || return 1
  now="$(date +%s)"
  list="$(find "$proj" -mindepth 3 -maxdepth 3 -type f -path '*/subagents/agent-*.jsonl' -mmin -46 2>/dev/null \
    | while IFS= read -r f; do printf '%s\t%s\n' "$(govern::_facts_mtime "$f")" "$f"; done | sort -rn || true)"
  while IFS=$'\t' read -r m f; do
    [[ -n "$f" && "$m" -ge "$at" && $((now - m)) -le 2700 ]] || continue
    first="$(LC_ALL=C grep -a -m 3 '"type":"user"' "$f" 2>/dev/null | jq -Rrn '
      first(inputs | fromjson? | objects | select(.type == "user") | .message.content
            | if type == "string" then . else ([ .[]? | objects | select(.type == "text") | .text ] | join("\n")) end
            | select(length > 0))' 2>/dev/null || true)"
    [[ "$first" == *"$path/.dispatch-packet.md"* ]] || continue
    m=$(( (now - m) / 60 ))
    [[ "$m" -ge 0 ]] || m=0
    printf 'live %s %s\n' "$m" "$name"
    return 0
  done <<<"$list"
  if [[ $((now - at)) -lt 600 ]]; then
    printf 'starting %s %s\n' "$(( (now - at) / 60 ))" "$name"
    return 0
  fi
  return 1
}

govern::ticket_worker_live() { # <N> -> "<minutes> <worktree>", rc 0 live, 1 not
  local st
  st="$(govern::_ticket_worker_state "$1")" || return 1
  [[ "$st" == "live "* ]] || return 1
  printf '%s\n' "${st#live }"
  return 0
}

# Open PRs for ticket $1 when its report names none: one branch query per configured repo, on the
# head branch ship.sh pushes for the ticket that names the worktree (the dispatch record's primary,
# so a group member finds the group's PR). Prints "repo<TAB>number<TAB>url" lines. Needs common.sh
# (the repo order and the branch scheme); without it there is nothing to ask about.
govern::record_open_prs() { # <N>
  local n="$1" primary rec repo num state url _m _b
  declare -F govern::ticket_branch >/dev/null 2>&1 && declare -F govern::_repos_merge_first >/dev/null 2>&1 || return 0
  rec="$(govern::ticket_record "$n" 2>/dev/null || true)"
  primary="$(jq -r '.primary // empty' <<<"${rec:-null}" 2>/dev/null || true)"
  [[ "$primary" =~ ^[0-9]+$ ]] || primary="$n"
  while IFS= read -r repo; do
    [[ -n "$repo" ]] || continue
    while IFS=$'\t' read -r num state url _m _b; do
      [[ -n "$num" && "$state" == "OPEN" ]] || continue
      printf '%s\t%s\t%s\n' "$repo" "$num" "$url"
    done < <(govern::branch_prs "$repo" "$(govern::ticket_branch "$primary" "$repo")" 2>/dev/null || true)
  done < <(govern::_repos_merge_first)
  return 0
}

govern::record_pr_landed() { # <dir> <repo> <N> [commit, default HEAD] -> rc 0 landed
  local dir="$1" repo="$2" n="$3" rec head num
  rec="$(govern::ticket_record "$n")" || return 1
  head="$(git -C "$dir" rev-parse -q --verify "${4:-HEAD}^{commit}" 2>/dev/null || true)"
  [[ -n "$head" ]] || return 1
  while IFS= read -r num; do
    [[ -n "$num" ]] || continue
    [[ "$(govern::pr_state "$repo" "$num" 2>/dev/null || true)" == "MERGED" ]] || continue
    govern::pr_head_is "$repo" "$num" "$head" >/dev/null 2>&1 && return 0
  done < <(jq -r --arg r "$repo" '(.prs // [])[] | select(.repo == $r) | .number' <<<"$rec" 2>/dev/null || true)
  return 1
}

# Removing a worktree also deletes the local branch named after it, and that branch can hold commits
# the worktree's own HEAD does not (the checkout moved to another branch, or its folder is gone). A
# commit is safe when a remote-tracking ref or local main holds it, or when the ticket's PR merged
# carrying the branch tip. What <checkout>'s HEAD reaches is left out: the caller judges HEAD itself.
govern::worktree_branch_unsaved() { # <repo-dir> <repo> <name> [checkout] -> rc 0 (count) | 1
  local src="$1" repo="$2" name="$3" checkout="${4:-}" tip head n t
  local -a keep
  [[ -e "$src/.git" ]] || return 1
  tip="$(git -C "$src" rev-parse -q --verify "refs/heads/$name" 2>/dev/null || true)"
  [[ -n "$tip" ]] || return 1
  keep=(--remotes)
  if [[ "$name" != main ]] && git -C "$src" rev-parse -q --verify refs/heads/main >/dev/null 2>&1; then
    keep+=(refs/heads/main)
  elif [[ -z "$(git -C "$src" for-each-ref --count=1 refs/remotes 2>/dev/null)" ]]; then
    # No remote and no main: the branch the main checkout sits on is the only base there is.
    keep+=(HEAD)
  fi
  if [[ -n "$checkout" && -e "$checkout/.git" ]]; then
    head="$(git -C "$checkout" rev-parse -q --verify HEAD 2>/dev/null || true)"
    [[ -z "$head" ]] || keep+=("$head")
  fi
  n="$(git -C "$src" rev-list --count "$tip" --not "${keep[@]}" 2>/dev/null || true)"
  [[ "$n" != 0 ]] || return 1
  for t in $(govern::worktree_tickets "$name" 2>/dev/null || true); do
    if govern::record_pr_landed "$src" "$repo" "$t" "$tip"; then return 1; fi
  done
  printf '%s\n' "${n:-?}"
  return 0
}
