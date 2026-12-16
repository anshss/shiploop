#!/usr/bin/env bash
# The two workspace extension switches, both off by default:
#   GOVERN_SESSION_OPTOUT_DIR: router-posture-reminder.sh and ticket-sweep-reminder.sh exit silently
#     for a session whose marker $DIR/<session_id> is younger than GOVERN_SESSION_OPTOUT_HOURS, and a
#     skipped session does not spend the once-per-session marker. Stale, absent or unset: they run.
#   GOVERN_SYNC_PUSH_AHEAD=1: sync.sh pushes a sub-repo's local main that is ahead of origin and not
#     behind; ahead AND behind prints both counts and the log command and pushes nothing. Off: no push.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
REMIND="$GOVERN_HOOKS_DIR/router-posture-reminder.sh"
SWEEP="$GOVERN_HOOKS_DIR/ticket-sweep-reminder.sh"
SYNC="$DIR/../../sync.sh"
[ -f "$SYNC" ] || SYNC="$DIR/../../sync.sh.missing"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_WS_ROOT="$T"
mkdir -p "$T/queue" "$T/governor" "$T/logs/govern" 2>/dev/null || true

mk_ws_stub "$T/wsstub"
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"
OPT="$T/optout"; mkdir -p "$OPT"
old_stamp() { touch -t "$(date -r "$(( $(date +%s) - 8*3600 ))" +%Y%m%d%H%M 2>/dev/null || date -d "@$(( $(date +%s) - 8*3600 ))" +%Y%m%d%H%M)" "$1"; }

remind() { printf '{"session_id":"%s","prompt":"hello"}' "$1" | env "${@:2}" bash "$REMIND" 2>/dev/null; }

# ── router-posture-reminder ──────────────────────────────────────────────────────────────────
touch "$OPT/r-fresh"
assert_eq "$(remind r-fresh GOVERN_SESSION_OPTOUT_DIR="$OPT")" "" "reminder: a fresh marker skips the banner"
assert_contains "$(remind r-fresh)" "[ROUTER POSTURE]" \
  "reminder: the skip did not spend the once-per-session marker (same session, switch unset, still primes)"
touch "$OPT/r-stale"; old_stamp "$OPT/r-stale"
assert_contains "$(remind r-stale GOVERN_SESSION_OPTOUT_DIR="$OPT")" "[ROUTER POSTURE]" "reminder: a stale marker runs"
assert_contains "$(remind r-absent GOVERN_SESSION_OPTOUT_DIR="$OPT")" "[ROUTER POSTURE]" "reminder: no marker runs"
touch "$OPT/r-unset"
assert_contains "$(remind r-unset)" "[ROUTER POSTURE]" "reminder: switch unset runs, marker or not"
touch "$OPT/r-hours"; old_stamp "$OPT/r-hours"
assert_eq "$(remind r-hours GOVERN_SESSION_OPTOUT_DIR="$OPT" GOVERN_SESSION_OPTOUT_HOURS=12)" "" \
  "reminder: GOVERN_SESSION_OPTOUT_HOURS widens the window"

# ── ticket-sweep-reminder (needs a session whose transcript shows a ticket action) ──────────
sweep_case() { # <session> [env...] -> the sweep's stdout after this session ran file-ticket.sh
  local tr="$T/tr-$1.jsonl"
  printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"scripts/govern/file-ticket.sh \"x\" Low"}}]}}' > "$tr"
  printf '{"session_id":"%s","cwd":"%s","transcript_path":"%s","stop_hook_active":false}' "$1" "$T" "$tr" \
    | env META_ROOT="$T" "${@:2}" bash "$SWEEP" 2>/dev/null
}
touch "$OPT/s-fresh"
assert_eq "$(sweep_case s-fresh GOVERN_SESSION_OPTOUT_DIR="$OPT")" "" "sweep: a fresh marker exits silently"
touch "$OPT/s-stale"; old_stamp "$OPT/s-stale"
assert_contains "$(sweep_case s-stale GOVERN_SESSION_OPTOUT_DIR="$OPT")" '"decision": "block"' "sweep: a stale marker runs"
assert_contains "$(sweep_case s-absent GOVERN_SESSION_OPTOUT_DIR="$OPT")" '"decision": "block"' "sweep: no marker runs"
touch "$OPT/s-unset"
assert_contains "$(sweep_case s-unset)" '"decision": "block"' "sweep: switch unset runs"

# ── sync.sh push-ahead ───────────────────────────────────────────────────────────────────────
if [ -f "$SYNC" ]; then
  W="$T/sync"; mkdir -p "$W/scripts/lib"
  cp "$SYNC" "$W/scripts/sync.sh"
  printf '#!/usr/bin/env bash\nMETA_ROOT="${META_ROOT:-%s}"\nROOT_PM="npm"\nREPOS=(alpha)\n' "$W" > "$W/scripts/lib/workspace.sh"
  git init -q --bare -b main "$W/origin.git"
  git clone -q "$W/origin.git" "$W/alpha" 2>/dev/null
  ( cd "$W/alpha" && git config user.email t@t && git config user.name t && git checkout -q -b main 2>/dev/null
    echo a > a.txt && git add a.txt && git commit -qm a && git push -q -u origin main 2>/dev/null )
  git clone -q "$W/origin.git" "$W/other" 2>/dev/null
  ( cd "$W/other" && git config user.email t@t && git config user.name t )
  run_sync() { ( cd "$W" && env "$@" bash "$W/scripts/sync.sh" 2>&1 ); }
  # Ahead only: a local commit origin lacks. The sub-repo must be clean for sync to touch it.
  ( cd "$W/alpha" && echo b > b.txt && git add b.txt && git commit -qm b )
  local_head="$(git -C "$W/alpha" rev-parse main)"
  run_sync >/dev/null
  assert_eq "$(git -C "$W/origin.git" rev-parse main)" "$(git -C "$W/alpha" rev-parse main~1)" \
    "push-ahead off (default): an ahead main is not pushed"
  out="$(run_sync GOVERN_SYNC_PUSH_AHEAD=1)"
  assert_eq "$(git -C "$W/origin.git" rev-parse main)" "$local_head" "push-ahead on: an ahead-only main is pushed"
  assert_contains "$out" "pushed 1 local main commit(s) to origin" "push-ahead on: and says so"
  # Diverged: origin gains a commit, local gains another.
  ( cd "$W/other" && git pull -q origin main 2>/dev/null; echo c > c.txt && git add c.txt && git commit -qm c && git push -q origin main 2>/dev/null )
  ( cd "$W/alpha" && echo d > d.txt && git add d.txt && git commit -qm d )
  origin_before="$(git -C "$W/origin.git" rev-parse main)"
  out="$(run_sync GOVERN_SYNC_PUSH_AHEAD=1)"
  assert_eq "$(git -C "$W/origin.git" rev-parse main)" "$origin_before" "push-ahead on, diverged: nothing is pushed"
  assert_contains "$out" "ahead by 1 and behind by 1" "push-ahead on, diverged: both counts are printed"
  assert_contains "$out" "log --oneline --left-right main...origin/main" "push-ahead on, diverged: the log command is printed"
else
  echo "ok   - sync.sh not in this layout; push-ahead cases skipped"
fi

assert_done
