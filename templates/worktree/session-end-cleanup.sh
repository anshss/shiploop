#!/usr/bin/env bash
# SessionEnd hook: run the project-specific session-cleanup hook (e.g. close
# billable test deploys) AND tear down this session's local dev stack so
# processes don't accumulate across sessions.
#
# Walk up from CWD to find a worktree.env and act on THAT worktree's ports,
# not the main checkout's. Falls back to the main checkout (slot-0 ports) when
# no worktree.env is found upward.
#
# Why kill, not just clean: the old approach only closed deploys and left dev
# processes running, so orchestrators / servers piled up across sessions — and
# a prod-pointed process left alive is a latent reconciler/billing hazard.
# The rule is: work done → stack down. A `/clear` or a resume is not work done: the
# same terminal goes on, so for those two reasons only the per-session state goes.
set -uo pipefail

# ── Per-session state teardown ────────────────────────────────────────────────
# Every hook writes its per-session markers inside one directory per session,
# "$TMPDIR/shiploop-<safe_session_id>/" (lib/session-state.sh). Once the session is
# ending, that state is dead weight: remove the whole directory so per-session
# markers stop accumulating in TMPDIR forever. Best-effort and first — the rest of
# this hook (port kills) must run regardless of what this finds.
# Bounded single-line read (bash `read -t`), never `cat`: a SessionEnd invocation whose stdin
# never closes (a test harness, a relay) must not hold the hook open until its timeout — Claude
# Code writes the payload as one JSON line, which is all this hook needs.
se_payload=""
if [ ! -t 0 ]; then
  IFS= read -r -t 2 se_payload 2>/dev/null || true
fi
se_session_id="$(printf '%s' "$se_payload" | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p')"
if [ -n "$se_session_id" ]; then
  se_safe="$(printf '%s' "$se_session_id" | tr -c 'A-Za-z0-9._-' '_')"
  [ -n "$se_safe" ] || se_safe="nosession"
  rm -rf "${TMPDIR:-/tmp}/shiploop-$se_safe" 2>/dev/null || true
fi
se_reason="$(printf '%s' "$se_payload" | sed -n 's/.*"reason"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p')"
case "$se_reason" in clear|resume) exit 0 ;; esac

# MECH: the tree this script sits in (scripts/ in a workspace copy, templates/ when the plugin
# serves it); its sibling mechanism files live there. ROOT: the workspace, which is MECH's parent
# for a workspace copy and GOVERN_WS_ROOT when the runner (lib/hub-resolve.sh) serves it, which it
# marks by exporting SHIPLOOP_PLUGIN_ROOT.
MECH="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$MECH/.." && pwd)"
[ -f "$ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ROOT="${GOVERN_WS_ROOT:-$ROOT}"
# shellcheck source=../lib/workspace.sh
if [ -f "$MECH/lib/workspace-lib.sh" ]; then source "$MECH/lib/workspace-lib.sh" "$ROOT"; else source "$ROOT/scripts/lib/workspace.sh"; fi

# Kill the process LISTENING on $port when THIS checkout owns it (cwd under $2), never a client
# connected to it (a browser, a test run, a psql) and never a parallel session's. Killing whoever holds the port would SIGKILL a
# neighbor's stack mid-run on a slot collision — or via the slot-0 base-port
# fallback below. A process from another checkout is left alone; this is a cleanup
# hook, so we silently skip rather than erroring.
kill_port() {
  local port="$1" owner_root="$2" pids pid pcwd
  [ -n "$port" ] || return 0
  pids=$(lsof -tiTCP:"$port" -sTCP:LISTEN 2>/dev/null) || true
  for pid in $pids; do
    pcwd=$(lsof -a -d cwd -p "$pid" -Fn 2>/dev/null | sed -n 's/^n//p' | sed -n '1p')
    case "$pcwd" in
      "$owner_root"|"$owner_root"/*) kill -9 "$pid" 2>/dev/null || true ;;
      *) : ;;  # another checkout's process — never ours to kill
    esac
  done
}

# other_session_open <checkout>: rc 0 when another live Claude session has the checkout open, or when
# that cannot be told; rc 1 only when this session is certainly the last one there. Read from the
# processes themselves: the first ancestor of this hook named `claude` is the session that is
# ending, and any other `claude` whose folder is the checkout or inside it is a live one. No such
# ancestor, or a folder that cannot be read, counts as open: a server left running costs less than
# another session's server killed.
other_session_open() {
  local root="$1" phys table me="" pid="$$" next name hops=0 p pcwd
  phys="$(cd "$root" 2>/dev/null && pwd -P)" || return 0
  table="$(ps -axo pid=,ppid=,comm= 2>/dev/null)" || return 0
  # "<ppid> <program name>" of one pid; comm is a path on some systems and may hold spaces.
  proc_row() { awk -v p="$1" '$1 == p { pp = $2; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, ""); sub(/.*\//, ""); print pp, $0; exit }' <<< "$table"; }
  while [ "$hops" -lt 64 ]; do
    next="$(proc_row "$pid")"
    [ -n "$next" ] || return 0
    name="${next#* }"
    if [ "$name" = "claude" ]; then me="$pid"; break; fi
    pid="${next%% *}"; hops=$((hops + 1))
  done
  [ -n "$me" ] || return 0
  for p in $(awk -v me="$me" '$1 != me { p = $1; sub(/^[ \t]*[0-9]+[ \t]+[0-9]+[ \t]+/, ""); sub(/.*\//, ""); if ($0 == "claude") print p }' <<< "$table"); do
    pcwd="$(lsof -a -d cwd -p "$p" -Fn 2>/dev/null | sed -n 's/^n//p' | sed -n '1p')"
    case "$pcwd" in
      *"(readlink:"*) return 0 ;;   # Linux lsof names the folder it was not allowed to read
      "$root"|"$root"/*|"$phys"|"$phys"/*) return 0 ;;
      /*) : ;;
      *) return 0 ;;
    esac
  done
  return 1
}

dir="$PWD"
while [ "$dir" != "/" ]; do
  if [ -f "$dir/worktree.env" ]; then
    cd "$dir"
    # shellcheck disable=SC1091
    source "$dir/worktree.env"

    # Order matters: kill LOCAL stack ports FIRST (fast, local), THEN run the project-specific
    # session-cleanup hook (which typically does network work — closing billable test deploys,
    # sweeping remote orchestrators). This hook runs under a bounded SessionEnd budget (~90s on
    # Claude Code); if the slow network phase ran first and exhausted it, a prod-pointed local
    # orchestrator would never be killed — the exact zombie/billing leak this hook exists to
    # prevent. Kill every port this worktree's slot owns (derived generically from REPO_PORTS
    # + WORKTREE_SLOT set in worktree.env).
    for repo in ${REPOS[@]+"${REPOS[@]}"}; do
      # Use the WORKTREE_<UPPER>_PORT vars written by new.sh if present;
      # fall back to computing from REPO_PORTS so the hook works even if
      # worktree.env predates the per-repo export format.
      upper=$(echo "$repo" | tr '[:lower:]-' '[:upper:]_')
      var="WORKTREE_${upper}_PORT"
      port="${!var:-}"
      if [ -z "$port" ]; then
        port=$(wsp_repo_port "$repo" "${WORKTREE_SLOT:-0}")
      fi
      kill_port "$port" "$dir"   # only if cwd under this worktree
    done

    # Now the (possibly slow) project-specific session cleanup — best-effort; never blocks teardown.
    if [ -x "$ROOT/scripts/lib/session-cleanup.sh" ]; then
      bash "$ROOT/scripts/lib/session-cleanup.sh" || true
    fi
    exit 0
  fi
  dir="$(dirname "$dir")"
done

# Main checkout (no worktree.env found). Same ordering as the worktree path above: local port
# kills FIRST, network-touching session-cleanup AFTER, so the slow network phase can't eat the
# hook budget before the local orchestrator/dev-servers are killed. Sessions share this checkout and
# its ports, so the stack goes down only with the last of them.
if ! other_session_open "$ROOT"; then
  for repo in ${REPOS[@]+"${REPOS[@]}"}; do
    port=$(wsp_repo_port "$repo" 0)
    kill_port "$port" "$ROOT"   # only if cwd under the main checkout
  done
fi
if [ -x "$ROOT/scripts/lib/session-cleanup.sh" ]; then
  bash "$ROOT/scripts/lib/session-cleanup.sh" || true
fi
exit 0
