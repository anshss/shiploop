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

# Nothing below reads or kills a real process: ps and lsof answer from fixture files, and kill, a
# bash builtin that PATH cannot replace, is an exported function that only writes down its target.
# The pids are above what macOS and Linux hand out.
FX="$T/fx"; mkdir -p "$FX/bin"; export FX
: > "$FX/ps"; : > "$FX/ports"; : > "$FX/cwds"; : > "$FX/killed"
cat > "$FX/bin/ps" <<'EOF'
#!/usr/bin/env bash
sed "s/HOOKPID/$(cat "$FX/hookpid" 2>/dev/null)/" "$FX/ps"
EOF
# ports: "<port> <pid> LISTEN|CLIENT"; cwds: "<pid> <folder>"
cat > "$FX/bin/lsof" <<'EOF'
#!/usr/bin/env bash
port="" pid="" listen=0 prev=""
for a in "$@"; do
  case "$a" in
    -sTCP:LISTEN) listen=1 ;;
    -tiTCP:*) port="${a#-tiTCP:}" ;;
    tcp:*) port="${a#tcp:}" ;;
  esac
  [ "$prev" = "-p" ] && pid="$a"
  prev="$a"
done
if [ -n "$pid" ]; then
  d="$(sed -n "s/^$pid //p" "$FX/cwds")"
  [ -z "$d" ] || printf 'p%s\nfcwd\nn%s\n' "$pid" "$d"
  exit 0
fi
while read -r p q st; do
  [ "$p" = "$port" ] || continue
  if [ "$listen" = 1 ] && [ "$st" != LISTEN ]; then continue; fi
  echo "$q"
done < "$FX/ports"
EOF
chmod +x "$FX/bin/ps" "$FX/bin/lsof"
export PATH="$FX/bin:$PATH"
kill() { echo "${*: -1}" >> "$FX/killed"; }
export -f kill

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

# ── what a session's end kills ───────────────────────────────────────────────
WS="$(cd "$T" && pwd -P)/ws"
mk_ws_stub "$WS"
printf 'wsp_repo_port() { [ "$1" = alpha ] && echo 4100; return 0; }\n' >> "$WS/scripts/lib/workspace.sh"
printf '#!/usr/bin/env bash\necho ran >> "$FX/cleanup"\n' > "$WS/scripts/lib/session-cleanup.sh"
chmod +x "$WS/scripts/lib/session-cleanup.sh"
mkdir -p "$WS/scripts/worktree" "$WS/alpha" "$WS/wt/t9"
cp "$HOOK" "$WS/scripts/worktree/session-end-cleanup.sh"
printf 'export WORKTREE_ALPHA_PORT=4100\n' > "$WS/wt/t9/worktree.env"
ME=9000001 SHELLP=9000002 OTHER=9000003 SERVER=9000004 CLIENT=9000005

# end_session <folder> <reason>: run the hook as the child of a shell of session $ME; prints the
# pids it killed. The fixtures come from OTHERCWD ("" = no second session, "?" = unreadable), OTHERCOMM
# and MECOMM; the server and its client both sit in <folder>/alpha.
end_session() {
  : > "$FX/killed"; : > "$FX/cleanup"
  printf '4100 %s LISTEN\n4100 %s CLIENT\n' "$SERVER" "$CLIENT" > "$FX/ports"
  printf '%s %s/alpha\n%s %s/alpha\n%s %s\n' "$SERVER" "$1" "$CLIENT" "$1" "$ME" "$1" > "$FX/cwds"
  { printf '    1     0 /sbin/launchd\n%s 1 %s\n%s %s /bin/sh\nHOOKPID %s bash\n' "$ME" "${MECOMM:-claude}" "$SHELLP" "$ME" "$SHELLP"
    printf '%s 1 /Applications/Claude.app/Contents/MacOS/Claude\n' 9000006
    [ -z "${OTHERCWD:-}" ] || printf '%s 1 %s\n' "$OTHER" "${OTHERCOMM:-claude}"; } > "$FX/ps"
  case "${OTHERCWD:-}" in ''|'?') ;; *) printf '%s %s\n' "$OTHER" "$OTHERCWD" >> "$FX/cwds" ;; esac
  ( cd "$1" && printf '{"session_id":"e1","reason":"%s","hook_event_name":"SessionEnd"}\n' "$2" \
      | bash -c 'echo $$ > "$FX/hookpid"; exec bash "$0"' "$WS/scripts/worktree/session-end-cleanup.sh" ) >/dev/null 2>&1
  tr '\n' ' ' < "$FX/killed" | sed 's/ $//'
}
assert_eq "$(end_session "$WS" logout)" "$SERVER" "main checkout, last session: the server goes, a client on its port survives"
assert_eq "$(cat "$FX/cleanup")" "ran" "and the workspace's own cleanup runs"
assert_eq "$(end_session "$WS" clear)" "" "/clear kills nothing"
assert_eq "$(cat "$FX/cleanup")" "" "/clear does not run the workspace's own cleanup"
assert_eq "$(end_session "$WS" resume)" "" "a resume kills nothing"
assert_eq "$(OTHERCWD="$WS" end_session "$WS" logout)" "" "a second live session in the checkout: its server survives"
assert_eq "$(OTHERCWD="$WS/alpha" end_session "$WS" logout)" "" "a second session inside a sub-repo counts too"
assert_eq "$(OTHERCWD="$WS" OTHERCOMM="/Users/a b/bin/claude" end_session "$WS" logout)" "" "a session listed by its full path counts too"
assert_eq "$(OTHERCWD="${WS}2" end_session "$WS" logout)" "$SERVER" "a session in a neighbouring folder does not hold the server"
assert_eq "$(OTHERCWD="?" end_session "$WS" logout)" "" "a session whose folder cannot be read: nothing is killed"
assert_eq "$(MECOMM=node end_session "$WS" logout)" "" "no claude ancestor: nothing is killed"
assert_eq "$(OTHERCWD="$WS" end_session "$WS/wt/t9" logout)" "$SERVER" "a worktree's own server goes with its session; its client survives"
assert_eq "$(end_session "$WS/wt/t9" clear)" "" "/clear inside a worktree kills nothing"

assert_done
