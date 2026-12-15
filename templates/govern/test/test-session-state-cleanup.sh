#!/usr/bin/env bash
# #301: per-session hook state lives under one dir ($TMPDIR/shiploop-<session_id>/, written via
# lib/session-state.sh's session_state_dir) and the SessionEnd hook (session-end-cleanup.sh)
# removes the whole directory for its own session id. Before this, every hook dropped a loose
# $TMPDIR/metarepo-<purpose>-<session_id> file that nothing ever removed.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 77; }

HOOK="$DIR/../../worktree/session-end-cleanup.sh"
[[ -f "$HOOK" ]] || { echo "SKIP: session-end-cleanup.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
SID="t301sess-4f2a"

# A hook-shaped marker set, exactly what the hooks now write: inside the session's own dir.
sdir="$TMPDIR/shiploop-$SID"
mkdir -p "$sdir"
: > "$sdir/ticket-sweep"
: > "$sdir/router-posture-guard"
: > "$sdir/advisor-steer-workers"
[[ -d "$sdir" ]] && f=yes || f=no
assert_eq "$f" "yes" "fixture: the session state dir holds the hook markers"

# An UNRELATED session's dir must survive the cleanup of this one.
other="$TMPDIR/shiploop-other-session"
mkdir -p "$other"; : > "$other/ticket-sweep"

# Drive the REAL SessionEnd hook with the payload Claude Code sends.
out="$(printf '{"session_id":"%s","reason":"clear","hook_event_name":"SessionEnd"}' "$SID" | bash "$HOOK" 2>&1)"; rc=$?
assert_eq "$rc" "0" "the SessionEnd hook exits 0"
[[ -d "$sdir" ]] && f=yes || f=no
assert_eq "$f" "no" "a session's TMPDIR state dir is gone after SessionEnd"
[[ -d "$other" ]] && f=yes || f=no
assert_eq "$f" "yes" "another session's state dir is untouched"

# A session id is sanitized before it reaches a path (same rule the hooks apply).
weird='../../etc/passwd'
sdir2="$TMPDIR/shiploop-.._.._etc_passwd"
mkdir -p "$sdir2"; : > "$sdir2/ticket-sweep"
out="$(printf '{"session_id":"%s"}' "$weird" | bash "$HOOK" 2>&1)"; rc=$?
assert_eq "$rc" "0" "a path-traversal-shaped session id exits 0"
[[ -d "$sdir2" ]] && f=yes || f=no
assert_eq "$f" "no" "the sanitized dir (never the literal traversal path) is what gets removed"
[[ -d "$TMPDIR/etc" ]] && f=yes || f=no
assert_eq "$f" "no" "nothing outside the shiploop- prefix was touched"

# A payload with no session id: the hook still runs its own teardown work and exits 0.
out="$(printf '{"reason":"clear"}' | bash "$HOOK" 2>&1)"; rc=$?
assert_eq "$rc" "0" "a payload without session_id still exits 0"

assert_done
