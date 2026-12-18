#!/usr/bin/env bash
# Per-session hook state. SOURCE this file (after lib/workspace.sh). Do NOT execute. Pure functions:
# it sets no shell option, so a hook of any shape (a Stop guard included) can source it.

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

# govern::hook_payload_once: read a hook's JSON payload from stdin, once, and export the fields Stop
# guards branch on: session_id, transcript_path, stop_hook_active ("true" or "false"), and
# hook_payload, the whole payload, for any other field. jq when present, else a plain text match.
# An empty or unreadable payload leaves them empty, stop_hook_active "false".
govern::hook_payload_once() {
  local f
  hook_payload="$(cat 2>/dev/null || true)"
  session_id=""; transcript_path=""; stop_hook_active="false"
  if [ -n "$hook_payload" ]; then
    if command -v jq >/dev/null 2>&1; then
      IFS=$'\x1f' read -r session_id transcript_path stop_hook_active < <(jq -r \
        '[(.session_id // "" | tostring), (.transcript_path // "" | tostring),
          (if .stop_hook_active == true then "true" else "false" end)] | join("\u001f")' \
        <<< "$hook_payload" 2>/dev/null || true) || true
    else
      for f in session_id transcript_path; do
        printf -v "$f" '%s' "$(printf '%s' "$hook_payload" | sed -n "s/.*\"$f\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p')"
      done
      case "$hook_payload" in *'"stop_hook_active":true'*|*'"stop_hook_active": true'*) stop_hook_active="true" ;; esac
    fi
  fi
  [ "$stop_hook_active" = "true" ] || stop_hook_active="false"
  export hook_payload session_id transcript_path stop_hook_active
  return 0
}

# govern::session_marker <dir> <session_id> [<hours>] [--touch]: prints `seen` when the marker
# <dir>/<session_id> exists and was written within <hours> (default 12), else `new`. Marker files
# are written by whatever tooling marks a session (a workspace's drivers, an opt-out); with
# --touch, a `new` writes the marker itself, so the next call in the same session prints `seen`
# (once per session). An empty dir or session id, or an id that is not a plain file name (a slash,
# a leading dot), is always `new` and never written. Always returns 0: branch on the word.
govern::session_marker() {
  local dir="${1:-}" sid="${2:-}" hours="${3:-12}" touch=0 f mt
  [ "${3:-}" = "--touch" ] && { touch=1; hours=12; }
  [ "${4:-}" = "--touch" ] && touch=1
  case "$hours" in ''|*[!0-9]*) hours=12 ;; esac
  if [ -z "$dir" ] || [ -z "$sid" ]; then echo new; return 0; fi
  case "$sid" in */*|.*) echo new; return 0 ;; esac
  f="${dir%/}/$sid"
  if [ -f "$f" ]; then
    # GNU stat first, then BSD; on GNU, `stat -f` prints file-system noise, hence the digit strip.
    mt="$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)"
    mt="${mt//[!0-9]/}"; [ -n "$mt" ] || mt=0
    if [ $(( $(date +%s) - mt )) -le $(( hours * 3600 )) ]; then echo seen; return 0; fi
  fi
  if [ "$touch" = 1 ]; then
    mkdir -p "$dir" 2>/dev/null && : > "$f" 2>/dev/null
  fi
  echo new
  return 0
}
