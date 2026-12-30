#!/usr/bin/env bash
# Poll a PR's CI. Usage: await-ci.sh <repo> <pr-number>
# Prints ONE outcome token; the exit code encodes whether the CI state is VERIFIED:
#   green   (exit 0) — every check passed.
#   red     (exit 0) — at least one check failing/cancelled.
#   refused (exit 0): every failing check is an Actions job GitHub refused before it ran (zero
#                      steps, no log: billing, a spending limit). An account problem, not a code
#                      failure; the caller parks naming it instead of reading it as red.
#   pending (exit 0): checks still running after GOVERN_CI_MAX_TRIES polls. A check whose bucket
#                      says pending while its check run carries a conclusion and a completed_at
#                      counts as finished with that conclusion (govern::ci_state).
#   none    (exit 0) — VERIFIED checkless: `gh pr checks` was empty for
#                      GOVERN_CI_NONE_CONSEC consecutive polls AND a SECOND independent
#                      signal (`gh pr view --json statusCheckRollup`) also came back
#                      empty with gh exiting cleanly. Only then is a checkless PR
#                      auto-mergeable (some workspaces deploy post-merge, so a repo
#                      with genuinely no PR-level checks is still a valid mergeable state).
#   error   (exit 3) — CI state UNVERIFIABLE. `gh` failed to return parseable JSON
#                      (network / auth / rate-limit / GitHub 5xx) for GOVERN_CI_ERR_MAX
#                      consecutive polls, OR the none-verification call itself failed.
#                      FAIL-CLOSED: a gh error is NOT conflated with "no checks" — the
#                      caller must PARK (never merge) on 'error' (root cause of a past
#                      fail-open bug: `… 2>/dev/null || echo '[]'` made a broken gh
#                      look identical to a checkless repo and auto-merged un-tested PRs).
# Tunables: GOVERN_CI_MAX_TRIES (60), GOVERN_CI_INTERVAL secs (30),
#           GOVERN_CI_NONE_GRACE secs (6) slept between consecutive-empty polls,
#           GOVERN_CI_NONE_CONSEC (2) consecutive empties before we VERIFY 'none',
#           GOVERN_CI_ERR_MAX (3) consecutive gh errors before we conclude 'error'.
# Repo-level marker: a VERIFIED 'none' is recorded at GOVERNOR_DIR/.ci-checkless/<owner_repo> (date,
#           head sha, PR). A later PR on that repo does not poll: one fresh read in which both signals
#           are empty re-concludes 'none'. Any check that appears clears the marker, and an error
#           read proves nothing, so it polls as usual.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/lib/common.sh"
govern::require gh; govern::require jq

REPO="${1:?repo required}"; PR="${2:?pr number required}"
SLUG="$(govern::repo_slug "$REPO")"
MAX="${GOVERN_CI_MAX_TRIES:-60}"; INTERVAL="${GOVERN_CI_INTERVAL:-30}"
NONE_GRACE="${GOVERN_CI_NONE_GRACE:-6}"     # secs between empty polls (so checks can register)
NONE_CONSEC="${GOVERN_CI_NONE_CONSEC:-2}"   # consecutive empties required before verifying 'none'
ERR_MAX="${GOVERN_CI_ERR_MAX:-3}"           # consecutive gh errors before concluding 'error'
EXIT_ERROR=3

# Second, independent confirmation that a PR is TRULY checkless. Prints:
#   empty  — statusCheckRollup came back empty with gh clean → verified no checks.
#   checks — rollup is NON-empty (checks exist but `pr checks` hasn't registered their
#            buckets yet: fresh-PR registration lag) → keep polling, do NOT conclude 'none'.
#   error  — gh failed to return parseable JSON → state unverifiable.
verify_checkless() {
  local out len
  set +e; out="$(gh pr view "$PR" --repo "$SLUG" --json statusCheckRollup 2>/dev/null)"; set -e
  jq -e 'type=="object"' >/dev/null 2>&1 <<<"$out" || { echo error; return; }
  len="$(jq '(.statusCheckRollup // []) | length' <<<"$out" 2>/dev/null || echo -1)"
  if [[ "$len" == "0" ]]; then echo empty; else echo checks; fi
}

# One snapshot per poll comes from govern::ci_state (lib/facts.sh), the single owner of the CI
# fact. Its 'error' (gh returned no parseable checks) gets one more look here: some gh versions
# (e.g. 2.65) exit non-zero with EMPTY stdout for a genuinely CHECKLESS PR, which is not a real gh
# failure, so a clean empty statusCheckRollup turns it into 'empty' and the none-path verifies it.
# A non-empty or unparseable rollup stays an error (fail closed: a true gh outage fails this too).
read_snapshot() {
  local s
  s="$(govern::ci_state "$REPO" "$PR")"
  if [[ "$s" == "error" && "$(verify_checkless)" == "empty" ]]; then s="empty"; fi
  printf '%s' "$s"
}

# The marker directory ignores itself: it is per-machine state inside a tracked governor folder.
MARKER_DIR="$GOVERNOR_DIR/.ci-checkless"
MARKER="$MARKER_DIR/$(printf '%s' "$SLUG" | tr '/' '_')"

clear_marker() {
  [[ -f "$MARKER" ]] || return 0
  rm -f "$MARKER"
  govern::log "await-ci: checks now exist on $SLUG, cleared its no-CI marker"
  return 0
}

mark_checkless() {
  local sha
  sha="$(govern::pr_view "$REPO" "$PR" 2>/dev/null | jq -r '.headRefOid // ""' 2>/dev/null || true)"
  mkdir -p "$MARKER_DIR" 2>/dev/null || return 0
  [[ -f "$MARKER_DIR/.gitignore" ]] || printf '*\n' >"$MARKER_DIR/.gitignore" 2>/dev/null || true
  printf '%s %s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "${sha:-unknown}" "$PR" >"$MARKER" 2>/dev/null || true
  return 0
}

if [[ -f "$MARKER" ]]; then
  case "$(read_snapshot)" in
    empty)
      case "$(verify_checkless)" in
        empty)
          govern::log "await-ci: $SLUG is marked as having no CI and $REPO#$PR reads empty: none"
          echo "none"; exit 0 ;;
        checks) clear_marker ;;
      esac ;;
    error) : ;;
    *) clear_marker ;;
  esac
fi

tries=0; none_seen=0; err_seen=0
while :; do
  snap="$(read_snapshot)"
  if [[ "$snap" == "error" ]]; then
    # gh could not return parseable JSON → genuine error, NOT "no checks". Fail closed.
    err_seen=$((err_seen+1)); none_seen=0
    if [[ "$err_seen" -ge "$ERR_MAX" ]]; then
      govern::log "await-ci: gh pr checks failed to return JSON ${err_seen}× on $REPO#$PR — CI state UNVERIFIABLE (error)"
      echo "error"; exit "$EXIT_ERROR"
    fi
    sleep "$NONE_GRACE"; continue
  fi
  err_seen=0

  if [[ "$snap" == "empty" ]]; then
    none_seen=$((none_seen+1))
    if [[ "$none_seen" -ge "$NONE_CONSEC" ]]; then
      # An empty `gh pr checks` alone is NOT sufficient to auto-merge. Confirm with a
      # second independent signal before concluding the repo is genuinely checkless.
      case "$(verify_checkless)" in
        empty) mark_checkless; echo "none"; exit 0 ;;
        checks)
          clear_marker
          # rollup HAS checks `pr checks` hasn't registered yet (fresh-PR lag) → treat as pending.
          none_seen=0; tries=$((tries+1))
          if [[ "$tries" -ge "$MAX" ]]; then echo "pending"; exit 0; fi
          govern::log "CI check-registration lag on $REPO#$PR (rollup non-empty, buckets empty) — sleeping ${INTERVAL}s (try $tries/$MAX)"
          sleep "$INTERVAL"; continue ;;
        *)
          govern::log "await-ci: none-verification (statusCheckRollup) failed on $REPO#$PR — CI state UNVERIFIABLE (error)"
          echo "error"; exit "$EXIT_ERROR" ;;
      esac
    fi
    sleep "$NONE_GRACE"; continue
  fi
  none_seen=0
  clear_marker
  case "$snap" in
    red|refused|green) echo "$snap"; exit 0 ;;
  esac

  tries=$((tries+1))
  if [[ "$tries" -ge "$MAX" ]]; then echo "pending"; exit 0; fi
  govern::log "CI pending on $REPO#$PR: sleeping ${INTERVAL}s (try $tries/$MAX)"
  sleep "$INTERVAL"
done
