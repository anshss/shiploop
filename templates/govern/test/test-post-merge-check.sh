#!/usr/bin/env bash
# post-merge-check.sh, driven against a real fixture repo: it checks origin/main plus the PR's head,
# before the merge. PR heads are pushed to refs/pull/<N>/head, as GitHub serves them.
#   a. no selector in the merged tree -> the CMD receives NO GOVERN_LABS_FILE (unset; the full check;
#      a CMD that ignores the variable is unaffected).
#   b. a selector that exits non-zero -> no GOVERN_LABS_FILE, with the fallback note on stderr.
#   c. a selector that succeeds -> the CMD receives the selector's own output file, and the file
#      list it was handed is what the merge changes on origin/main, not what main already holds.
#   d. a selector that succeeds but selects nothing -> GOVERN_LABS_FILE is set to an existing,
#      EMPTY file (the consuming harness's cheap sections skip).
#   g. a wsp_post_merge_cmd() defined in workspace.sh REPLACES GOVERN_POST_MERGE_CMD.
#   h. the CMD's env carries no GOVERN_*/WSP_* variable and nothing under a GOVERN_GATE_ENV_STRIP
#      prefix; an unrelated variable survives; GOVERN_LABS_FILE is still handed over.
#   i. the run log: a recorded PASS for the same merged tree and key is reused without re-running the
#      CMD; cache off, a changed key, an expired or corrupt record all run the gate in full; a FAIL is
#      logged and never reused.
#   k. the node selector runs under the same sanitized child env: it sees no GOVERN_*/WSP_*
#      variable or a GOVERN_GATE_ENV_STRIP-prefix one (a lab selection steered by an ambient var
#      would run the gate against the wrong lab set), while a plain variable survives and the
#      selected labs equal a clean-env run.
#   l. the tree is the MERGED one: two changes that are each good alone and break together fail; a
#      conflict, a missing PR head and a git without `merge-tree --write-tree` refuse with exit 8; the
#      checkout keeps no worktree, ref or edit. A selector file is ignored unless the setting names it.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

GATE="$DIR/../post-merge-check.sh"
[[ -f "$GATE" ]] || { echo "SKIP: post-merge-check.sh not found"; exit 77; }
command -v node >/dev/null 2>&1 || { echo "SKIP: node not available"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"

# fixture: bare origin + the local checkout post-merge-check resolves the merged ref through
# (wsp_repo_localdir in the stub returns $T/<repo>), + a pusher clone that advances origin main.
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/pusher" 2>/dev/null
( cd "$T/pusher" && git config user.email t@t && git config user.name t \
  && echo base > base.txt && git add base.txt && git commit -qm base && git push -q origin main )
git clone -q "$T/origin.git" "$T/alpha" 2>/dev/null
( cd "$T/alpha" && git config user.email t@t && git config user.name t )

push_main() { # <path-in-repo> ...  (reads file contents already written to "$T/pusher/<path>")
  ( cd "$T/pusher" && git add -A && git commit -qm "witness $*" && git push -q origin main )
  git -C "$T/origin.git" rev-parse main
}

mk_pr() { # <N> <path> <content>: PR N, cut from main as it is now, writing one file
  ( cd "$T/pusher" && git checkout -q -B "pr$1" main && mkdir -p "$(dirname "$2")" \
    && printf '%s\n' "$3" > "$2" && git add -A && git commit -qm "pr $1" \
    && git push -qf origin "HEAD:refs/pull/$1/head" && git checkout -q main )
}
mk_pr 11 src/b.js B
export GOVERN_POST_MERGE_SELECT=eval/labs/select.js

# the consuming CMD: records what it received. ${VAR-} (not ${VAR:-}) keeps a set-but-empty
# GOVERN_LABS_FILE distinguishable from an unset one.
LABLOG="$T/lablog.txt"; export LABLOG
LABSNIF="$T/labsnif.sh"; export LABSNIF
cat > "$LABSNIF" <<'SNIFF'
#!/usr/bin/env bash
{ printf 'labsfile=%s\n' "${GOVERN_LABS_FILE-<unset>}"
  # size at CMD time: the gate's EXIT trap deletes the temp dir, so the file is gone post-run.
  if [ -n "${GOVERN_LABS_FILE:-}" ]; then
    printf 'content=%s\n' "$(tr '\n' ' ' < "$GOVERN_LABS_FILE")"
    printf 'size=%s\n' "$(wc -c < "$GOVERN_LABS_FILE" | tr -d ' ')"
  fi
} >> "$LABLOG"
SNIFF
chmod +x "$LABSNIF"

rungate() { # -> sets GATE_RC and GATE_ERR (stderr+stdout of the gate)
  GATE_ERR="$(cd "$T" && env GOVERN_WS_ROOT="$T" GOVERN_POST_MERGE_CMD="$LABSNIF" \
    bash "$GATE" alpha "${GATE_PR:-11}" 2>&1 >/dev/null)"; GATE_RC=$?
}

# ── a. no selector in the merged checkout: empty GOVERN_LABS_FILE ────────────────────────────────
rungate
assert_eq "$GATE_RC" "0" "a. no selector: the gate passes"
assert_contains "$GATE_ERR" "PASS on the merged tree" "a. ...and reports the pass"
assert_contains "$(cat "$LABLOG")" "labsfile=<unset>" "a. ...and the CMD got NO GOVERN_LABS_FILE (full-suite fallback; unset, not set-empty)"

# ── b. selector present but failing: fallback to the full suite ──────────────────────────────────
mkdir -p "$T/pusher/eval/labs"
printf 'process.exit(1);\n' > "$T/pusher/eval/labs/select.js"
push_main eval/labs/select.js
rungate
assert_eq "$GATE_RC" "0" "b. a failing selector: the gate still passes"
assert_contains "$GATE_ERR" "failed; running the full check" "b. ...with the fallback note"
assert_eq "$(tail -1 "$LABLOG")" "labsfile=<unset>" "b. ...and the CMD got NO GOVERN_LABS_FILE"

# ── c. a working selector: its output is consumed, and the file list is what the merge changes ────
# main gained src/a.js after the PR was cut; the PR adds src/b.js. Only the PR's own file is a change.
cat > "$T/pusher/eval/labs/select.js" <<'SELECTOR'
const fs = require('fs');
const a = process.argv;
const changed = fs.readFileSync(a[a.indexOf('--changed') + 1], 'utf8')
  .split('\n').filter((s) => s && !s.startsWith('eval/'));
for (const f of changed) console.log('lab-' + f);
SELECTOR
( cd "$T/pusher" && mkdir -p src && echo A > src/a.js && git add -A && git commit -qm a \
  && git push -q origin main )
rungate
assert_eq "$GATE_RC" "0" "c. a working selector: the gate passes"
assert_contains "$GATE_ERR" "selected 1 test(s) with eval/labs/select.js" "c. ...and logs the selection"
assert_contains "$(grep '^labsfile=' "$LABLOG" | tail -1)" "govern-post-merge-check." "c. ...and the CMD got the selector's output FILE"
assert_contains "$(cat "$LABLOG")" "content=lab-src/b.js" "c. ...whose content is the selector's pick for the PR's own file"
assert_not_contains "$(cat "$LABLOG")" "lab-src/a.js" "c. ...and NOT the file main already had"

# ── d. a selector that selects nothing: the CMD gets an existing EMPTY file ──────────────────────
# The selector prints nothing: zero labs.
printf '// selects nothing\n' > "$T/pusher/eval/labs/select.js"
push_main eval/labs/select.js
rungate
assert_eq "$GATE_RC" "0" "d. a zero-selection merge: the gate passes"
labsline="$(grep '^labsfile=' "$LABLOG" | tail -1)"
assert_contains "$labsline" "govern-post-merge-check." "d. ...and GOVERN_LABS_FILE is SET to a file"
assert_contains "$(cat "$LABLOG")" "size=0" "d. ...and that file exists and is EMPTY (cheap sections skip)"

# rungate_as "<cmd>" [VAR=VAL ...]: the gate with an explicit check command and extra parent env.
rungate_as() { # -> sets GATE_RC and GATE_ERR
  local cmd="$1"; shift
  GATE_ERR="$(cd "$T" && env GOVERN_WS_ROOT="$T" GOVERN_POST_MERGE_CMD="$cmd" "$@" \
    bash "$GATE" alpha "${GATE_PR:-11}" 2>&1 >/dev/null)"; GATE_RC=$?
}
CACHE="$T/governor/.post-merge-cache"

# ── g. wsp_post_merge_cmd() REPLACES the global knob ──────────────────────────────────────────────
# When workspace.sh defines the function, its output for the repo IS the command and
# GOVERN_POST_MERGE_CMD is never consulted. The cache is off for every g/h run so each one proves
# the child really ran.
cp "$T/scripts/lib/workspace.sh" "$T/workspace.sh.bak"
cat >> "$T/scripts/lib/workspace.sh" <<'PER'
wsp_post_merge_cmd() { printf 'echo "perrepo repo=%s" >> "%s"' "$1" "$LABLOG"; }
PER
: > "$LABLOG"
rungate_as "echo global-knob-ran >> $LABLOG" GOVERN_POST_MERGE_CACHE=0
assert_eq "$GATE_RC" "0" "g. a wsp_post_merge_cmd workspace: the gate passes"
assert_contains "$(cat "$LABLOG")" "perrepo repo=alpha" "g. ...and the CMD was the function's output for the repo"
assert_not_contains "$(cat "$LABLOG")" "global-knob-ran" "g. ...NOT the GOVERN_POST_MERGE_CMD global knob"
cp "$T/workspace.sh.bak" "$T/scripts/lib/workspace.sh"

# ── h. child-env sanitization ──────────────────────────────────────────────────────────────────────
# The gate's own knobs were read from the parent env first; the CMD must see none of the session's.
SNIFFH="$T/sniffh.sh"
cat > "$SNIFFH" <<'HSNIFF'
#!/usr/bin/env bash
{ printf 'govern=%s\n' "${GOVERN_SOME_SESSION_KNOB-<unset>}"
  printf 'wsp=%s\n' "${WSP_SOME_SESSION_KNOB-<unset>}"
  printf 'aws=%s\n' "${AWS_SESSION_TOKEN-<unset>}"
  printf 'plain=%s\n' "${PLAIN_SESSION_VAR-<unset>}"
  printf 'labs=%s\n' "${GOVERN_LABS_FILE-<unset>}"
} >> "$LABLOG"
HSNIFF
chmod +x "$SNIFFH"
: > "$LABLOG"
rungate_as "$SNIFFH" GOVERN_POST_MERGE_CACHE=0 GOVERN_SOME_SESSION_KNOB=leak WSP_SOME_SESSION_KNOB=leak \
  AWS_SESSION_TOKEN=leak PLAIN_SESSION_VAR=keep GOVERN_GATE_ENV_STRIP=AWS_
assert_eq "$GATE_RC" "0" "h. a sanitized run: the gate passes"
assert_contains "$GATE_ERR" "sanitized gate child env" "h. ...and logs the sanitization"
assert_contains "$GATE_ERR" "AWS_|GOVERN_|WSP_" "h. ...naming the strip pattern with the extra prefix folded in"
assert_contains "$(cat "$LABLOG")" "govern=<unset>" "h. ...the child sees no GOVERN_ variable"
assert_contains "$(cat "$LABLOG")" "wsp=<unset>" "h. ...no WSP_ variable"
assert_contains "$(cat "$LABLOG")" "aws=<unset>" "h. ...and nothing under a GOVERN_GATE_ENV_STRIP prefix"
assert_contains "$(cat "$LABLOG")" "plain=keep" "h. ...while an unrelated variable survives"
assert_contains "$(cat "$LABLOG")" "labs=/" "h. ...while GOVERN_LABS_FILE (the selector ran in e) is still handed over"

# ── i. PASS cache ──────────────────────────────────────────────────────────────────────────────────
# A second resolve of the same PR on the same main meets the same merged tree. Every run is logged,
# only a PASS is reused, and any mismatch, expiry or corruption runs in full.
export GOVERN_POST_MERGE_CACHE=1   # assert.sh pins the cache off; this section is its own test
rm -rf "$CACHE"
: > "$LABLOG"
rungate
assert_eq "$GATE_RC" "0" "i. first run on a fresh record: the gate passes"
assert_contains "$GATE_ERR" "PASS on the merged tree" "i. ...by running the CMD"
assert_eq "$(grep -c '^labsfile=' "$LABLOG")" "1" "i. ...and the CMD ran exactly once"
if [ -s "$CACHE/alpha" ]; then
  echo "ok   - i. ...and the PASS was recorded for the repo"
else
  echo "FAIL - i. a PASS was not recorded in governor/.post-merge-cache/<repo>"; ASSERT_FAILS=$((ASSERT_FAILS+1))
fi
rungate
assert_eq "$GATE_RC" "0" "i. second run on the same tree: the gate passes"
assert_contains "$GATE_ERR" "reuse PASS" "i. ...by REUSING the recorded PASS"
assert_eq "$(grep -c '^labsfile=' "$LABLOG")" "1" "i. ...and the CMD did NOT run again"
rungate_as "$LABSNIF" GOVERN_POST_MERGE_CACHE=0
assert_contains "$GATE_ERR" "running GOVERN_POST_MERGE_CMD" "i. GOVERN_POST_MERGE_CACHE=0 runs the gate in full"
assert_eq "$(grep -c '^labsfile=' "$LABLOG")" "2" "i. ...and the CMD ran again"
DECOY="echo decoy-ran >> $LABLOG"
rungate_as "$DECOY"
assert_eq "$(grep -c decoy-ran "$LABLOG")" "1" "i. a changed check command runs the gate (the key hashes the command)"
rungate_as "$DECOY"
assert_eq "$(grep -c decoy-ran "$LABLOG")" "1" "i. ...and its PASS is recorded under ITS key (the next run reuses)"
awk '{ $3 = $3 - 9999; print }' "$CACHE/alpha" > "$T/aged" && cp "$T/aged" "$CACHE/alpha"
rungate_as "$DECOY" GOVERN_POST_MERGE_CACHE_TTL=1800
assert_contains "$GATE_ERR" "running GOVERN_POST_MERGE_CMD" "i. an expired record runs the gate in full"
assert_eq "$(grep -c decoy-ran "$LABLOG")" "2" "i. ...and the CMD ran"
printf 'garbage\n' > "$CACHE/alpha"
rungate_as "$DECOY"
assert_contains "$GATE_ERR" "running GOVERN_POST_MERGE_CMD" "i. a corrupt record runs the gate in full"
rm -rf "$CACHE"
rungate_as "exit 3"
assert_eq "$GATE_RC" "7" "i. a failing CMD fails the gate"
assert_eq "$(awk '{print NF, $4, $6}' "$CACHE/alpha")" "7 11 3" "i. ...and the run log records it: seven fields, the PR, the rc"
rungate_as "exit 3"
assert_eq "$GATE_RC" "7" "i. a recorded FAIL is never reused as a pass"
assert_eq "$(wc -l < "$CACHE/alpha" | tr -d ' ')" "2" "i. ...the command ran again and the log is append-only"

# The reuse decision keys on the SELECTED lab set, not the selector command: the same tree and
# command with an environment-driven selection change (a forced-full request) must run.
cat > "$T/pusher/eval/labs/select.js" <<'SELENV'
if (process.env.SEL_FORCE_FULL) process.exit(4);
console.log('lab-subset');
SELENV
( cd "$T/pusher" && git add -A && git commit -qm subset-selector && git push -q origin main )
SELKEY="echo keyed >> $LABLOG"
rm -rf "$CACHE"
: > "$LABLOG"
rungate_as "$SELKEY"
assert_eq "$(grep -c keyed "$LABLOG")" "1" "i. a subset selection runs the gate and records its PASS"
rungate_as "$SELKEY"
assert_eq "$(grep -c keyed "$LABLOG")" "1" "i. ...and the same subset selection reuses it"
rungate_as "$SELKEY" SEL_FORCE_FULL=1
assert_eq "$(grep -c keyed "$LABLOG")" "2" "i. the selector now yielding the full suite does NOT reuse the subset PASS"
rungate_as "$SELKEY" SEL_FORCE_FULL=1
assert_eq "$(grep -c keyed "$LABLOG")" "2" "i. ...and the full-suite PASS is reused under its own key"

# ── j. GOVERN_GATE_ENV_STRIP entry validation ──────────────────────────────────────────────────────
: > "$LABLOG"
rungate_as "$SNIFFH" GOVERN_POST_MERGE_CACHE=0 AWS_SESSION_TOKEN=leak PLAIN_SESSION_VAR=keep GOVERN_GATE_ENV_STRIP=AWS_,
assert_eq "$GATE_RC" "0" "j. a trailing comma in the strip list still runs the gate"
assert_contains "$(cat "$LABLOG")" "aws=<unset>" "j. ...and still strips the listed prefix"
assert_contains "$(cat "$LABLOG")" "plain=keep" "j. ...without matching every variable"
: > "$LABLOG"
rungate_as "$SNIFFH" GOVERN_POST_MERGE_CACHE=0 GOVERN_GATE_ENV_STRIP=A-B
assert_eq "$GATE_RC" "8" "j. a strip entry that is not a variable-name prefix refuses the gate"
assert_contains "$GATE_ERR" "'A-B'" "j. ...naming the offending value"
assert_eq "$(wc -c < "$LABLOG" | tr -d ' ')" "0" "j. ...and the CMD never ran"

# ── k. the selector runs under the sanitized child env ──────────────────────────────────────────────
# A selector that echoes the variable NAMES it received proves the strip: an ambient GOVERN_*/WSP_*
# variable (or one under a GOVERN_GATE_ENV_STRIP prefix) must not reach the selector, or
# the calling session could steer which labs the gate runs. The plain variable survives, and the
# selection matches a clean-env run.
ENVLOG="$T/envlog.txt"; export ENVLOG
cat > "$T/pusher/eval/labs/select.js" <<'SELECTOR'
const fs = require('fs');
fs.writeFileSync(process.env.ENVLOG, Object.keys(process.env).sort().join('\n') + '\n');
console.log('lab-envprobed');
SELECTOR
push_main eval/labs/select.js
: > "$LABLOG"; rm -f "$ENVLOG"
rungate_as "$LABSNIF" GOVERN_POST_MERGE_CACHE=0
assert_eq "$GATE_RC" "0" "k. a clean-env node selector run: the gate passes"
baseline="$(grep '^content=' "$LABLOG" | tail -1)"
assert_contains "$baseline" "lab-envprobed" "k. ...and the clean-env selection is the fixture's own"
: > "$LABLOG"; rm -f "$ENVLOG"
rungate_as "$LABSNIF" GOVERN_POST_MERGE_CACHE=0 GOVERN_SOME_SESSION_KNOB=decoy WSP_SOME_SESSION_KNOB=decoy \
  AWS_SESSION_TOKEN=decoy PLAIN_SESSION_VAR=keep GOVERN_GATE_ENV_STRIP=AWS_
assert_eq "$GATE_RC" "0" "k. a hostile-env node selector run: the gate passes"
assert_contains "$(cat "$LABLOG")" "$baseline" "k. ...and it selects the same labs as the clean-env run"
assert_contains "$(cat "$ENVLOG")" "PLAIN_SESSION_VAR" "k. ...and the node selector saw the plain variable"
assert_not_contains "$(cat "$ENVLOG")" "GOVERN_SOME_SESSION_KNOB" "k. ...and no GOVERN_ decoy reached the node selector"
assert_not_contains "$(cat "$ENVLOG")" "WSP_SOME_SESSION_KNOB" "k. ...nor a WSP_ decoy"
assert_not_contains "$(cat "$ENVLOG")" "AWS_SESSION_TOKEN" "k. ...nor a GOVERN_GATE_ENV_STRIP-prefix decoy"

# ── l. the tree the merge would produce ─────────────────────────────────────────────────────────────
export GOVERN_POST_MERGE_CACHE=0
: > "$LABLOG"
rungate_as "$LABSNIF" GOVERN_POST_MERGE_SELECT=
assert_eq "$(tail -1 "$LABLOG")" "labsfile=<unset>" "l. an empty GOVERN_POST_MERGE_SELECT runs the full check, whatever files the repo holds"

# Two changes to different files, each good alone: at most one of new-a and new-b may exist.
NOTBOTH='! { test -f new-a && test -f new-b; }'
mk_pr 21 new-a x
mk_pr 22 new-b x
GATE_PR=21 rungate_as "$NOTBOTH"; assert_eq "$GATE_RC" "0" "l. the first PR passes on top of main"
GATE_PR=22 rungate_as "$NOTBOTH"; assert_eq "$GATE_RC" "0" "l. the second PR passes on top of main too"
( cd "$T/pusher" && git merge -q --squash pr21 && git commit -qm "squash 21" && git push -q origin main ) >/dev/null 2>&1
GATE_PR=22 rungate_as "$NOTBOTH"
assert_eq "$GATE_RC" "7" "l. once the first is on main, the second fails: its merged tree has both"

( cd "$T/pusher" && git checkout -q -B pr23 main~1 && echo other > new-a && git add -A && git commit -qm conflict \
  && git push -qf origin HEAD:refs/pull/23/head && git checkout -q main )
GATE_PR=23 rungate_as "true"
assert_eq "$GATE_RC" "8" "l. a PR that conflicts with main has no merged tree: exit 8"
assert_contains "$GATE_ERR" "CONFLICTS" "l. ...and the refusal says so"
GATE_PR=99 rungate_as "true"
assert_eq "$GATE_RC" "8" "l. a PR head that cannot be fetched: exit 8"

mkdir -p "$T/oldgit"
cat > "$T/oldgit/git" <<OLD
#!/usr/bin/env bash
case " \$* " in *" --version "*) echo "git version 2.30.0"; exit 0 ;; *" merge-tree --write-tree "*) echo "usage: git merge-tree" >&2; exit 129 ;; esac
exec "$(command -v git)" "\$@"
OLD
chmod +x "$T/oldgit/git"
rungate_as "true" PATH="$T/oldgit:$PATH"
assert_eq "$GATE_RC" "8" "l. a git without merge-tree --write-tree refuses instead of merging unchecked"
assert_contains "$GATE_ERR" "git 2.38 or newer" "l. ...naming the version needed"
assert_contains "$GATE_ERR" "git version 2.30.0" "l. ...and the one installed"

assert_eq "$(git -C "$T/alpha" worktree list | wc -l | tr -d ' ')" "1" "l. no throwaway worktree is left behind"
assert_eq "$(git -C "$T/alpha" for-each-ref refs/shiploop refs/pull)" "" "l. ...no fetched PR ref either"
assert_eq "$(git -C "$T/alpha" status --porcelain)" "" "l. ...and the checkout itself is untouched"

assert_done
