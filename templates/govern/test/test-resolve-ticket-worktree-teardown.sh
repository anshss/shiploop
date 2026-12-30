#!/usr/bin/env bash
# resolve-ticket.sh's worktree-teardown step finds the ticket's worktree from its dispatch record
# (.worktrees/registry.json, written by dispatch-packet.sh), else the report's own
# rootScope.worktree, through the SHIPPED worktree/lib/registry.sh, and never by guessing a name
# (`ticket-$N`, `t<N>`) or asking gh for a PR's head branch.
#
#   A. a record names the worktree (any name)          -> torn down, no gh head lookup
#   B. no record, only guessable names registered       -> NOT torn down: nothing guesses
#   C. no record, nothing registered                    -> lands anyway, says so, rm.sh never runs
#   D. no record, the report names rootScope.worktree  -> torn down by that name
#   E. a legacy stamp file is converted into a record once, used, and the stamp dir is gone
#   F. a process running inside the worktree           -> kept, the process named, rm.sh never runs
#   G. the report's PRs are copied into the record before the teardown decision
#   H. with the REAL rm.sh on a real workspace: a dirty sub-repo and an unpushed commit both survive a
#      landing, whether the PR was merged or left open, and a clean worktree is still removed
#   I. a group's worktree stays, with its notes, while any member did not land, whether the report
#      names that member or only the dispatch record does; it goes once every member landed
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

RT="$DIR/../resolve-ticket.sh"
[[ -f "$RT" ]] || { echo "SKIP: resolve-ticket.sh not found"; exit 77; }
REGISTRY_LIB="$DIR/../../worktree/lib/registry.sh"
[[ -f "$REGISTRY_LIB" ]] || { echo "SKIP: worktree/lib/registry.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" 2>/dev/null || true
mkdir -p "$T/bin/lib" "$T/queue" "$T/governor" "$T/scripts/worktree/lib"
( cd "$T" && git init -q && git config user.email t@t && git config user.name t )

cp "$RT" "$T/bin/resolve-ticket.sh"
cp "$DIR/../lib/common.sh" "$T/bin/lib/common.sh"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/bin/lib/"  # common.sh sources them
[[ -f "$DIR/../lib/flows.sh" ]] && cp "$DIR/../lib/flows.sh" "$T/bin/lib/"
# resolve-ticket.sh invokes the post-merge gate ($DIR/post-merge-check.sh) after every successful
# merge. Copy the REAL script into the sandbox: with GOVERN_POST_MERGE_CMD empty its gate is
# armed-but-inert (nothing to run, pass), so these landing paths stay hermetic while the real pass
# path still runs. The gate's refusal path is asserted in test-resolve-ticket.sh.
if [[ -f "$DIR/../post-merge-check.sh" ]]; then cp "$DIR/../post-merge-check.sh" "$T/bin/"; fi
cp "$REGISTRY_LIB" "$T/scripts/worktree/lib/registry.sh"   # the REAL lookup resolve-ticket.sh sources
mkdir -p "$T/scripts/govern/lib" && cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$T/scripts/govern/lib/"  # registry.sh sources lock.sh

LANDED="$T/landed.log"
cat > "$T/bin/land-resolution.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf 'landed %s\n' "${1:-}" >> "$LANDED_LOG"
exit 0
STUB
cat > "$T/bin/await-ci.sh" <<'STUB'
#!/usr/bin/env bash
printf 'green\n'
exit 0
STUB
cat > "$T/bin/merge-pr.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$T/bin"/*.sh

# Trivial recorder: real gating now happens in the registry lookup ABOVE this call, never here —
# every invocation just records its name and "succeeds", so the assertions below are entirely
# about WHICH name(s) resolve-ticket.sh chose to call this with, and in what order.
cat > "$T/scripts/worktree/rm.sh" <<'STUB'
#!/usr/bin/env bash
echo "rm.sh called with: $*" >> "$RM_CALLS_LOG"
for name in "$@"; do :; done
echo "removed $name" >> "$RM_CALLS_LOG"
echo "stub rm.sh spoke"
exit 0
STUB
chmod +x "$T/scripts/worktree/rm.sh"

# gh stub: headRefName -> $STUB_HEAD_REF; everything else (PR-hygiene backstop's own gh calls)
# fails harmlessly, same as the real gh would against a repo that doesn't exist.
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh called: $*" >> "$GH_CALLS_LOG"
case "$*" in
  *headRefName*) printf '%s\n' "${STUB_HEAD_REF:-}"; [[ -n "${STUB_HEAD_REF:-}" ]] ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
export LANDED_LOG="$LANDED"

cat > "$T/queue/tickets.md" <<'TIX'
# Tickets

## #41 — backend: tighten the retry ladder

**Severity:** Low

Done when: the ladder stops at three.
TIX
( cd "$T" && git add -A && git commit -qm init )

report='{"status":"resolved","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[]}'
run_rt() { # -> sets rc; combined stderr+stdout on stdout
  ( cd "$T" && printf '%s' "$report" | bash "$T/bin/resolve-ticket.sh" 41 2>&1 )
}
# Registered name -> path (the directory exists); anything else is deliberately unregistered.
# seed_registry <name> [record-ticket]: with a ticket, also seed that ticket's dispatch record.
seed_registry() {
  mkdir -p "$T/.worktrees" "$T/wt/$1"
  jq -n --arg root "$T" --arg n "$1" --arg t "${2:-}" \
    '{slots: {"0": {name: "__main__", path: $root}, "1": {name: $n, path: ($root + "/wt/" + $n)}}, nextSlot: 2}
     | if $t != "" then .tickets = {($t): {ticket: ($t | tonumber), primary: ($t | tonumber), worktree: $n,
         path: ($root + "/wt/" + $n), branch: $n, base: "", prs: []}} else . end' \
    > "$T/.worktrees/registry.json"
}
reset_logs() { : > "$LANDED"; : > "$T/rm-calls.log"; : > "$T/gh-calls.log"; rm -rf "$T/governor/dispatch-worktrees"; }
landed_n() { tr -cd '\n' < "$LANDED" | wc -c | tr -d ' '; }
export RM_CALLS_LOG="$T/rm-calls.log" GH_CALLS_LOG="$T/gh-calls.log"

# ── A. the record names the worktree ─────────────────────────────────────────────────────────────
reset_logs; seed_registry "batch-wt" 41
out="$(run_rt)"
assert_eq "$(landed_n)" "1" "A: ticket lands"
assert_contains "$(cat "$T/rm-calls.log")" "removed batch-wt" "A: the recorded worktree is torn down"
assert_contains "$(cat "$T/rm-calls.log")" "rm.sh called with: --landed batch-wt" "A: ...by asking rm.sh for the removal that never discards work"
assert_contains "$out" "stub rm.sh spoke" "A: ...and what rm.sh prints is shown"
assert_not_contains "$(cat "$T/gh-calls.log")" "headRefName" "A: no gh head-branch lookup is ever made"

# ── B. no record: a worktree that merely LOOKS like the ticket's is never guessed at ─────────────
reset_logs; seed_registry "t41"
out="$(run_rt)"
assert_eq "$(landed_n)" "1" "B: ticket lands"
assert_eq "$([[ -s "$T/rm-calls.log" ]] && echo called || echo never)" "never" "B: a t<N>-named worktree with no record is not torn down"
assert_contains "$out" "no worktree on record" "B: resolve says no worktree is on record"
reset_logs; seed_registry "ticket-41"
out="$(run_rt)"
assert_eq "$([[ -s "$T/rm-calls.log" ]] && echo called || echo never)" "never" "B: a ticket-<N>-named worktree with no record is not torn down"

# ── C. nothing at all ───────────────────────────────────────────────────────────────────────────
reset_logs; seed_registry "something-else"
out="$(run_rt)"
assert_eq "$(landed_n)" "1" "C: teardown failure never blocks landing the ticket"
assert_contains "$out" "clean up manually" "C: an unrecoverable teardown says so on stderr rather than going silent"
assert_eq "$([[ -s "$T/rm-calls.log" ]] && echo present || echo absent)" "absent" "C: rm.sh is never invoked when no name resolves at all"

# ── D. the report's own rootScope.worktree ──────────────────────────────────────────────────────
reset_logs; seed_registry "rs-wt"
report_saved="$report"
report='{"status":"resolved","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[],"rootScope":{"worktree":"rs-wt","commits":[]}}'
out="$(run_rt)"
report="$report_saved"
assert_contains "$(cat "$T/rm-calls.log")" "removed rs-wt" "D: rootScope.worktree is torn down when no record exists"

# ── E. a legacy stamp file becomes a record once ────────────────────────────────────────────────
reset_logs; seed_registry "legacy-wt"
mkdir -p "$T/governor/dispatch-worktrees"
printf 'legacy-wt\n' > "$T/governor/dispatch-worktrees/41"
out="$(run_rt)"
assert_contains "$(cat "$T/rm-calls.log")" "removed legacy-wt" "E: the stamped worktree is found through its converted record"
assert_eq "$([[ -e "$T/governor/dispatch-worktrees" ]] && echo present || echo absent)" "absent" "E: the stamp directory is gone after the one conversion"
assert_eq "$(jq -r '.tickets["41"].worktree // ""' "$T/.worktrees/registry.json")" "legacy-wt" "E: the conversion wrote the ticket's record"

# ── F/G. a live process inside the worktree keeps it; the report's PRs reach the record ──────────
if command -v lsof >/dev/null 2>&1; then
  reset_logs; seed_registry "busy-wt" 41
  ( cd "$T/wt/busy-wt" && exec sleep 60 ) & busy_pid=$!
  bg_reap "$busy_pid"
  sleep 0.3
  out="$(run_rt)"
  kill "$busy_pid" 2>/dev/null; wait "$busy_pid" 2>/dev/null
  assert_eq "$(landed_n)" "1" "F: the ticket lands while its worktree is busy"
  assert_eq "$([[ -s "$T/rm-calls.log" ]] && echo called || echo never)" "never" "F: a busy worktree is never removed"
  assert_contains "$out" "worktree 'busy-wt' kept" "F: resolve says it kept the worktree"
  assert_contains "$out" "pid $busy_pid (sleep)" "F: ...and names the process running inside it"
  assert_contains "$out" "worktree:rm -- --sweep" "F: ...and names the sweep that removes it once idle"
  assert_eq "$(jq -c '.tickets["41"].prs' "$T/.worktrees/registry.json")" '[{"repo":"alpha","number":9,"url":"u"}]' \
    "G: the report's PRs are copied into the dispatch record"
else
  echo "ok   - F/G: SKIPPED (lsof unavailable; worktree_busy has nothing to read)"
fi

# ── H. the real rm.sh ───────────────────────────────────────────────────────────────────────────
W="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$T" "$W" "$W.wt"' EXIT
mk_ws_stub "$W"
cat >> "$W/scripts/lib/workspace.sh" <<EOF
ROOT_PM=npm
WORKTREE_BASE="$W.wt"
REPOS=(alpha)
REPO_PORTS=("")
SLOT_PORT_STEP=10
wsp_repos_csv() { echo alpha; }
wsp_repo_port() { :; }
EOF
mkdir -p "$W/bin" "$W/queue" "$W/governor" "$W/alpha" "$W/scripts/worktree/lib" "$W/scripts/govern/lib"
cp -R "$T/bin/." "$W/bin/"
printf '#!/usr/bin/env bash\nexit "${STUB_MERGE_RC:-0}"\n' > "$W/bin/merge-pr.sh"
cp "$DIR/../../worktree/new.sh" "$DIR/../../worktree/rm.sh" "$W/scripts/worktree/"
cp "$DIR/../../worktree/lib/registry.sh" "$DIR/../../worktree/lib/base-ref.sh" "$W/scripts/worktree/lib/"
cp "$DIR/../lib/lock.sh" "$DIR/../lib/facts.sh" "$DIR/../lib/tickets.sh" "$W/scripts/govern/lib/"
cp "$T/queue/tickets.md" "$W/queue/tickets.md"
printf '\n---\n\n## #42 — another\n\n**Severity:** Low\n\nDone when: done.\n' >> "$W/queue/tickets.md"
printf '/alpha/\n/bin/\n/governor/\n.worktrees/\n/reg.tmp\n' > "$W/.gitignore"
for r in "$W" "$W/alpha"; do
  git -C "$r" init -q -b main
  git -C "$r" config user.email t@t; git -C "$r" config user.name t
  echo x > "$r/file.txt"; git -C "$r" add -A; git -C "$r" commit -qm init
done
git init -q --bare "$W/governor/alpha.git"
git -C "$W/alpha" remote add origin "$W/governor/alpha.git"
git -C "$W/alpha" push -q -u origin main
export WORKTREE_ASSUME_YES=1 WORKTREE_FREE_GB_OVERRIDE=10

mk_real() { # <name> <ticket>...: a real worktree with one pushed commit, recorded for each ticket
  local name="$1" t; shift
  ( cd "$W" && bash scripts/worktree/new.sh "$name" --skip-bootstrap >/dev/null 2>&1 )
  [[ -e "$W.wt/$name/alpha/.git" ]] || { echo "FAIL - setup: worktree $name"; exit 1; }
  for t in "$@"; do
    jq --arg t "$t" --arg p "$1" --arg n "$name" --arg path "$W.wt/$name" \
      '.tickets[$t] = {ticket: ($t | tonumber), primary: ($p | tonumber), worktree: $n, path: $path, branch: $n, base: "", prs: []}' \
      "$W/.worktrees/registry.json" > "$W/reg.tmp" && mv "$W/reg.tmp" "$W/.worktrees/registry.json"
  done
  echo work > "$W.wt/$name/alpha/work-$name.txt"
  git -C "$W.wt/$name/alpha" add -A; git -C "$W.wt/$name/alpha" commit -qm "work $name"
  git -C "$W.wt/$name/alpha" push -q -u origin "HEAD:refs/heads/$name"
}
resolve_real() { # <report> [merge-rc] -> sets out, rc
  rc=0
  out="$( cd "$W" && printf '%s' "$1" | STUB_MERGE_RC="${2:-0}" bash "$W/bin/resolve-ticket.sh" 41 2>&1 )" || rc=$?
}
there() { [[ -e "$W.wt/$1" ]] && echo kept || echo gone; }

for mode in "auto 0" "pr-only 6"; do
  m="${mode% *}"; mrc="${mode#* }"
  mk_real "dirty-$m" 41; echo half > "$W.wt/dirty-$m/alpha/half-done.txt"
  resolve_real "$report" "$mrc"
  assert_eq "$rc/$(there "dirty-$m")" "0/kept" "H ($m): the ticket lands and a dirty sub-repo keeps the worktree"
  assert_eq "$(cat "$W.wt/dirty-$m/alpha/half-done.txt" 2>/dev/null)" "half" "H ($m): ...with the uncommitted file still in it"
  assert_contains "$out" "half-done.txt" "H ($m): ...and resolve shows what is unshipped"
  assert_contains "$out" "kept at $W.wt/dirty-$m" "H ($m): ...and where"

  mk_real "ahead-$m" 41
  echo late > "$W.wt/ahead-$m/alpha/late.txt"
  git -C "$W.wt/ahead-$m/alpha" add -A; git -C "$W.wt/ahead-$m/alpha" commit -qm "late, never pushed"
  resolve_real "$report" "$mrc"
  assert_eq "$rc/$(there "ahead-$m")" "0/kept" "H ($m): the ticket lands and an unpushed commit keeps the worktree"
  assert_eq "$(git -C "$W/alpha" log -1 --format=%s "ahead-$m" 2>/dev/null)" "late, never pushed" "H ($m): ...and its branch still holds the commit"
  assert_contains "$out" "not pushed" "H ($m): ...and resolve says so"

  mk_real "clean-$m" 41
  resolve_real "$report" "$mrc"
  assert_eq "$rc/$(there "clean-$m")" "0/gone" "H ($m): a clean worktree is removed"
done

# ── I. a group's worktree outlives any member that did not land ─────────────────────────────────
group() { printf '{"status":"resolved","pr":{"repo":"alpha","number":9,"url":"u"},"prs":[],"tickets":%s}' "$1"; }
mk_real grp 41 42; echo "what 42 ruled out" > "$W.wt/grp/.governor-notes.md"
resolve_real "$(group '[{"ticket":41,"status":"resolved"},{"ticket":42,"status":"parked"}]')"
assert_eq "$rc/$(cat "$W.wt/grp/.governor-notes.md" 2>/dev/null)" "0/what 42 ruled out" "I: a parked member's notes survive the landing"
assert_contains "$out" "group member(s) 42 did not land" "I: ...and resolve names the member that holds the worktree"
resolve_real "$(group '[{"ticket":41,"status":"resolved"}]')"
assert_eq "$rc/$(there grp)" "0/kept" "I: a member only the dispatch record names holds it too"
resolve_real "$(group '[{"ticket":41,"status":"resolved"},{"ticket":42,"status":"resolved"}]')"
assert_eq "$rc/$(there grp)" "0/gone" "I: with every member landed the worktree goes"

assert_done
