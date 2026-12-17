#!/usr/bin/env bash
# why-failed.sh: print why a CI run failed, the cause and not just the state. Starter pack
# `why-failed` (SHIPLOOP_PACK_WHY_FAILED); npm runs it as `npm run why-failed -- ...`.
#
# A red check says THAT something failed. Reading the cause means opening the run, finding the failed
# job and step, scrolling its log to the FIRST error (the last lines are usually the runner giving
# up, not the failure), and matching it to what the commit changed. Done by hand, a session tends to
# stop at the state it already has in hand and guess the cause from that. This makes the one-command
# path the complete one: the failed jobs and steps, the first error block with its context, and the
# commit and the files it changed.
#
# Usage:
#   why-failed.sh [<repo>] [--run <id> | --pr <N> | --branch <name>] [--lines <N>]
#     <repo>      a repo of this workspace (default: the only one)
#     --run       a workflow run id
#     --pr        the newest failed run on that PR's head branch
#     --branch    the newest failed run on that branch (default: the local checkout's branch, else main)
#     --lines     bound on the error excerpt (default 60)
#
# Needs `gh` (authenticated) and jq. WHY_FAILED_GH overrides the gh binary (tests).
# Exit 0 = printed a cause; 1 = no failed run, or no log to read; 2 = usage or setup error.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="${GOVERN_WS_ROOT:-$PWD}"
# shellcheck source=/dev/null
if [ -f "$DIR/../../lib/workspace-lib.sh" ] && [ -f "$WS/scripts/lib/workspace.sh" ]; then
  source "$DIR/../../lib/workspace-lib.sh" "$WS"
fi
set +e

GH="${WHY_FAILED_GH:-gh}"
die() { printf 'why-failed: %s\n' "$*" >&2; exit 2; }
command -v "$GH" >/dev/null 2>&1 || die "needs gh (https://cli.github.com), authenticated"
command -v jq >/dev/null 2>&1 || die "needs jq"

REPO=""; RUN=""; PR=""; BRANCH=""; LINES=60
while [ "$#" -gt 0 ]; do
  case "$1" in
    --run)    RUN="${2:-}"; shift 2 ;;
    --pr)     PR="${2:-}"; shift 2 ;;
    --branch) BRANCH="${2:-}"; shift 2 ;;
    --lines)  LINES="${2:-60}"; shift 2 ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown flag: $1" ;;
    *)  REPO="$1"; shift ;;
  esac
done
case "$LINES" in (''|*[!0-9]*) LINES=60 ;; esac

if [ -z "$REPO" ]; then
  if [ "${#REPOS[@]}" -eq 1 ] 2>/dev/null; then
    REPO="${REPOS[0]}"
  else
    die "name the repo: one of ${REPOS[*]:-<none configured>}"
  fi
fi
if declare -F wsp_repo_slug >/dev/null 2>&1; then SLUG="$(wsp_repo_slug "$REPO")"; else SLUG="$REPO"; fi
if declare -F wsp_repo_localdir >/dev/null 2>&1; then LOCAL="$(wsp_repo_localdir "$REPO")"; else LOCAL="$WS/$REPO"; fi

if [ -z "$RUN" ]; then
  if [ -n "$PR" ]; then
    BRANCH="$("$GH" pr view "$PR" --repo "$SLUG" --json headRefName -q .headRefName 2>/dev/null)"
    [ -n "$BRANCH" ] || die "could not read PR #$PR on $SLUG"
  fi
  if [ -z "$BRANCH" ]; then
    BRANCH="$(git -C "$LOCAL" rev-parse --abbrev-ref HEAD 2>/dev/null)"
    case "$BRANCH" in ''|HEAD) BRANCH=main ;; esac
  fi
  RUN="$("$GH" run list --repo "$SLUG" --branch "$BRANCH" --status failure --limit 1 --json databaseId -q '.[0].databaseId' 2>/dev/null)"
  if [ -z "$RUN" ] || [ "$RUN" = "null" ]; then
    echo "why-failed: no failed run on $SLUG branch $BRANCH"
    exit 1
  fi
fi

meta="$("$GH" run view "$RUN" --repo "$SLUG" --json displayTitle,headSha,headBranch,url,conclusion,jobs 2>/dev/null)"
[ -n "$meta" ] || { echo "why-failed: could not read run $RUN on $SLUG"; exit 1; }
sha="$(jq -r '.headSha // ""' <<<"$meta")"
printf 'why-failed: %s run %s (%s, %s)\n  %s\n' "$SLUG" "$RUN" "$(jq -r '.headBranch // "?"' <<<"$meta")" \
  "$(jq -r '.conclusion // "?"' <<<"$meta")" "$(jq -r '.url // ""' <<<"$meta")"
subject="$(git -C "$LOCAL" log -1 --format='%h %s (%an)' "$sha" 2>/dev/null)"
printf '  commit  %s\n' "${subject:-${sha:0:12} $(jq -r '.displayTitle // ""' <<<"$meta")}"
jq -r '.jobs[]? | select(.conclusion == "failure") as $j
       | ($j.steps // [] | map(select(.conclusion == "failure") | .name) | join(", ")) as $s
       | "  failed  \($j.name)\(if $s != "" then " / " + $s else "" end)"' <<<"$meta"

log="$("$GH" run view "$RUN" --repo "$SLUG" --log-failed 2>/dev/null)"
if [ -z "$log" ]; then
  echo "why-failed: run $RUN has no failed-step log to read (still running, cancelled, or expired)"
  exit 1
fi
# The FIRST error line, then its context: what came before it explains it, the tail is the runner
# giving up. gh prefixes each line with "<job>\t<step>\t"; the prefix is dropped for reading.
body="$(printf '%s\n' "$log" | awk -F'\t' '{ $1 = ""; $2 = ""; sub(/^[[:space:]]+/, ""); print }')"
first="$(printf '%s\n' "$body" | grep -n -m1 -E '(^|[^[:alnum:]])(error|Error|ERROR|FAIL|FAILED|failed|Exception|panic|Traceback|not ok|AssertionError|✗)([^[:alnum:]]|$)' | cut -d: -f1)"
total="$(printf '%s\n' "$body" | wc -l | tr -d ' ')"
if [ -n "$first" ]; then
  from=$(( first > 5 ? first - 5 : 1 ))
  echo
  echo "first error (line $first of $total in the failed steps' log):"
  printf '%s\n' "$body" | sed -n "${from},$(( from + LINES - 1 ))p" | sed 's/^/  /'
else
  echo
  echo "no error marker found; the last $LINES lines of the failed steps' log:"
  printf '%s\n' "$body" | tail -n "$LINES" | sed 's/^/  /'
fi

if [ -n "$sha" ] && git -C "$LOCAL" cat-file -e "$sha" 2>/dev/null; then
  echo
  echo "changed in that commit:"
  git -C "$LOCAL" show --stat --format= "$sha" 2>/dev/null | tail -n 15 | sed 's/^/  /'
fi
exit 0
