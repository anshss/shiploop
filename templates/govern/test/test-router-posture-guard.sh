#!/usr/bin/env bash
# Guard test for router-posture-guard.sh's GOVERN_RUN exemption.
#
# This PreToolUse hook nudges the DRIVER to delegate heavy inline work (a large Read, a verbose
# build/dev/install run) instead of doing it inline. It already exempted a governor worker
# (GOVERN_RUN set) at the very top of the script, before tool_name/command are even parsed, but
# that exemption had no test coverage. Worth locking down: the Bash-command regex substring-matches
# "npm run build" ANYWHERE in the command string, so a worker's own MANDATED validation wrapper
# (verify-filter.sh -- npm run build) would otherwise trip a false-positive warn telling the worker
# to delegate a command it was explicitly told to run itself.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
# GOVERN_HOOKS_DIR (from assert.sh) resolves whichever layout we're in: templates/hooks
# in the template repo, <root>/scripts in a scaffolded workspace.
GUARD="$GOVERN_HOOKS_DIR/router-posture-guard.sh"

command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not present (guard needs it too)"; exit 77; }

export TMPDIR; TMPDIR="$(mktemp -d)"; trap 'rm -rf "$TMPDIR"' EXIT

# Write the payload to a REAL FILE and feed the guard via `<` redirection, never a pipe: the
# GOVERN_RUN=1 case exits at line 35, before it ever reads stdin, and a pipe writer left with
# nowhere to write (a reader that closed early) gets SIGPIPE, which trips `set -e pipefail` in
# THIS test script. A file has no such reader-side lifecycle; redirection sidesteps it entirely.
payload() { # <command> <outfile>
  python3 -c '
import json, sys
print(json.dumps({
  "tool_name": "Bash",
  "transcript_path": "/tmp/sess/transcript.jsonl",
  "session_id": "routertest",
  "tool_input": {"command": sys.argv[1]},
}))
' "$1" > "$2"
}

PL="$TMPDIR/payload.json"

# ── 1. A command already wrapped in verify-filter is silent for the driver too: the runner is not
#        the command word of its stage.
payload 'verify-filter.sh -- npm run build' "$PL"
out="$(env -u GOVERN_RUN bash "$GUARD" < "$PL")"
assert_eq "$out" "" "no GOVERN_RUN: a verify-filter-wrapped 'npm run build' is silent"
payload 'npm run dev' "$PL"

# ── 2. Under GOVERN_RUN=1 (a dispatch worker running its own mandated validation command), the
#        guard exits silently before the regex is ever evaluated: the false positive above never
#        reaches the worker.
out="$(GOVERN_RUN=1 bash "$GUARD" < "$PL")"
assert_eq "$out" "" "GOVERN_RUN=1: silent even for a command that substring-matches the regex"

# ── 3. Sanity: an unrelated command is silent either way (never a false negative on the exemption).
payload 'echo hello' "$PL"
out="$(env -u GOVERN_RUN bash "$GUARD" < "$PL")"
assert_eq "$out" "" "no GOVERN_RUN + unrelated command: silent (nothing to warn about)"

# ── 4. The delegation advice names what the shipped types run on. With no profile it is the Claude
#        aliases; under a profile it is the profile's own models, capped at the session's model,
#        with where every other type runs and how to name a model. Skipped when the profiles are
#        not reachable from this layout (a hub checkout has them, a bare scaffold may not).
PROFILES="$DIR/../../lib/model-profiles"
[ -d "$PROFILES" ] || PROFILES="$GOVERN_HOOKS_DIR/lib/model-profiles"
if [ -d "$PROFILES" ]; then
  payload 'npm run dev' "$PL"
  out="$(env -u GOVERN_RUN -u SHIPLOOP_MODEL_PROFILE bash "$GUARD" < "$PL")"
  assert_contains "$out" "(haiku=mechanical, sonnet=search/edits, inherit=judgment-heavy)" \
    "4. no profile: the inline-work advice is today's alias table"
  out="$(env -u GOVERN_RUN SHIPLOOP_MODEL_PROFILE=glm GOVERN_MODEL_PROFILE_DIR="$PROFILES" bash "$GUARD" < "$PL")"
  assert_contains "$out" "lookup=glm-5.3-flash mechanical, investigator=glm-5.4 search/edits, each capped at your model; any other type runs on your own model" \
    "4. glm profile: the inline-work advice names glm models, capped, and where other types run"
  assert_contains "$out" "Model: <id>" "4. glm profile: the advice says how a model is picked by name"
  case "$out" in *haiku*|*sonnet*) assert_eq "alias" "none" "4. glm profile: no Claude alias in the advice" ;; *) assert_eq "none" "none" "4. glm profile: no Claude alias in the advice" ;; esac
fi

# -- 5. A worker's own tool call (the payload carries agent_id) gets no inline-work warning, even when
#       its transcript_path is the parent session's.
python3 -c '
import json
print(json.dumps({"tool_name": "Bash", "transcript_path": "/tmp/sess/transcript.jsonl", "session_id": "wk1",
  "agent_id": "a1b2c3", "agent_type": "worker", "tool_input": {"command": "npm run dev"}}))
' > "$PL"
out="$(env -u GOVERN_RUN bash "$GUARD" < "$PL")"
assert_eq "$out" "" "5. a subagent's tool call (agent_id present) is silent"
python3 -c '
import json
print(json.dumps({"tool_name": "Bash", "transcript_path": "/tmp/sess/transcript.jsonl", "session_id": "wk2",
  "tool_input": {"command": "npm run dev"}}))
' > "$PL"
out="$(env -u GOVERN_RUN bash "$GUARD" < "$PL")"
assert_contains "$out" "ROUTER POSTURE" "5. the same call from the driver (no agent_id) is advised (negative control)"

# -- 6. A Read is measured by the lines it can return: from its offset to the end, at most limit.
seq 1 1500 > "$TMPDIR/big.txt"
readcall() { # <session> <offset|""> <limit|"">
  python3 -c '
import json, sys
ti = {"file_path": sys.argv[2]}
if sys.argv[3]: ti["offset"] = int(sys.argv[3])
if sys.argv[4]: ti["limit"] = int(sys.argv[4])
print(json.dumps({"tool_name": "Read", "transcript_path": "/tmp/s/t.jsonl", "session_id": sys.argv[1], "tool_input": ti}))
' "$1" "$TMPDIR/big.txt" "$2" "$3" > "$PL"
  env -u GOVERN_RUN bash "$GUARD" < "$PL"
}
assert_contains "$(readcall r1 "" "")" "a 1500-line inline Read" "6. a whole-file Read counts every line"
assert_eq "$(readcall r2 1401 2000)" "" "6. the last 100 lines with a large limit are silent"
assert_eq "$(readcall r3 1401 "")" "" "6. the last 100 lines with no limit are silent"
assert_contains "$(readcall r4 101 1200)" "a 1200-line inline Read" "6. a limit below what is left is the count"
assert_contains "$(readcall r5 101 5000)" "a 1400-line inline Read" "6. a limit past the end counts what is left"
assert_eq "$(readcall r6 9000 2000)" "" "6. an offset past the end is silent"

assert_done
