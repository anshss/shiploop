#!/usr/bin/env bash
# agent-resume-credit.sh (PostToolUse SendMessage) with agent-watchdog-guard.sh: a stopped worker
# that is resumed gets back exactly the time it spent stopped below the cap, and nothing else does.
#   - the guard measures now-minus-FIRST (never a gap) and writes last=now on every call;
#   - on a SendMessage result naming resumedAgentId, first moves forward by now-minus-last;
#   - a SendMessage to a RUNNING child carries no resumedAgentId and changes nothing;
#   - a child already past the cap when resumed is still denied (last is stamped on denied calls).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

GUARD="$GOVERN_HOOKS_DIR/agent-watchdog-guard.sh"
CREDIT="$GOVERN_HOOKS_DIR/agent-resume-credit.sh"
[ -f "$GUARD" ] && [ -f "$CREDIT" ] || { echo "SKIP: guard or resume-credit hook not found under $GOVERN_HOOKS_DIR"; exit 77; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export TMPDIR="$TMP"
CAP=600
export GOVERN_AGENT_WALLCLOCK=$CAP

guard() { # <agent> -> stdout
  printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","agent_id":"%s","agent_type":"worker"}' "$1" | bash "$GUARD" 2>/dev/null
}
credit() { printf '%s' "$1" | bash "$CREDIT" 2>/dev/null; }
resume_payload() { # <agent> <yes|no> [message body]
  if [ "$2" = "yes" ]; then
    printf '{"hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"x","message":"%s"},"tool_response":{"success":true,"message":"Resuming agent x","resumedAgentId":"%s"}}' "${3:-go on}" "$1"
  else
    printf '{"hook_event_name":"PostToolUse","tool_name":"SendMessage","tool_input":{"to":"x","message":"%s"},"tool_response":{"success":true,"message":"Message queued for delivery to x at its next tool round."}}' "${3:-go on}"
  fi
}
state_of() { cat "$TMPDIR/metarepo-agent-watchdog-wallclock-$1" 2>/dev/null; }
set_state() { printf '%s\n' "$2" > "$TMPDIR/metarepo-agent-watchdog-wallclock-$1"; }
denied() { printf '%s' "$1" | grep -q '"permissionDecision":"deny"'; }
state_close() { # <agent> <expected_first> <expected_last>, each within 2s
  awk -v s="$(state_of "$1")" -v f="$2" -v l="$3" \
    'BEGIN { n = split(s, a, " "); exit !(n == 2 && a[1] >= f - 2 && a[1] <= f + 2 && a[2] >= l - 2 && a[2] <= l + 2 && a[1] <= a[2]) }'
}
check() { # <desc> <rc>
  if [ "$2" -eq 0 ]; then assert_eq "ok" "ok" "$1"; else assert_eq "FAILED" "ok" "$1"; fi
}

# a resumed child denied on its stopped time, without a credit
now0="$(date +%s)"
set_state repro $((now0 - 500 - 1500))
out="$(guard repro)"
denied "$out"; check "without a credit, a child resumed after a long stop is denied" $?
assert_contains "$out" "cannot be resumed" "the deny says a past-cap child cannot be resumed"

# resume credits back the stop
now1="$(date +%s)"
set_state main $((now1 - 500 - 1500))
credit "$(resume_payload main yes)"
state_close main "$now1" "$now1"; check "the resume moves first forward by the stop" $?
out="$(guard main)"
denied "$out"; [ $? -ne 0 ]; check "the resumed child passes with its remaining budget back" $?
state_close main "$now1" "$now1"; check "the resumed call rewrites last=now" $?

# no cap escape without an explicit resume
now2="$(date +%s)"
set_state busy $((now2 - CAP - 100))
denied "$(guard busy)"; check "a child busy past the cap is still denied" $?

# a child past the cap when resumed stays past it
now2b="$(date +%s)"
set_state capped "$((now2b - CAP - 100))"
guard capped >/dev/null
credit "$(resume_payload capped yes)"
denied "$(guard capped)"; check "a capped child that is resumed is still denied" $?

# steering a running child changes nothing
now3="$(date +%s)"
set_state steer "$((now3 - 100)) $now3"
credit "$(resume_payload steer no)"
assert_eq "$(state_of steer)" "$((now3 - 100)) $now3" "a queued message (no resumedAgentId) leaves the state untouched"

# guards around the credit
now4="$(date +%s)"
set_state decoy "$((now4 - 200)) $((now4 - 200))"
credit "$(resume_payload decoy no "quote it: \\\"resumedAgentId\\\":\\\"decoy-agent\\\"")"
assert_eq "$(state_of decoy)" "$((now4 - 200)) $((now4 - 200))" "a message body quoting the key does not credit"
credit "$(resume_payload decoy yes)"
state_close decoy "$now4" "$now4"; check "the real key after a decoy still credits" $?

now5="$(date +%s)"
set_state legacy $((now5 - 50))
credit "$(resume_payload legacy yes)"
state_close legacy "$now5" "$now5"; check "a single-number state file is credited from first" $?

credit "$(resume_payload ghost yes)"
assert_eq "$([ -f "$TMPDIR/metarepo-agent-watchdog-wallclock-ghost" ] && echo y || echo n)" "n" \
  "no state file, nothing to credit and none created"

now6="$(date +%s)"
set_state skew "$((now6 - 400)) $((now6 + 30))"
credit "$(resume_payload skew yes)"
state_close skew $((now6 - 400)) "$now6"; check "a negative gap credits nothing and last renormalizes to now" $?

set_state kill "$((now6 - 400)) $((now6 + 30))"
GOVERN_AGENT_RESUME_CREDIT=0 credit "$(resume_payload kill yes)"
assert_eq "$(state_of kill)" "$((now6 - 400)) $((now6 + 30))" "GOVERN_AGENT_RESUME_CREDIT=0 is the kill switch"

assert_done
