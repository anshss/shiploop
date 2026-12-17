#!/usr/bin/env bash
# deploy-drift.sh: is what runs in production the commit on main? Starter pack `deploy-drift`
# (SHIPLOOP_PACK_DEPLOY_DRIFT); npm runs it as `npm run deploy-drift`.
#
# A merge that never deployed (the deploy job failed, never fired, or an older build landed last)
# leaves production behind main with no signal: every check on the PR is green and users still run
# the old code. This asks each deployed service which commit it runs and compares that with
# origin/main of its repo.
#
# Config: scripts/deploy-drift.conf, one service per line:
#   <repo> <command that prints the deployed commit sha>
# The command is the workspace's own (a /version endpoint, a container image tag, a platform CLI);
# the first 7 to 40 character hex word it prints is taken as the deployed commit. Lines starting
# with # are comments. The pack installs an example with every line commented.
#
# Usage:  deploy-drift.sh [--quiet] [--only <repo>]
#   --quiet   print only when something drifted, and always exit 0 (fit for a session-start hook)
# Exit: 0 = every configured service runs origin/main (or nothing is configured); 1 = drift or a
# service whose commit could not be read; 2 = usage error.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WS="${GOVERN_WS_ROOT:-$PWD}"
# shellcheck source=/dev/null
if [ -f "$DIR/../../lib/workspace-lib.sh" ] && [ -f "$WS/scripts/lib/workspace.sh" ]; then
  source "$DIR/../../lib/workspace-lib.sh" "$WS"
fi
set +e

QUIET=0; ONLY=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --quiet) QUIET=1; shift ;;
    --only)  ONLY="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'deploy-drift: unknown arg: %s\n' "$1" >&2; exit 2 ;;
  esac
done

CONF="${DEPLOY_DRIFT_CONF:-$WS/scripts/deploy-drift.conf}"
TIMEOUT_S="${DEPLOY_DRIFT_TIMEOUT_S:-20}"
case "$TIMEOUT_S" in (''|*[!0-9]*) TIMEOUT_S=20 ;; esac

out=""; drift=0; checked=0
say() { out="$out$1"$'\n'; }

# run_bounded <seconds> <command>: the command's stdout, killed after <seconds>.
run_bounded() {
  local t="$1" cmd="$2" tmp pid waited=0
  tmp="$(mktemp)"
  ( cd "$WS" && bash -c "$cmd" ) > "$tmp" 2>/dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    [ "$waited" -ge "$t" ] && { kill "$pid" 2>/dev/null; break; }
    sleep 1; waited=$((waited + 1))
  done
  wait "$pid" 2>/dev/null
  cat "$tmp"; rm -f "$tmp"
}

if [ -f "$CONF" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|\#*) continue ;; esac
    repo="${line%%[[:space:]]*}"; cmd="${line#"$repo"}"; cmd="${cmd#"${cmd%%[![:space:]]*}"}"
    [ -n "$repo" ] && [ -n "$cmd" ] || continue
    [ -z "$ONLY" ] || [ "$ONLY" = "$repo" ] || continue
    checked=$((checked + 1))
    if declare -F wsp_repo_localdir >/dev/null 2>&1; then dir="$(wsp_repo_localdir "$repo")"; else dir="$WS/$repo"; fi
    deployed="$(run_bounded "$TIMEOUT_S" "$cmd" | tr -c '0-9A-Za-z' '\n' | grep -xE '[0-9a-f]{7,40}' | sed -n '1p')"
    git -C "$dir" fetch origin main --quiet 2>/dev/null
    main="$(git -C "$dir" rev-parse --verify -q origin/main 2>/dev/null || git -C "$dir" rev-parse --verify -q main 2>/dev/null)"
    if [ -z "$deployed" ]; then
      say "  ✗ $repo: could not read the deployed commit (the command printed no commit sha): $cmd"
      drift=1; continue
    fi
    if [ -z "$main" ]; then
      say "  ✗ $repo: no origin/main to compare with in $dir"
      drift=1; continue
    fi
    case "$main" in "$deployed"*)
      say "  ✓ $repo: production runs origin/main (${main:0:12})"
      continue ;;
    esac
    full="$(git -C "$dir" rev-parse --verify -q "$deployed^{commit}" 2>/dev/null)"
    if [ -n "$full" ] && git -C "$dir" merge-base --is-ancestor "$full" "$main" 2>/dev/null; then
      behind="$(git -C "$dir" rev-list --count "$full..$main" 2>/dev/null)"
      say "  ✗ $repo: production runs ${full:0:12}, $behind commit(s) behind origin/main (${main:0:12})"
      out="$out$(git -C "$dir" log --format='      %h %s' "$full..$main" 2>/dev/null | sed -n '1,5p')"$'\n'
    elif [ -n "$full" ]; then
      say "  ✗ $repo: production runs ${full:0:12}, which is not on origin/main (${main:0:12}): a branch build or a rollback"
    else
      say "  ✗ $repo: production runs ${deployed}, a commit this checkout does not have (fetch, or a build from elsewhere)"
    fi
    drift=1
  done < "$CONF"
fi

if [ "$checked" -eq 0 ]; then
  [ "$QUIET" -eq 1 ] && exit 0
  echo "deploy-drift: no service configured in ${CONF#"$WS"/} (one line per service: <repo> <command printing the deployed commit>)"
  exit 0
fi
if [ "$QUIET" -eq 1 ]; then
  [ "$drift" -eq 1 ] && printf 'deploy-drift: production is not on main\n%s' "$out"
  exit 0
fi
printf 'deploy-drift: %s service(s)\n%s' "$checked" "$out"
exit "$drift"
