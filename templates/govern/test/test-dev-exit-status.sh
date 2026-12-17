#!/usr/bin/env bash
# dev.sh exit status: each repo's dev command ran as `bash -c "$cmd" | while read ...` inside a
# background subshell and the script ended with a bare `wait`, so the subshell's status was the read
# loop's and `wait` returned 0 whatever the children did: a dev command that died read as a clean run.
# Now each subshell keeps the command's own status (PIPESTATUS[0]) and dev.sh waits on each pid.
#
# Contract:
#   1. One repo's dev command dying (exit 3) makes dev.sh exit non-zero and name the repo and status,
#      while the other repo's command still runs.
#   2. Every dev command ending cleanly exits 0 (control).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts/lib" "$T/alpha" "$T/beta" "$T/logs"
cp "$DIR/../../dev.sh" "$T/scripts/dev.sh"
write_ws() { # <alpha-cmd> <beta-cmd>
  {
    printf 'META_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"\n'
    printf 'ROOT_PM="npm"\nREPOS=(alpha beta)\n'
    printf "REPO_CMDS=('%s' '%s')\n" "$1" "$2"
    printf 'REPO_PORTS=(4501 4502)\nSLOT_PORT_STEP=10\n'
    cat <<'EOF'
wsp_repos_csv() { printf 'alpha,beta'; }
wsp_repo_index() { local i; for i in "${!REPOS[@]}"; do [ "${REPOS[$i]}" = "$1" ] && { echo "$i"; return 0; }; done; return 1; }
wsp_repo_port() { local i; i=$(wsp_repo_index "$1") || return 0; echo $(( ${REPO_PORTS[$i]} + ${2:-0} * SLOT_PORT_STEP )); }
wsp_repo_portvar() { printf '%s_PORT\n' "$(printf '%s' "$1" | tr '[:lower:]-' '[:upper:]_')"; }
wsp_repo_cmd() { local i; i=$(wsp_repo_index "$1") || return 0; echo "${REPO_CMDS[$i]:-}"; }
EOF
  } > "$T/scripts/lib/workspace.sh"
}

# 1.
write_ws 'echo alpha-up' 'echo beta-dying; exit 3'
out="$(bash "$T/scripts/dev.sh" 2>&1)"; rc=$?
assert_eq "$rc" "1" "1. a dead dev command makes dev.sh exit non-zero"
assert_contains "$out" "[beta] dev command exited with status 3" "1. the dying repo and its status are named"
assert_contains "$out" "dev command(s) failed: beta:3" "1. the closing line names the failure"
assert_contains "$(cat "$T/logs/alpha.log" 2>/dev/null)" "alpha-up" "1. the other repo's command still ran"

# 2.
write_ws 'echo alpha-up' 'echo beta-up'
out="$(bash "$T/scripts/dev.sh" 2>&1)"; rc=$?
assert_eq "$rc" "0" "2. every dev command ending cleanly exits 0"
assert_not_contains "$out" "failed" "2. no failure line on a clean run"

assert_done
