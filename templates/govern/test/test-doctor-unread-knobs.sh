#!/usr/bin/env bash
# doctor's "knobs nothing reads" section: a GOVERN_* / SHIPLOOP_* name the workspace's
# workspace.sh assigns that no file of the hub mentions is listed as information, a name the hub
# does read is not, a commented-out assignment is ignored, and a workspace with no unread name
# prints no section at all (and still exits 0). Asserts on the hub tree, so it runs only from a
# hub checkout (tools/hub-context-tests.txt).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/doctor.sh" ] || { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

mk_ws() { # <dir> <extra workspace.sh lines>
  local t="$1"
  mk_ws_stub "$t"
  mkdir -p "$t/queue" "$t/governor" "$t/scripts/govern/lib" "$t/scripts/worktree/lib" "$t/alpha" "$t/web"
  printf 'META_NAME=knobs\nROOT_PM=npm\nwsp_repo_port() { :; }\n%s\n' "$2" >> "$t/scripts/lib/workspace.sh"
  cp "$HUB/templates/worktree/lib/registry.sh" "$t/scripts/worktree/lib/registry.sh"
  cp "$HUB/templates/govern/lib/common.sh" "$HUB/templates/govern/lib/lock.sh" "$HUB/templates/govern/lib/facts.sh" "$HUB/templates/govern/lib/tickets.sh" "$t/scripts/govern/lib/"
  cp "$HUB/templates/doctor.sh" "$t/scripts/doctor.sh"
  cp "$HUB/templates/lib/hub-resolve.sh" "$t/scripts/lib/hub-resolve.sh"
  ( cd "$t" && git init -q -b main && git config user.email t@t && git config user.name t \
    && git remote add origin "https://github.com/acme/none.git" \
    && printf '# Tickets\n' > queue/tickets.md && git add -A && git commit -qm init ) >/dev/null 2>&1
}
doctor() { ( cd "$1" && env -u GOVERN_WS_ROOT SHIPLOOP_PLUGIN_ROOT="$HUB" GOVERN_DOCTOR_WORKTREE_TRUST=0 GOVERN_DOCTOR_BASE_CI=0 bash scripts/doctor.sh 2>&1 ); }

T1="$(mktemp -d)"; T2="$(mktemp -d)"; trap 'rm -rf "$T1" "$T2"' EXIT
mk_ws "$T1" 'export GOVERN_AUTONOMY="${GOVERN_AUTONOMY:-pr-only}"
export GOVERN_INVENTED_UNREAD_KNOB="${GOVERN_INVENTED_UNREAD_KNOB:-1}"
SHIPLOOP_ANOTHER_INVENTED_ONE=2
# export GOVERN_COMMENTED_OUT_KNOB=1'
out="$(doctor "$T1")"; rc=$?
assert_eq "$rc" "0" "1. an unread knob never fails doctor"
assert_contains "$out" "knobs nothing reads" "1. the section is printed when a name is unread"
assert_contains "$out" "GOVERN_INVENTED_UNREAD_KNOB is set in scripts/lib/workspace.sh and no file of the hub reads it" "1. an exported unread name is listed"
assert_contains "$out" "SHIPLOOP_ANOTHER_INVENTED_ONE" "1. a bare assignment of an unread name is listed"
assert_eq "$(printf '%s\n' "$out" | grep -c 'GOVERN_AUTONOMY is set')" "0" "1. a name the hub reads is not listed"
assert_eq "$(printf '%s\n' "$out" | grep -c 'GOVERN_COMMENTED_OUT_KNOB')" "0" "1. a commented-out assignment is ignored"

mk_ws "$T2" 'export GOVERN_AUTONOMY="${GOVERN_AUTONOMY:-pr-only}"'
out="$(doctor "$T2")"; rc=$?
assert_eq "$rc" "0" "2. a workspace with every name read exits 0"
assert_eq "$(printf '%s\n' "$out" | grep -c 'knobs nothing reads')" "0" "2. and prints no section"
assert_done
