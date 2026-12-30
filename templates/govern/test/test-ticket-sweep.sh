#!/usr/bin/env bash
# Guard test for the ticket-sweep Stop hook: it blocks only on facts its OWN session's transcript
# shows (a tickets.md write, file-ticket.sh, govern:resolve, govern:ship, gh pr create, or a
# resolved worker report whose ticket is still open), once per fact, and says nothing otherwise.
# Deterministic: no real Claude, no network.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required"; exit 77; }
SWEEP="$GOVERN_HOOKS_DIR/ticket-sweep-reminder.sh"
trap 'rm -rf "$TMPDIR"' EXIT
source "$DIR/../../lib/workspace.sh"
REPO="${REPOS[0]}"
export TMPDIR; TMPDIR="$(mktemp -d)"

mk_main() { # -> $T with main/queue/tickets.md (git) and main/governor/reports
  local T; T="$(mktemp -d)"
  mkdir -p "$T/main/queue" "$T/main/governor/reports" "$T/wt"
  ( cd "$T/main" && git init -q && git config user.email t@t && git config user.name t \
      && printf '## #99 — placeholder\n' > queue/tickets.md && git add -A && git commit -q -m init )
  mk_ws_stub "$T/main"
  printf 'export WORKTREE_NAME=test\n' > "$T/wt/worktree.env"
  ( cd "$T/wt" && mkdir "$REPO" && cd "$REPO" && git init -q && git config user.email t@t \
      && git config user.name t && printf 'v1\n' > app.txt && git add -A && git commit -q -m init )
  echo "$T"
}
bash_line() { # <command> -> one transcript line: a Bash tool_use
  python3 -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":sys.argv[1]}}]}}))' "$1"
}
agent_line() { # <prompt> [subagent_type]
  python3 -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":sys.argv[2],"prompt":sys.argv[1]}}]}}))' "$1" "${2:-worker}"
}
sweep() { # <T> <sid> <transcript> [env...]
  printf '{"session_id":"%s","cwd":"%s/wt","transcript_path":"%s","stop_hook_active":false}' "$2" "$1" "$3" \
    | env META_ROOT="$1/main" GOVERN_WS_ROOT="$1/main" "${@:4}" bash "$SWEEP" 2>/dev/null
}

# macOS ships bash 3.2 as /bin/bash, whose parser is the stricter one: the hook must load there.
assert_eq "$(/bin/bash -n "$SWEEP" 2>&1)" "" "the hook parses under /bin/bash"

# ── 1. A session with no ticket or PR action stays silent even when another session's commit lands
#       on tickets.md and a sub-repo moves between its start and its stop.
T="$(mk_main)"; TR="$T/tr.jsonl"
{ bash_line 'git status'; bash_line 'ls -la'; } > "$TR"
printf '## #100 — another session filed this\n' >> "$T/main/queue/tickets.md"
( cd "$T/main" && git add -A && git commit -q -m "other session" )
printf 'pulled\n' >> "$T/wt/$REPO/app.txt"; ( cd "$T/wt/$REPO" && git add -A && git commit -q -m pull )
assert_eq "$(sweep "$T" s1 "$TR")" "" "no ticket action in the transcript: silent despite other sessions' changes"

# ── 2. file-ticket.sh in the transcript blocks once and names it; the second Stop is silent.
T="$(mk_main)"; TR="$T/tr.jsonl"
bash_line 'scripts/govern/file-ticket.sh "A bug" Low' > "$TR"
out="$(sweep "$T" s2 "$TR")"
assert_contains "$out" '"decision": "block"' "file-ticket.sh in this session's transcript blocks"
assert_contains "$out" 'filed a ticket with file-ticket.sh' "the block names the fact"
assert_eq "$(sweep "$T" s2 "$TR")" "" "a second Stop in the same session is silent"

# ── 3. The once marker survives the state dir being removed (a resumed session): the transcript
#       already carries the earlier block's text.
T="$(mk_main)"; TR="$T/tr.jsonl"
{ bash_line 'scripts/govern/file-ticket.sh "A bug" Low'
  python3 -c 'import json; print(json.dumps({"type":"user","message":{"role":"user","content":"Stop hook feedback:\nTicket facts this session: filed a ticket with file-ticket.sh. Check queue/tickets.md matches."}}))'
} > "$TR"
assert_eq "$(sweep "$T" s3 "$TR")" "" "a fact the transcript shows as already reported is not reported again after the state dir is gone"

# ── 4. A Write/Edit to queue/tickets.md, gh pr create, govern:ship and govern:resolve each count;
#       a quoted mention does not.
for c in 'gh pr create --title x --body y' 'npm run govern:ship -- 5' 'npm run govern:resolve -- 5'; do
  T="$(mk_main)"; TR="$T/tr.jsonl"; bash_line "$c" > "$TR"
  assert_contains "$(sweep "$T" "s4$RANDOM" "$TR")" '"decision": "block"' "'$c' blocks"
done
T="$(mk_main)"; TR="$T/tr.jsonl"
python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/x/queue/tickets.md","old_string":"a","new_string":"## #7 - n"}}]}}))' > "$TR"
assert_contains "$(sweep "$T" s4e "$TR")" 'edited queue/tickets.md' "an Edit to queue/tickets.md blocks"
T="$(mk_main)"; TR="$T/tr.jsonl"
{ bash_line 'echo "run gh pr create and file-ticket.sh later"'; bash_line "cat <<'EOF'
npm run govern:ship
EOF"; } > "$TR"
assert_eq "$(sweep "$T" s4q "$TR")" "" "quoted and heredoc mentions never count"

# ── 5. A worker this session spawned reported resolved while its ticket is still headed in
#       tickets.md: the block names the ticket. A ticket no longer headed does not.
T="$(mk_main)"; TR="$T/tr.jsonl"
agent_line 'Resolve #99. Read your packet at /x/.dispatch-packet.md first and follow it.' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
out="$(sweep "$T" s5 "$TR")"
assert_contains "$out" '#99: worker reported resolved' "a resolved report for a still-open ticket blocks and names it"
T="$(mk_main)"; TR="$T/tr.jsonl"
agent_line 'Resolve #98. Read your packet.' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/98.json"
assert_eq "$(sweep "$T" s5b "$TR")" "" "a resolved report for a ticket no longer headed is silent"
T="$(mk_main)"; TR="$T/tr.jsonl"; bash_line 'git status' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
assert_eq "$(sweep "$T" s5c "$TR")" "" "a resolved report for a worker this session never spawned is silent"
# the plugin serves the worker as shiploop:<name>; a spawn of it is a worker this session spawned.
T="$(mk_main)"; TR="$T/tr.jsonl"
agent_line 'Resolve #99. Read your packet at /x/.dispatch-packet.md first and follow it.' shiploop:worker > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
assert_contains "$(sweep "$T" s5d "$TR")" '#99: worker reported resolved' "a shiploop:worker spawn's resolved report blocks and names the ticket"
T="$(mk_main)"; TR="$T/tr.jsonl"
agent_line 'Resolve #99. Read your packet at /x/.dispatch-packet.md first and follow it.' shiploop:investigator > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
assert_eq "$(sweep "$T" s5e "$TR")" "" "a shiploop:investigator spawn is not a worker (negative control)"

# ── 5f. A resolve for #9871 still running withholds the resolved-report fact; once the resolve has
#       ended without landing the ticket, the fact is reported. Two running forms: a live
#       resolve-ticket.sh process (a background `govern:resolve` start carries its result at once,
#       so only the process finds it), and a foreground call the transcript shows with no result yet.
fakebin="$T/fakebin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\nsleep 30\n' > "$fakebin/resolve-ticket.sh"
chmod +x "$fakebin/resolve-ticket.sh"
T="$(mk_main)"; TR="$T/tr.jsonl"
printf '\n## #9871 — stale\n' >> "$T/main/queue/tickets.md"
agent_line 'Resolve #9871. Read your packet at /x/.dispatch-packet.md first and follow it.' > "$TR"
{ python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","id":"res1","name":"Bash","input":{"command":"npm run govern:resolve -- 9871"}}]}}))'
  python3 -c 'import json; print(json.dumps({"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"res1","content":"background task started"}]}}))'
} >> "$TR"
assert_contains "$(sweep "$T" s5f "$TR")" 'ran govern:resolve' "the resolve fact is reported at the first Stop"
# the worker lands its report while the background resolve waits on CI: the next Stop stays silent
# about #9871.
printf '{"status":"resolved"}' > "$T/main/governor/reports/9871.json"
bash "$fakebin/resolve-ticket.sh" 9871 & bgpid=$!
bg_reap "$bgpid"
assert_eq "$(sweep "$T" s5f "$TR")" "" "a live resolve-ticket.sh 9871 withholds the fact"
# the resolve has ended without landing: the next Stop reports the ticket.
kill "$bgpid" 2>/dev/null || true
wait "$bgpid" 2>/dev/null || true
assert_contains "$(sweep "$T" s5f "$TR")" '#9871: worker reported resolved' "once the resolve has ended without landing #9871, the fact is reported"

# the transcript form: a foreground call with no result yet also withholds it.
T="$(mk_main)"; TR="$T/tr.jsonl"
printf '\n## #9871 — stale\n' >> "$T/main/queue/tickets.md"
agent_line 'Resolve #9871. Read your packet at /x/.dispatch-packet.md first and follow it.' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/9871.json"
{ python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","id":"res2","name":"Bash","input":{"command":"npm run govern:resolve -- 9871"}}]}}))'
  python3 -c 'import json; print(json.dumps({"type":"user","message":{"role":"user","content":"Stop hook feedback:\nTicket facts this session: ran govern:resolve. Check queue/tickets.md matches."}}))'
} >> "$TR"
out="$(sweep "$T" s5g "$TR")"
assert_not_contains "$out" '#9871: worker reported resolved' "a govern:resolve call with no result yet withholds the fact"
assert_eq "$out" "" "...and nothing else fires either (the resolve fact is already reported)"
python3 -c 'import json; print(json.dumps({"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"res2","content":"exit 3"}]}}))' >> "$TR"
assert_contains "$(sweep "$T" s5g "$TR")" '#9871: worker reported resolved' "the resolve result arriving without landing reports the fact"

# ── 6. stop_hook_active, GOVERN_RUN and a missing transcript all stay silent.
T="$(mk_main)"; TR="$T/tr.jsonl"; bash_line 'scripts/govern/file-ticket.sh x Low' > "$TR"
out="$(printf '{"session_id":"s6","cwd":"%s/wt","transcript_path":"%s","stop_hook_active":true}' "$T" "$TR" | env META_ROOT="$T/main" bash "$SWEEP" 2>/dev/null)"
assert_eq "$out" "" "stop_hook_active honored"
assert_eq "$(sweep "$T" s6b "$TR" GOVERN_RUN=1)" "" "GOVERN_RUN=1 exits silently"
assert_eq "$(sweep "$T" s6c "$T/missing.jsonl")" "" "no transcript: silent"

# ── 7. Lint faults ride in the block only when a fact fired.
T="$(mk_main)"; TR="$T/tr.jsonl"
printf '\n## #99 — dup\n' >> "$T/main/queue/tickets.md"
bash_line 'git status' > "$TR"
assert_eq "$(sweep "$T" s7a "$TR")" "" "a lint fault alone never blocks"
bash_line 'scripts/govern/file-ticket.sh x Low' > "$TR"
assert_contains "$(sweep "$T" s7b "$TR")" 'tickets.md lint' "a lint fault rides in the block when a fact fired"

<<<<<<< HEAD
# ── 8. Only what a call runs is an action: reading, searching, checking or naming a script or an npm
#       script never counts; the forms that run one all do.
T="$(mk_main)"; TR="$T/tr.jsonl"
{ bash_line 'sed -n 1,40p scripts/govern/file-ticket.sh'
  bash_line 'grep -rn govern:resolve . | wc -l'
  bash_line 'cat templates/govern/resolve-ticket.sh'
  bash_line 'git log -3 -- templates/govern/file-ticket.sh'
  bash_line 'git add templates/govern/resolve-ticket.sh && shellcheck templates/govern/file-ticket.sh'
  bash_line 'bash -n templates/govern/file-ticket.sh'
  bash_line 'bash templates/govern/test/test-file-ticket.sh'
  bash_line 'git commit -m "run gh pr create after govern:ship"'
  bash_line 'rg -n "gh pr create" .'
} > "$TR"
assert_eq "$(sweep "$T" s8 "$TR")" "" "reading, grepping or naming a script does not block"
while IFS='|' read -r fact c; do
  [ -n "$c" ] || continue
  T="$(mk_main)"; TR="$T/tr.jsonl"; bash_line "$c" > "$TR"
  assert_contains "$(sweep "$T" "s8-$RANDOM$RANDOM" "$TR")" "$fact" "'$c' counts"
done <<'FORMS'
filed a ticket|bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh "A bug" Low
filed a ticket|VAR=1 bash "$HOME/x/hub-resolve.sh" --run govern/file-ticket.sh x Low
filed a ticket|id=$(bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh x Low)
filed a ticket|echo "filed: $(scripts/govern/file-ticket.sh x Low)"
filed a ticket|bash "$CLAUDE_PLUGIN_ROOT/templates/govern/file-ticket.sh" x Low
ran govern:resolve|npm run govern:resolve -- 5 < report.json
ran govern:resolve|printf '%s' "$report" | npm run -s govern:resolve -- 5
ran govern:resolve|env -u GOVERN_RUN timeout 600 bash scripts/govern/resolve-ticket.sh 5
ran govern:ship|cd /tmp/wt && npm --silent run govern:ship -- 5
opened a PR|cd x && gh pr create --fill
opened a PR|GH_TOKEN=x gh pr create --fill
FORMS

# ── 9. A kept ticket (landed, unmet clauses left open) is not reported unlanded.
T="$(mk_main)"; TR="$T/tr.jsonl"
printf '## #99 — kept\n\n**Done when:** the second half.\n**Landed:** https://example.invalid/pull/1, 2026-01-01; the clauses above remain\n' > "$T/main/queue/tickets.md"
agent_line 'Resolve #99. Read your packet.' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
assert_eq "$(sweep "$T" s9 "$TR")" "" "a block with a Landed line is not called unlanded"

# ── 10. The queue is parsed a fixed number of times, whatever it holds; a sandbox copy of the libs
#        counts every parse, subshells included.
mk_box() { # <tickets> -> a workspace with its own hook and libs, a queue of that size and a transcript
  local S n i pad
  S="$(mktemp -d)"
  mk_ws_stub "$S" >/dev/null
  mkdir -p "$S/scripts/govern/lib" "$S/scripts/lib" "$S/queue" "$S/governor/reports"
  cp "$SWEEP" "$S/scripts/ticket-sweep-reminder.sh"
  cp "$DIR/../lib/common.sh" "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$S/scripts/govern/lib/"
  cp "$DIR/../lint-tickets.sh" "$S/scripts/govern/"
  cp "$DIR/../../lib/session-state.sh" "$S/scripts/lib/"
  cat >> "$S/scripts/govern/lib/tickets.sh" <<'WRAP'
eval "$(declare -f govern::tickets_scan | sed '1s/govern::tickets_scan/_scan_under_test/')"
govern::tickets_scan() { echo x >> "$SCAN_LOG"; _scan_under_test "$@"; }
WRAP
  pad="$(printf '%2400s' '' | tr ' ' x)"
  { for ((i = 1; i <= $1; i++)); do
      printf '## #%s — %sbackend: thing %s\n\n**Where:** elsewhere\n**Observed:** %s\n**Done when:** a PASS/FAIL table.\n\n---\n\n' \
        "$i" "$([ $((i % 3)) = 0 ] && echo 'VALIDATION: ')" "$i" "$pad"
    done; } > "$S/queue/tickets.md"
  ( cd "$S" && git init -q && git config user.email t@t && git config user.name t && git add -A && git commit -qm init )
  # Ticket 3 leaves the working copy with no record: the gate has something to name.
  awk '/^## #3 /{skip=1; next} skip && /^## #/{skip=0} !skip' "$S/queue/tickets.md" > "$S/q" && mv "$S/q" "$S/queue/tickets.md"
  printf '{"status":"resolved"}' > "$S/governor/reports/6.json"
  { bash_line 'bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh x Low'
    bash_line 'npm run govern:dispatch -- 2,6'
    agent_line 'Resolve #6. Read your packet.'
  } > "$S/tr.jsonl"
  echo "$S"
}
box_sweep() { # <S> <sid>
  printf '{"session_id":"%s","transcript_path":"%s/tr.jsonl","stop_hook_active":false}' "$2" "$1" \
    | env META_ROOT="$1" GOVERN_WS_ROOT="$1" SCAN_LOG="$1/scans" bash "$1/scripts/ticket-sweep-reminder.sh" 2>/dev/null
}
small="$(mk_box 10)"; big="$(mk_box 100)"
assert_eq "$([ "$(wc -c < "$big/queue/tickets.md")" -ge 240000 ] && echo big)" "big" "the large queue is about 250 KB"
out_small="$(box_sweep "$small" s10a)"; out_big="$(box_sweep "$big" s10b)"
for want in 'Validation record missing: #3 ' '#6: worker reported resolved' 'Out of scope: #2, #6 ' 'Validation record: #2, #6 '; do
  assert_contains "$out_big" "$want" "100 tickets: $want"
done
assert_eq "$out_big" "$out_small" "the same block for 10 and 100 tickets"
n_small="$(wc -l < "$small/scans" | tr -d ' ')"; n_big="$(wc -l < "$big/scans" | tr -d ' ')"
assert_eq "$n_big" "$n_small" "100 tickets cost the same number of parses as 10"

# ── 11. The plain facts are on record before the optional checks start, so a run cut off there does
#        not repeat them at every later Stop.
S="$(mk_box 10)"
printf '#!/usr/bin/env bash\ncat "$TMPDIR"/shiploop-s11/ticket-sweep-reported > "%s/at-lint"\n' "$S" > "$S/scripts/govern/lint-tickets.sh"
box_sweep "$S" s11 >/dev/null
assert_contains "$(cat "$S/at-lint")" 'filed' "the plain fact key is written before the lint runs"
assert_not_contains "$(cat "$S/at-lint")" 'worker:' "a worker key is recorded only once shown"
assert_contains "$(cat "$TMPDIR/shiploop-s11/ticket-sweep-reported")" 'worker:6' "...and it is, at the end"

# ── 12. No network: the base is the origin/main on disk, reachable remote or not.
S="$(mk_box 10)"
( cd "$S" && git remote add origin "$S/no-such-remote" && git update-ref refs/remotes/origin/main HEAD \
    && git add -A && git commit -qm "ticket 3 removed" )
assert_contains "$(box_sweep "$S" s12)" 'Validation record missing: #3 ' "compared with origin/main, not HEAD, with the remote unreachable"

# ── 13. macOS ships bash 3.2 as /bin/bash: the hook run by it says the same, every line included.
out_sys="$(printf '{"session_id":"s13","transcript_path":"%s/tr.jsonl","stop_hook_active":false}' "$small" \
  | env META_ROOT="$small" GOVERN_WS_ROOT="$small" SCAN_LOG="$small/scans" /bin/bash "$small/scripts/ticket-sweep-reminder.sh" 2>/dev/null)"
assert_eq "$out_sys" "$out_small" "run by /bin/bash, the hook reports the worker fact and every extra line"

||||||| ced8f6f
=======
# ── 8. Only what a call runs is an action: reading, searching, checking or naming a script or an npm
#       script never counts; the forms that run one all do.
T="$(mk_main)"; TR="$T/tr.jsonl"
{ bash_line 'sed -n 1,40p scripts/govern/file-ticket.sh'
  bash_line 'grep -rn govern:resolve . | wc -l'
  bash_line 'cat templates/govern/resolve-ticket.sh'
  bash_line 'git log -3 -- templates/govern/file-ticket.sh'
  bash_line 'git add templates/govern/resolve-ticket.sh && shellcheck templates/govern/file-ticket.sh'
  bash_line 'bash -n templates/govern/file-ticket.sh'
  bash_line 'bash templates/govern/test/test-file-ticket.sh'
  bash_line 'git commit -m "run gh pr create after govern:ship"'
  bash_line 'rg -n "gh pr create" .'
} > "$TR"
assert_eq "$(sweep "$T" s8 "$TR")" "" "reading, grepping or naming a script does not block"
while IFS='|' read -r fact c; do
  [ -n "$c" ] || continue
  T="$(mk_main)"; TR="$T/tr.jsonl"; bash_line "$c" > "$TR"
  assert_contains "$(sweep "$T" "s8-$RANDOM$RANDOM" "$TR")" "$fact" "'$c' counts"
done <<'FORMS'
filed a ticket|bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh "A bug" Low
filed a ticket|VAR=1 bash "$HOME/x/hub-resolve.sh" --run govern/file-ticket.sh x Low
filed a ticket|id=$(bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh x Low)
filed a ticket|echo "filed: $(scripts/govern/file-ticket.sh x Low)"
filed a ticket|bash "$CLAUDE_PLUGIN_ROOT/templates/govern/file-ticket.sh" x Low
ran govern:resolve|npm run govern:resolve -- 5 < report.json
ran govern:resolve|printf '%s' "$report" | npm run -s govern:resolve -- 5
ran govern:resolve|env -u GOVERN_RUN timeout 600 bash scripts/govern/resolve-ticket.sh 5
ran govern:ship|cd /tmp/wt && npm --silent run govern:ship -- 5
opened a PR|cd x && gh pr create --fill
opened a PR|GH_TOKEN=x gh pr create --fill
FORMS

# ── 9. A kept ticket (landed, unmet clauses left open) is not reported unlanded.
T="$(mk_main)"; TR="$T/tr.jsonl"
printf '## #99 — kept\n\n**Done when:** the second half.\n**Landed:** https://example.invalid/pull/1, 2026-01-01; the clauses above remain\n' > "$T/main/queue/tickets.md"
agent_line 'Resolve #99. Read your packet.' > "$TR"
printf '{"status":"resolved"}' > "$T/main/governor/reports/99.json"
assert_eq "$(sweep "$T" s9 "$TR")" "" "a block with a Landed line is not called unlanded"

# ── 10. The queue is parsed a fixed number of times, whatever it holds; a sandbox copy of the libs
#        counts every parse, subshells included.
mk_box() { # <tickets> -> a workspace with its own hook and libs, a queue of that size and a transcript
  local S n i pad
  S="$(mktemp -d)"
  mk_ws_stub "$S" >/dev/null
  mkdir -p "$S/scripts/govern/lib" "$S/scripts/lib" "$S/queue" "$S/governor/reports"
  cp "$SWEEP" "$S/scripts/ticket-sweep-reminder.sh"
  cp "$DIR/../lib/common.sh" "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$S/scripts/govern/lib/"
  cp "$DIR/../lint-tickets.sh" "$S/scripts/govern/"
  cp "$DIR/../../lib/session-state.sh" "$S/scripts/lib/"
  cat >> "$S/scripts/govern/lib/tickets.sh" <<'WRAP'
eval "$(declare -f govern::tickets_scan | sed '1s/govern::tickets_scan/_scan_under_test/')"
govern::tickets_scan() { echo x >> "$SCAN_LOG"; _scan_under_test "$@"; }
WRAP
  pad="$(printf '%2400s' '' | tr ' ' x)"
  { for ((i = 1; i <= $1; i++)); do
      printf '## #%s — %sbackend: thing %s\n\n**Where:** elsewhere\n**Observed:** %s\n**Done when:** a PASS/FAIL table.\n\n---\n\n' \
        "$i" "$([ $((i % 3)) = 0 ] && echo 'VALIDATION: ')" "$i" "$pad"
    done; } > "$S/queue/tickets.md"
  ( cd "$S" && git init -q && git config user.email t@t && git config user.name t && git add -A && git commit -qm init )
  # Ticket 3 leaves the working copy with no record: the gate has something to name.
  awk '/^## #3 /{skip=1; next} skip && /^## #/{skip=0} !skip' "$S/queue/tickets.md" > "$S/q" && mv "$S/q" "$S/queue/tickets.md"
  printf '{"status":"resolved"}' > "$S/governor/reports/6.json"
  { bash_line 'bash scripts/lib/hub-resolve.sh --run govern/file-ticket.sh x Low'
    bash_line 'npm run govern:dispatch -- 2,6'
    agent_line 'Resolve #6. Read your packet.'
  } > "$S/tr.jsonl"
  echo "$S"
}
box_sweep() { # <S> <sid>
  printf '{"session_id":"%s","transcript_path":"%s/tr.jsonl","stop_hook_active":false}' "$2" "$1" \
    | env META_ROOT="$1" GOVERN_WS_ROOT="$1" SCAN_LOG="$1/scans" bash "$1/scripts/ticket-sweep-reminder.sh" 2>/dev/null
}
small="$(mk_box 10)"; big="$(mk_box 100)"
assert_eq "$([ "$(wc -c < "$big/queue/tickets.md")" -ge 240000 ] && echo big)" "big" "the large queue is about 250 KB"
out_small="$(box_sweep "$small" s10a)"; out_big="$(box_sweep "$big" s10b)"
for want in 'Validation record missing: #3 ' '#6: worker reported resolved' 'Out of scope: #2, #6 ' 'Validation record: #2, #6 '; do
  assert_contains "$out_big" "$want" "100 tickets: $want"
done
assert_eq "$out_big" "$out_small" "the same block for 10 and 100 tickets"
n_small="$(wc -l < "$small/scans" | tr -d ' ')"; n_big="$(wc -l < "$big/scans" | tr -d ' ')"
assert_eq "$n_big" "$n_small" "100 tickets cost the same number of parses as 10"

# ── 11. The plain facts are on record before the optional checks start, so a run cut off there does
#        not repeat them at every later Stop.
S="$(mk_box 10)"
printf '#!/usr/bin/env bash\ncat "$TMPDIR"/shiploop-s11/ticket-sweep-reported > "%s/at-lint"\n' "$S" > "$S/scripts/govern/lint-tickets.sh"
box_sweep "$S" s11 >/dev/null
assert_contains "$(cat "$S/at-lint")" 'filed' "the plain fact key is written before the lint runs"
assert_not_contains "$(cat "$S/at-lint")" 'worker:' "a worker key is recorded only once shown"
assert_contains "$(cat "$TMPDIR/shiploop-s11/ticket-sweep-reported")" 'worker:6' "...and it is, at the end"

# ── 12. No network: the base is the origin/main on disk, reachable remote or not.
S="$(mk_box 10)"
( cd "$S" && git remote add origin "$S/no-such-remote" && git update-ref refs/remotes/origin/main HEAD \
    && git add -A && git commit -qm "ticket 3 removed" )
assert_contains "$(box_sweep "$S" s12)" 'Validation record missing: #3 ' "compared with origin/main, not HEAD, with the remote unreachable"

>>>>>>> origin/main
assert_done
