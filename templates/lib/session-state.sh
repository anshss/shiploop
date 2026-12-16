#!/usr/bin/env bash
# Per-session hook state. SOURCE this file (after lib/workspace.sh). Do NOT execute.

# session_state_dir <session_id> — print (and create) one session's private state
# directory: "$TMPDIR/shiploop-<safe_id>/". Every per-session hook marker lives
# INSIDE it (no more loose $TMPDIR/metarepo-* files accumulating forever), and the
# SessionEnd hook (worktree/session-end-cleanup.sh) removes the whole directory for
# its own session id. The id is sanitized to a safe filename component; callers that
# already hold a sanitized id (safe_id) pass it straight through.
session_state_dir() { # <session_id> -> dir
  local sid safe d
  sid="${1:-nosession}"
  safe="$(printf '%s' "$sid" | tr -c 'A-Za-z0-9._-' '_')"
  [ -n "$safe" ] || safe="nosession"
  d="${TMPDIR:-/tmp}/shiploop-$safe"
  mkdir -p "$d" 2>/dev/null || d="${TMPDIR:-/tmp}"
  printf '%s\n' "$d"
}
