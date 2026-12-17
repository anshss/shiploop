#!/usr/bin/env bash
# The install profile (templates/lib/profile.sh) and the hook runner's component gate.
#
# Contract:
#   1. A workspace.sh with no SHIPLOOP_PROFILE line (every workspace scaffolded before profiles)
#      resolves full: every SHIPLOOP_* switch on, the GOVERN_* knobs the profile owns left unset (so
#      their code defaults apply, as before), and every hook the plugin serves enabled.
#   2. thin resolves the table's thin column. The `KNOB="${KNOB:-default}"` lines workspace.sh ships
#      do not beat the profile; a literal assignment in workspace.sh does; the environment beats both.
#   3. Resolving a second workspace drops the first one's exports instead of reading them back as the
#      operator's environment.
#   4. The runner, in a thin scaffold: the Stop bookkeeping, router reminder and main-checkout hooks
#      exit before they start; the learnings digest and the ability habit run; one line in
#      workspace.sh switches a component back on.
#   5. In a workspace with no profile line, the Stop hook runs from the plugin and blocks as before.
#   6. router-posture-guard with Router posture off (thin): no verify-filter or inline-read nudge,
#      and the worker-spawns-worker deny stays (it belongs to Workers).
#   7. With escalations off, govern::file_open_escalation logs and writes nothing.
#   8. resolve-ticket.sh with the lesson pipeline off prints the lesson instead of routing it.
# Asserts on the hub (scaffold.sh, hooks/hooks.json, the runner), so it runs from a hub checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/lib/profile.sh" ] && [ -f "$HUB/hooks/hooks.json" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 77; }

# This test owns the profile: drop assert.sh's pin and anything inherited.
for _n in $(env | sed -n 's/^\(SHIPLOOP_[A-Z0-9_]*\)=.*/\1/p'); do unset "$_n"; done
unset GOVERN_RULES_ON_TOUCH GOVERN_SESSION_RECONCILE GOVERN_POST_MERGE_GATE GOVERN_EXTERNALIZE_LANE \
      GOVERN_BG_WAIT_GUARD GOVERN_BG_LEDGER GOVERN_CHILD_USAGE_LINE CLAUDE_PLUGIN_ROOT GOVERN_WS_ROOT CLAUDE_PROJECT_DIR
PROFILE_LIB="$HUB/templates/lib/profile.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# resolve <workspace> [VAR=value ...] -> "NAME=value" lines for the profile and every switch
resolve() {
  local ws="$1"; shift
  env -i PATH="$PATH" HOME="$HOME" "$@" bash -c '. "$1"; shiploop_profile_env "$2"
    for n in SHIPLOOP_PROFILE $(shiploop_components | cut -d" " -f1); do printf "%s=%s\n" "$n" "${!n-<unset>}"; done' _ "$PROFILE_LIB" "$ws"
}
val() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

# ── 1. no profile line = full ────────────────────────────────────────────────────────────────
P1="$T/p1"; mkdir -p "$P1/scripts/lib"
printf 'META_NAME="x"\nexport GOVERN_POST_MERGE_GATE="${GOVERN_POST_MERGE_GATE:-1}"\n' > "$P1/scripts/lib/workspace.sh"
r="$(resolve "$P1")"
assert_eq "$(val "$r" SHIPLOOP_PROFILE)" "full" "1. no SHIPLOOP_PROFILE line resolves full"
for sw in SHIPLOOP_WORKTREES SHIPLOOP_LEARNINGS SHIPLOOP_ABILITY_HABIT SHIPLOOP_WORKERS SHIPLOOP_ROUTER_POSTURE \
          SHIPLOOP_STOP_BOOKKEEPING SHIPLOOP_STEER_REPORT SHIPLOOP_LESSONS SHIPLOOP_MAIN_CHECK; do
  assert_eq "$(val "$r" "$sw")" "1" "1. full: $sw on"
done
for k in GOVERN_RULES_ON_TOUCH GOVERN_SESSION_RECONCILE GOVERN_POST_MERGE_GATE GOVERN_EXTERNALIZE_LANE; do
  assert_eq "$(val "$r" "$k")" "<unset>" "1. full: $k left to its code default"
done
off=""
while IFS= read -r p; do
  env -i PATH="$PATH" bash -c '. "$1"; shiploop_profile_env "$2"; shiploop_hook_on "$3"' _ "$PROFILE_LIB" "$P1" "$p" || off="$off $p"
done < <(jq -r '.hooks[][].hooks[].command | capture("--hook (?<p>[^ ]+)").p' "$HUB/hooks/hooks.json" | sort -u)
assert_eq "$off" "" "1. full: every hook hooks.json serves is enabled"

# ── 2. thin, the template line, a literal, the environment ──────────────────────────────────
P2="$T/p2"; mkdir -p "$P2/scripts/lib"
cat > "$P2/scripts/lib/workspace.sh" <<'EOF'
SHIPLOOP_PROFILE="thin"   # thin | full
export GOVERN_POST_MERGE_GATE="${GOVERN_POST_MERGE_GATE:-1}"
export GOVERN_EXTERNALIZE_LANE="${GOVERN_EXTERNALIZE_LANE:-1}"
# export SHIPLOOP_LESSONS=1
export SHIPLOOP_STEER_REPORT=1
EOF
r="$(resolve "$P2")"
assert_eq "$(val "$r" SHIPLOOP_PROFILE)" "thin" "2. SHIPLOOP_PROFILE=thin resolves thin"
for sw in SHIPLOOP_WORKTREES SHIPLOOP_LEARNINGS SHIPLOOP_ABILITY_HABIT SHIPLOOP_WORKERS; do
  assert_eq "$(val "$r" "$sw")" "1" "2. thin: $sw on (the thin core)"
done
for sw in SHIPLOOP_ROUTER_POSTURE SHIPLOOP_STOP_BOOKKEEPING SHIPLOOP_LESSONS SHIPLOOP_MAIN_CHECK \
          GOVERN_RULES_ON_TOUCH GOVERN_SESSION_RECONCILE SHIPLOOP_PACK_WHY_FAILED; do
  assert_eq "$(val "$r" "$sw")" "0" "2. thin: $sw off"
done
assert_eq "$(val "$r" GOVERN_POST_MERGE_GATE)" "0" "2. the template's \${GOVERN_POST_MERGE_GATE:-1} line does not beat the thin profile"
assert_eq "$(val "$r" SHIPLOOP_STEER_REPORT)" "1" "2. a literal switch in workspace.sh beats the profile"
assert_eq "$(val "$r" SHIPLOOP_LESSONS)" "0" "2. a commented switch is not a choice"
r="$(resolve "$P2" GOVERN_RULES_ON_TOUCH=1 SHIPLOOP_STEER_REPORT=0)"
assert_eq "$(val "$r" GOVERN_RULES_ON_TOUCH)" "1" "2. the environment beats the profile"
assert_eq "$(val "$r" SHIPLOOP_STEER_REPORT)" "0" "2. the environment beats a workspace.sh literal"
r="$(resolve "$P1" SHIPLOOP_PROFILE=thin)"
assert_eq "$(val "$r" SHIPLOOP_ROUTER_POSTURE)" "0" "2. SHIPLOOP_PROFILE in the environment picks the profile"

# ── 3. a second workspace ────────────────────────────────────────────────────────────────────
r="$(env -i PATH="$PATH" bash -c '. "$1"; shiploop_profile_env "$2"; shiploop_profile_env "$3"; printf "%s %s %s" "$SHIPLOOP_PROFILE" "${GOVERN_POST_MERGE_GATE-unset}" "$SHIPLOOP_ROUTER_POSTURE"' _ "$PROFILE_LIB" "$P2" "$P1")"
assert_eq "$r" "full unset 1" "3. resolving a full workspace after a thin one carries none of the thin exports"

# ── 4./5. the runner in scaffolded workspaces ───────────────────────────────────────────────
scaf() { # <ws> <profile|""> -> a scaffolded workspace with one repo `api`
  mkdir -p "$1/api"
  ( cd "$1/api" && git init -q && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init ) >/dev/null 2>&1
  bash "$HUB/scaffold.sh" --workspace-dir "$1" --templates "$HUB/templates" --pm npm --org testorg \
    --repos "api::" --worktree-base "$1/.wt" ${2:+--profile "$2"} --git-init --yes >"$T/scaf.log" 2>&1
}
hookcmd() { jq -r --arg e "$1" --arg p "$2" '.hooks[$e][].hooks[] | .command | select(test("--hook " + $p + "( |$)"))' "$HUB/hooks/hooks.json" | sed -n '1p'; }
runhook() { # <dir> <command> <payload> [VAR=value ...]
  local d="$1" c="$2" pl="$3"; shift 3
  printf '%s' "$pl" | ( cd "$d" && env CLAUDE_PLUGIN_ROOT="$HUB" "$@" bash -c "$c" 2>/dev/null )
}
SW="$(hookcmd Stop hooks/ticket-sweep-reminder.sh)"
RR="$(hookcmd UserPromptSubmit hooks/router-posture-reminder.sh)"
LD="$(hookcmd SessionStart hooks/learnings-digest.sh)"
AH="$(hookcmd PostToolUse hooks/ability-habit.sh)"

stop_fixture() { # <ws>: a worker this session spawned reported resolved while its ticket is still headed
  printf '\n## #99 — profile probe\n\n**Done when:** x\n' >> "$1/queue/tickets.md"
  mkdir -p "$1/governor/reports"; printf '{"status":"resolved"}' > "$1/governor/reports/99.json"
  python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"worker","prompt":"Resolve #99. Read your packet at /x/.dispatch-packet.md first."}}]}}))' > "$1/tr.jsonl"
  printf '\n### 2026-12-17 — profile probe entry\nThe digest prints this.\n' >> "$1/learnings.md"
}
stop_payload() { printf '{"hook_event_name":"Stop","session_id":"profile-%s","cwd":"%s","transcript_path":"%s/tr.jsonl","stop_hook_active":false}' "$2" "$1" "$1"; }

WT="$T/thin"; scaf "$WT" ""
assert_contains "$(cat "$WT/scripts/lib/workspace.sh")" 'SHIPLOOP_PROFILE="thin"' "4. a fresh scaffold writes the thin profile"
stop_fixture "$WT"
assert_eq "$(runhook "$WT" "$SW" "$(stop_payload "$WT" a)")" "" "4. thin: the Stop bookkeeping hook does not run (no Stop block)"
assert_eq "$(runhook "$WT" "$RR" '{"hook_event_name":"UserPromptSubmit","session_id":"profile-b","prompt":"hi"}')" "" \
  "4. thin: the router reminder does not run"
assert_contains "$(runhook "$WT" "$LD" '{"hook_event_name":"SessionStart","session_id":"profile-c"}')" "profile probe entry" \
  "4. thin: the learnings digest runs"
o=""; for i in 1 2 3; do
  o="$o$(runhook "$WT" "$AH" '{"hook_event_name":"PostToolUse","session_id":"profile-d","tool_name":"Bash","tool_input":{"command":"curl -s localhost:3000/health | jq .status"}}' TMPDIR="$T")"
done
assert_contains "$o" "[ABILITY]" "4. thin: the ability habit runs and proposes on a repeat"
printf 'export SHIPLOOP_STOP_BOOKKEEPING=1\n' >> "$WT/scripts/lib/workspace.sh"
assert_contains "$(runhook "$WT" "$SW" "$(stop_payload "$WT" e)")" "#99" "4. one line in workspace.sh switches Stop bookkeeping back on"

WF="$T/legacy"; scaf "$WF" full
sed -i.bak '/^SHIPLOOP_PROFILE=/d' "$WF/scripts/lib/workspace.sh" && rm -f "$WF/scripts/lib/workspace.sh.bak"
assert_not_contains "$(grep -E '^[[:space:]]*(export[[:space:]]+)?SHIPLOOP_PROFILE=' "$WF/scripts/lib/workspace.sh")" "SHIPLOOP_PROFILE" \
  "5. fixture: a workspace.sh with no profile line, as every pre-profile workspace has"
stop_fixture "$WF"
assert_contains "$(runhook "$WF" "$SW" "$(stop_payload "$WF" f)")" "#99: worker reported resolved" \
  "5. no profile line: the Stop hook runs from the plugin and blocks as before"
assert_contains "$(runhook "$WF" "$RR" '{"hook_event_name":"UserPromptSubmit","session_id":"profile-g","prompt":"hi"}')" "ROUTER" \
  "5. no profile line: the router reminder runs as before"

# ── 6. router-posture-guard with Router posture off ──────────────────────────────────────────
GUARD="$HUB/templates/hooks/router-posture-guard.sh"
gpl() { python3 -c '
import json, sys
t, v, at = sys.argv[1:4]
ti = {"command": v} if t == "Bash" else ({"subagent_type": v, "prompt": "look"} if t == "Agent" else {"file_path": v})
d = {"tool_name": t, "session_id": "profile-guard", "tool_input": ti, "transcript_path": "/tmp/x.jsonl"}
if at: d["agent_type"] = at
print(json.dumps(d))' "$@"; }
o="$(gpl Bash "npm test" "" | env -u GOVERN_RUN SHIPLOOP_ROUTER_POSTURE=0 TMPDIR="$T" bash "$GUARD" 2>/dev/null)"
assert_eq "$o" "" "6. posture off: an unwrapped test run gets no verify-filter nudge"
seq 1 2000 > "$T/big.txt"
o="$(gpl Read "$T/big.txt" "" | env -u GOVERN_RUN SHIPLOOP_ROUTER_POSTURE=0 TMPDIR="$T" bash "$GUARD" 2>/dev/null)"
assert_eq "$o" "" "6. posture off: a 2000-line Read gets no inline-work nudge"
o="$(gpl Bash "npm test" "" | env -u GOVERN_RUN SHIPLOOP_ROUTER_POSTURE=1 TMPDIR="$T/on" bash "$GUARD" 2>/dev/null)"
assert_contains "$o" "verify-filter" "6. posture on: the same call is nudged (control)"
WTYPE=worker
o="$(gpl Agent "$WTYPE" "$WTYPE" | env -u GOVERN_RUN SHIPLOOP_ROUTER_POSTURE=0 TMPDIR="$T" bash "$GUARD" 2>/dev/null)"
assert_contains "$o" '"permissionDecision": "deny"' "6. posture off: a worker spawning a worker is still denied"

# ── 7. escalations off ───────────────────────────────────────────────────────────────────────
E="$T/esc"; mk_ws_stub "$E" >/dev/null 2>&1
mkdir -p "$E/governor"; printf '# Escalations\n\n## Open\n' > "$E/governor/escalations.md"
o="$( cd "$E" && GOVERN_SESSION_RECONCILE=0 GOVERN_WS_ROOT="$E" bash -c '
  source "$1/lib/common.sh" >/dev/null 2>&1
  ESCALATIONS_FILE="$2/governor/escalations.md"
  govern::file_open_escalation 7 "probe" "a reason" "a question" "a / b" 2>&1' _ "$DIR/.." "$E")"
assert_not_contains "$(cat "$E/governor/escalations.md")" "### #7" "7. escalations off: nothing is written"
assert_contains "$o" "not filed (escalations are off" "7. escalations off: the escalation is logged instead"

# ── 8. the lesson pipeline off ───────────────────────────────────────────────────────────────
RT="$DIR/../resolve-ticket.sh"
assert_contains "$(sed -n '/SHIPLOOP_LESSONS:-1}" == "0"/,+3p' "$RT")" "not routed (the lesson pipeline is off" \
  "8. resolve-ticket.sh prints a lessonPatch instead of routing it when SHIPLOOP_LESSONS=0"

assert_done
