#!/usr/bin/env bash
# wsp_pending_sync_drain (scripts/lib/run-probe.sh) catches a checkout up to the sha a pending-sync
# marker recorded once nothing holds it back, with local git only:
#   1. probe live: marker kept, HEAD unchanged.
#   2. probe not live, clean, on main: HEAD equals the marker sha, marker gone, one line printed.
#   3. dirty tree: kept.   4. off the default branch: kept.   5. sha "-" or unknown: kept.
#   6. no marker files: the probe is never called.   7. GOVERN_PENDING_SYNC_DRAIN=0: nothing drained.
#   8. a sha the checkout already contains: marker deleted silently, probe not called.
#   9. the SessionStart hook drains before it prints, so a drained marker prints no line.
#  10. the Stop hook drains too, with its stdout left for its own JSON decision.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROBE_LIB="$DIR/../../lib/run-probe.sh"
HOOK="$DIR/../../hooks/check-main-on-main.sh"
[[ -f "$HOOK" ]] || HOOK="$DIR/../../check-main-on-main.sh"
[[ -f "$PROBE_LIB" && -f "$HOOK" ]] || { echo "SKIP: run-probe.sh / check-main-on-main.sh not found"; exit 77; }
source "$DIR/assert.sh"
set +e

S="$(mktemp -d)"; trap 'rm -rf "$S"' EXIT
mkdir -p "$S/scripts/lib" "$S/governor/.pending-sync"
cp "$PROBE_LIB" "$S/scripts/lib/run-probe.sh"
cp "$HOOK" "$S/scripts/check-main-on-main.sh"
cat > "$S/scripts/lib/workspace.sh" <<EOF2
META_ROOT="\${META_ROOT:-$S}"
ROOT_PM="npm"
REPOS=(alpha)
EOF2
git init -q -b main "$S"
export META_ROOT="$S"
export GOVERN_PENDING_SYNC_DRAIN=1

git init -q --bare -b main "$S/origin.git"
git clone -q "$S/origin.git" "$S/alpha" 2>/dev/null
( cd "$S/alpha" && git config user.email t@t && git config user.name t \
  && git checkout -q -b main 2>/dev/null; echo a > a.txt && git add a.txt && git commit -qm a && git push -q origin main -u 2>/dev/null )
git clone -q "$S/origin.git" "$S/pusher" 2>/dev/null
( cd "$S/pusher" && git config user.email t@t && git config user.name t \
  && echo b > b.txt && git add b.txt && git commit -qm b && git push -q origin main 2>/dev/null )
TIP="$(git -C "$S/pusher" rev-parse HEAD)"
BASE="$(git -C "$S/alpha" rev-parse HEAD)"
# The marker's sha was fetched when the marker was written; mirror that without moving main.
git -C "$S/alpha" fetch -q origin
MARKER="$S/governor/.pending-sync/alpha"
head_of() { git -C "$S/alpha" rev-parse HEAD; }
marker() { [[ -f "$MARKER" ]] && echo present || echo gone; }
reset_state() {
  git -C "$S/alpha" checkout -q main 2>/dev/null
  git -C "$S/alpha" reset -q --hard "$BASE"
  git -C "$S/alpha" clean -qfd
  printf '%s 2026-12-01T00:00:00Z live-run\n' "${1:-$TIP}" > "$MARKER"
  rm -f "$S/probe.calls"
}

cat > "$S/probe.sh" <<'PROBE'
#!/usr/bin/env bash
echo "$1" >> "$PROBE_CALLS_FILE"
exit "$(cat "$PROBE_RC_FILE" 2>/dev/null || echo 1)"
PROBE
chmod +x "$S/probe.sh"
export PROBE_RC_FILE="$S/probe.rc" PROBE_CALLS_FILE="$S/probe.calls"
export GOVERN_RUN_PROBE="probe.sh"
drain() { ( source "$S/scripts/lib/workspace.sh"; source "$S/scripts/lib/run-probe.sh"; wsp_pending_sync_drain 2>&1 ); }

# 1. live
reset_state; echo 0 > "$PROBE_RC_FILE"
out="$(drain)"
assert_eq "$(head_of)" "$BASE" "1. probe live: HEAD unchanged"
assert_eq "$(marker)" "present" "1. ...and the marker is kept"
assert_eq "$out" "" "1. ...and nothing is printed"

# 2. not live, clean, on main
reset_state; echo 1 > "$PROBE_RC_FILE"
out="$(drain)"
assert_eq "$(head_of)" "$TIP" "2. not live, clean, on main: HEAD equals the marker sha"
assert_eq "$(marker)" "gone" "2. ...and the marker is deleted"
assert_eq "$out" "alpha: caught up to ${TIP:0:7} after a held sync" "2. ...and one line is printed"

# 3. dirty tree
reset_state; echo dirty > "$S/alpha/untracked.txt"
drain >/dev/null
assert_eq "$(head_of)" "$BASE" "3. dirty tree: HEAD unchanged"
assert_eq "$(marker)" "present" "3. ...and the marker is kept"

# 4. off the default branch
reset_state; git -C "$S/alpha" checkout -q -b feature
drain >/dev/null
assert_eq "$(head_of)" "$BASE" "4. off the default branch: HEAD unchanged"
assert_eq "$(marker)" "present" "4. ...and the marker is kept"

# 5. sha "-" and an unknown sha
reset_state "-"; drain >/dev/null
assert_eq "$(marker)" "present" "5. sha '-': the marker is kept"
reset_state "0123456789abcdef0123456789abcdef01234567"; drain >/dev/null
assert_eq "$(marker)$(head_of)" "present$BASE" "5. a sha that is not a local commit: kept, HEAD unchanged"

# 6. no markers: the probe is never called
reset_state; rm -f "$MARKER"
drain >/dev/null
assert_eq "$([[ -f "$S/probe.calls" ]] && echo called || echo never)" "never" "6. no marker files: the probe is never called"

# 7. kill switch
reset_state
out="$( export GOVERN_PENDING_SYNC_DRAIN=0; drain )"
assert_eq "$(head_of)" "$BASE" "7. kill switch: HEAD unchanged"
assert_eq "$(marker)" "present" "7. ...and the marker is kept"

# 8. sha already contained
reset_state "$BASE"
out="$(drain)"
assert_eq "$(marker)$out" "gone" "8. a sha HEAD already contains: deleted silently"
assert_eq "$([[ -f "$S/probe.calls" ]] && echo called || echo never)" "never" "8. ...without calling the probe"

# 9. the SessionStart hook drains before it prints
reset_state
out="$(cd "$S" && bash "$S/scripts/check-main-on-main.sh" 2>&1)"
assert_eq "$(head_of)" "$TIP" "9. the hook drains the marker"
assert_not_contains "$out" "local main is behind origin" "9. ...and prints no behind line for it"
assert_contains "$out" "alpha: caught up to ${TIP:0:7} after a held sync" "9. ...and prints the catch-up line"
reset_state; echo 0 > "$PROBE_RC_FILE"
out="$(cd "$S" && bash "$S/scripts/check-main-on-main.sh" 2>&1)"
assert_contains "$out" "local main is behind origin (live-run since 2026-12-01T00:00:00Z)" "9. a marker it cannot drain still prints as before"

# 10. the Stop hook drains too, and keeps stdout free for its own JSON decision
STOP="$DIR/../../hooks/ticket-sweep-reminder.sh"
[[ -f "$STOP" ]] || STOP="$DIR/../../ticket-sweep-reminder.sh"
if [[ -f "$STOP" ]]; then
  cp "$STOP" "$S/scripts/ticket-sweep-reminder.sh"
  reset_state; echo 1 > "$PROBE_RC_FILE"
  out="$(cd "$S" && echo '{"session_id":"drain-lab"}' | bash "$S/scripts/ticket-sweep-reminder.sh" 2>/dev/null)"
  assert_eq "$(head_of)" "$TIP" "10. the Stop hook drains the marker"
  assert_not_contains "$out" "caught up" "10. ...and keeps its stdout free of the catch-up line"
fi

assert_done
