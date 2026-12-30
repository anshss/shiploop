#!/usr/bin/env bash
# Hermetic regression for /shiploop:push's machinery (sync-port.sh): a workspace's overrides of plugin
# files go upstream through --prepare, a porter SUBAGENT (played here by a few git commands), and
# --finish.
#
# Contract under test:
#   1. GOVERN_UPSTREAM_HARNESS_REPO empty → inert (exit 0, "feature off").
#   2. No override, or only overrides identical to the hub's file → nothing to port; the identical
#      one is removed by --prepare and kept by --dry-run.
#   3. --dry-run prints the plan, cuts no branch, opens nothing.
#   4. One override, ported cleanly → --prepare cuts the branch in a worktree of its own and writes
#      the porter's context;
#      --finish opens ONE PR whose diff is exactly that override's file; nothing is merged.
#   5. Fail-closed, each filing an escalation, opening NO PR: the porter leaks a forbidden identity
#      string (in a line of any commit, or in a commit message), changes a file that is no override, commits nothing, or leaves uncommitted work;
#      --abandon files one; a repeat for the same branch bumps Last-seen instead of a new entry.
#   6. The branch carries only the override's file: no hash manifest is regenerated or named.
#   7. Access posture: direct-access → same-repo PR; fork → cross-repo PR; plain-clone → `gh repo
#      fork` + cross-repo PR; unknown permission → degrades to direct.
#   8. An open or merged PR for the same overrides is not ported again; a held lock exits 0.
#   9. sync-port.sh spawns no headless `claude`.
#  10. The hub clone's checkout (branch, index, files, uncommitted and untracked work) is
#      byte-identical after a refusal, a failed gate, an abandon and a success. Every sandbox's clone
#      is dirty and on a branch of its own.
#  11. Overrides are compared with the published origin/main, never with the clone's files.
#  12. A branch that already holds a port is never overwritten; an untouched leftover is reused.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
TOOL="$(cd "$DIR/.." && pwd)/sync-port.sh"
PORTER_PROMPT="$GOVERN_PROMPTS_DIR/sync-porter-prompt.md"
[ -f "$PORTER_PROMPT" ] || { echo "SKIP: porter prompt missing at $PORTER_PROMPT" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
[ -f "$DIR/../../lib/hub-resolve.sh" ] || [ -f "$DIR/../../scripts/lib/hub-resolve.sh" ] || { echo "SKIP: hub-resolve.sh not beside the govern scripts" >&2; exit 77; }

assert_not_contains() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then
    printf 'FAIL - %s\n       [%s] unexpectedly found\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT
REL="govern/spawn-worker.sh"

# A workspace (harness repo with one override) and a hub clone with a bare origin.
mk_sandbox() {
  local s; s="$(mktemp -d "$ROOT/case.XXXXXX")"
  local H="$s/harness" T="$s/hub" TBARE="$s/hub.git"
  {
  mkdir -p "$H/scripts/govern" "$H/scripts/lib" "$H/governor" "$H/queue" "$H/.shiploop/overrides/govern"
  mkdir -p "$T/templates/govern/test" "$T/templates/lib"
  cat > "$H/scripts/lib/workspace.sh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
META_ROOT="\${META_ROOT:-$H}"
META_NAME="acmeproduct"
ROOT_PM="npm"
GITHUB_ORG="AcmeOrg"
REPOS=(alpha web)
GOVERN_MERGE_REPOS="alpha shiploop"
GOVERN_UPSTREAM_HARNESS_REPO="${UPSTREAM_KNOB-shiploop}"
GOVERN_UPSTREAM_HARNESS_DIR="$T"
SUITE_META_REPO_SLUG="acme/shiploop"
wsp_repo_slug() { case "\$1" in shiploop) printf '%s' "\$SUITE_META_REPO_SLUG";; *) printf '%s/%s' "\$GITHUB_ORG" "\$1";; esac; }
wsp_repo_localdir() { case "\$1" in shiploop) printf '%s' "$T";; *) printf '%s/%s' "\$META_ROOT" "\$1";; esac; }
wsp_is_merge_repo() { local r="\$1" a; for a in \$GOVERN_MERGE_REPOS; do [ "\$r" = "\$a" ] && return 0; done; return 1; }
EOF
  printf '# Escalations\n\n## Open\n' > "$H/governor/escalations.md"
  printf '# tickets\n' > "$H/queue/tickets.md"
  git -C "$H" init -q; git -C "$H" config user.email t@t; git -C "$H" config user.name t
  git -C "$H" add -A; git -C "$H" commit -qm init
  printf 'echo run\n' > "$T/templates/$REL"
  printf '#!/usr/bin/env bash\nMETA_NAME="__META_NAME__"\nGITHUB_ORG="__GITHUB_ORG__"\nREPOS=(__REPOS__)\n' > "$T/templates/lib/workspace.sh"
  printf 'echo assert\n' > "$T/templates/govern/test/assert.sh"
  printf 'echo other\n' > "$T/templates/govern/other.sh"
  git -C "$T" init -q; git -C "$T" config user.email t@t; git -C "$T" config user.name t
  git -C "$T" add -A; git -C "$T" commit -qm "init hub"
  git init --bare -q "$TBARE"
  git -C "$T" remote add origin "$TBARE"
  git -C "$T" push -q origin HEAD:main
  git -C "$T" fetch -q origin
  git -C "$T" checkout -q -b somebodys-work
  printf 'echo unfinished\n' >> "$T/templates/govern/other.sh"
  printf 'echo staged\n' > "$T/templates/govern/staged.sh"; git -C "$T" add templates/govern/staged.sh
  printf 'echo untracked\n' > "$T/templates/govern/untracked.sh"
  if [ "${NO_OVERRIDE:-0}" != "1" ]; then
    printf 'echo run\necho local improvement\n' > "$H/.shiploop/overrides/$REL"
  fi
  } >/dev/null 2>&1
  printf '%s\n' "$s"
}

mk_gh_stub() { cat > "$1" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view")
    jq -n --arg o "${STUB_ORIGIN:-}" --arg p "${STUB_PARENT:-}" --arg v "${STUB_PERM:-}" \
      '{nameWithOwner:$o, parent:(if $p=="" then null else {nameWithOwner:$p} end), viewerPermission:$v}' ;;
  "repo fork") printf 'fork %s\n' "$*" >> "$STUB_REC" ;;
  "pr create") printf 'create %s\n' "$*" >> "$STUB_REC"
               echo "https://github.com/${STUB_PARENT:-${STUB_ORIGIN:-acme/shiploop}}/pull/7" ;;
  "pr list")   case "$*" in *"--state merged"*) echo "${STUB_MERGED:-}" ;; *"--state open"*) echo "${STUB_OPEN:-}" ;; esac ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$1"; }

sp() { # <sandbox> <args...>  (env STUB_* passes through)
  local s="$1"; shift
  GOVERN_WS_ROOT="$s/harness" \
  GOVERN_TEMPLATE_REPO_DIR="$s/hub" \
  GOVERN_NO_PUSH=1 \
  GOVERN_SYNC_PORTER_PROMPT="$PORTER_PROMPT" \
  GOVERN_SCAFFOLD_TEST_CMD="${SCAFFOLD_CMD:-/usr/bin/true}" \
  GOVERN_GH_BIN="$s/gh.sh" \
  STUB_REC="$s/gh-rec.txt" \
  bash "$TOOL" "$@" 2>&1
}

new_case() { local s; s="$(mk_sandbox)"; mk_gh_stub "$s/gh.sh"; : > "$s/gh-rec.txt"; printf '%s\n' "$s"; }

# The port's worktree, from the state file. Falls back to the hub clone so that no git command below
# can ever run in the directory the test was started from.
wt() {
  local w; w="$(sed -n 's/^WORKTREE=//p' "$1/harness/logs/govern/sync-port/port-state" 2>/dev/null)"
  printf '%s\n' "${w:-$1/hub}"
}
# The porter: a few git commands in the worktree, on the branch --prepare cut.
porter_commit() { # <s> <line> [path under templates/] [commit message]
  local w; w="$(wt "$1")"
  printf '%s\n' "$2" >> "$w/templates/${3:-$REL}"
  git -C "$w" add -A; git -C "$w" commit -qm "${4:-port: stub change}"
}
# Everything a person would notice changing in the hub clone: branch, HEAD, index, status and the
# bytes of every file.
snap() {
  git -C "$1/hub" branch --show-current; git -C "$1/hub" rev-parse HEAD
  git -C "$1/hub" ls-files -s; git -C "$1/hub" status --porcelain
  (cd "$1/hub" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do printf '%s ' "$f"; git hash-object --no-filters "$f"; done)
}
# Publish one more commit on the hub's main from a second clone; the hub clone does not know of it.
publish() { # <s> <path under templates/> <content>
  { git clone -q -b main "$1/hub.git" "$1/other"
    printf '%s\n' "$3" > "$1/other/templates/$2"
    git -C "$1/other" -c user.email=t@t -c user.name=t commit -qam "publish"
    git -C "$1/other" push -q origin HEAD:main; rm -rf "$1/other"; } >/dev/null 2>&1
}
prepare() { sp "$1" --prepare; }
open_escalations() { grep -c '^### #' "$1/harness/governor/escalations.md"; }

# ── 1. knob empty → inert ───────────────────────────────────────────────────────────────────────
s="$(UPSTREAM_KNOB="" new_case)"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "1. no upstream knob → exit 0"
assert_contains "$out" "feature off" "1. says feature off"

# ── 2. nothing to port ──────────────────────────────────────────────────────────────────────────
s="$(NO_OVERRIDE=1 new_case)"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "2. no override → exit 0"
assert_contains "$out" "nothing to port" "2. no override → nothing to port"

s="$(new_case)"
printf 'echo run\n' > "$s/harness/.shiploop/overrides/$REL"
out="$(sp "$s" --dry-run)"
assert_eq "$([ -f "$s/harness/.shiploop/overrides/$REL" ] && echo kept || echo gone)" "kept" "2. --dry-run keeps an override equal to the hub's file"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "2. identical override → exit 0"
assert_contains "$out" "nothing to port" "2. identical override → nothing to port"
assert_eq "$([ -f "$s/harness/.shiploop/overrides/$REL" ] && echo kept || echo gone)" "gone" "2. --prepare removes an override equal to the hub's file"
assert_not_contains "$(git -C "$s/hub" branch --list 'sync-auto-*')" "sync-auto" "2. no branch cut"

# ── 3. --dry-run ────────────────────────────────────────────────────────────────────────────────
s="$(new_case)"; before="$(snap "$s")"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN sp "$s" --dry-run)"; rc=$?
assert_eq "$(snap "$s")" "$before" "3. --dry-run leaves the hub clone byte-identical"
assert_eq "$rc" "0" "3. --dry-run → exit 0"
assert_contains "$out" "DRY RUN" "3. announces DRY RUN"
assert_contains "$out" "$REL" "3. lists the override"
assert_not_contains "$(git -C "$s/hub" branch --list 'sync-auto-*')" "sync-auto" "3. dry-run cuts NO branch"
assert_eq "$([ -s "$s/gh-rec.txt" ] && echo yes || echo no)" "no" "3. dry-run opens nothing"

# ── 4. one override → a PR containing only that change ──────────────────────────────────────────
s="$(new_case)"; before="$(snap "$s")"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN prepare "$s")"; rc=$?
assert_eq "$rc" "0" "4. --prepare → exit 0"
ctx="$(printf '%s\n' "$out" | sed -n 's/^PORTER_CONTEXT=//p')"
br="$(printf '%s\n' "$out" | sed -n 's/^BRANCH=//p')"
assert_eq "$([ -f "$ctx" ] && echo yes || echo no)" "yes" "4. --prepare writes the porter context"
ctxbody="$(cat "$ctx" 2>/dev/null)"
assert_contains "$ctxbody" "template porting subagent" "4. context carries the porter instructions"
assert_contains "$ctxbody" "$s/harness/.shiploop/overrides/$REL" "4. context names the override"
assert_contains "$ctxbody" "acmeorg" "4. context lists the forbidden identity strings"
w="$(wt "$s")"
assert_contains "$w" "/logs/govern/sync-port/port-" "4. the state file records the port's own worktree"
assert_eq "$(git -C "$w" branch --show-current)" "$br" "4. the worktree is on the cut branch"
assert_contains "$ctxbody" "$w/templates/$REL" "4. context points the porter at the worktree"
assert_not_contains "$ctxbody" "$s/hub/" "4. context gives the porter no path in the hub clone"
assert_eq "$(snap "$s")" "$before" "4. --prepare leaves the dirty hub clone byte-identical"
porter_commit "$s" 'echo "local improvement"'
out="$(GOVERN_TEMPLATE_DIR="$s/nowhere" STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN sp "$s" --finish)"; rc=$?
rec="$(cat "$s/gh-rec.txt")"
assert_eq "$rc" "0" "4. --finish → exit 0"
assert_contains "$out" "pull/7" "4. prints the PR url"
assert_contains "$rec" "create --repo acme/shiploop" "4. PR targets the hub"
assert_eq "$(git -C "$s/hub" diff --name-only origin/main...$br)" "templates/$REL" "4. the branch changes only the override's file"
assert_not_contains "$rec" "pr merge" "4. nothing merged"
assert_eq "$(snap "$s")" "$before" "4. a finished port leaves the hub clone byte-identical"
assert_eq "$([ -e "$w" ] && echo kept || echo gone)" "gone" "4. the worktree is removed after the PR opens"
assert_eq "$(git -C "$s/hub" worktree list | wc -l | tr -d ' ')" "1" "4. no worktree record is left behind"
assert_eq "$(open_escalations "$s")" "0" "4. no escalation filed"

# ── 5. fail-closed gates ────────────────────────────────────────────────────────────────────────
gate_case() { # <label> <expected-text> <porter-fn>
  local s out before w
  s="$(new_case)"; before="$(snap "$s")"; prepare "$s" >/dev/null; w="$(wt "$s")"
  "$3" "$s"
  out="$(sp "$s" --finish)"; local rc=$?
  assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "$1: --finish fails closed"
  assert_contains "$out" "$2" "$1: reason surfaced"
  assert_not_contains "$(cat "$s/gh-rec.txt")" "create" "$1: no PR opened"
  assert_eq "$(open_escalations "$s")" "1" "$1: one escalation filed"
  assert_eq "$(snap "$s")" "$before" "$1: hub clone byte-identical"
  assert_eq "$([ -d "$w" ] && [ "$w" != "$s/hub" ] && echo kept || echo gone)" "kept" "$1: the worktree is kept"
  assert_contains "$(cat "$s/harness/governor/escalations.md")" "$w" "$1: the escalation names the worktree"
}
p_leak() { porter_commit "$1" 'echo "deploy for acmeorg"'; }
p_stray() { porter_commit "$1" 'echo stray' govern/other.sh; porter_commit "$1" 'echo "x"'; }
p_nothing() { :; }
p_dirty() { porter_commit "$1" 'echo ok'; printf 'x\n' >> "$(wt "$1")/templates/govern/other.sh"; }
p_leak_underscore() { porter_commit "$1" 'ACMEORG_TOKEN=1'; }
p_leak_message() { porter_commit "$1" 'echo ok' "$REL" "port: from the AcmeOrg workspace"; }
p_leak_undone() { # leaked in the first commit, gone from the final diff, published all the same
  local w; w="$(wt "$1")"
  porter_commit "$1" 'echo acmeorg'
  printf 'echo run\necho clean\n' > "$w/templates/$REL"; git -C "$w" commit -qam "port: clean up"
}
gate_case "5a leak"     "FORBIDDEN identity" p_leak
gate_case "5a2 leak beside an underscore" "FORBIDDEN identity" p_leak_underscore
gate_case "5a3 leak in a commit message"  "FORBIDDEN identity" p_leak_message
gate_case "5a4 leak in an earlier commit" "FORBIDDEN identity" p_leak_undone
gate_case "5b stray"    "not one of the overrides" p_stray
gate_case "5c nothing"  "committed NOTHING" p_nothing
gate_case "5d dirty"    "UNCOMMITTED" p_dirty

s="$(new_case)"; prepare "$s" >/dev/null
porter_commit "$s" 'echo "bad syntax'
out="$(sp "$s" --finish)"; rc=$?
assert_contains "$out" "ESCALATED" "5e bash -n failure escalates"
assert_eq "$(grep -c "bash -n" "$s/harness/governor/escalations.md")" "1" "5e escalation names bash -n"

s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(SCAFFOLD_CMD=/usr/bin/false sp "$s" --finish)"; rc=$?
assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "5f scaffold failure fails closed"
assert_not_contains "$(cat "$s/gh-rec.txt")" "create" "5f scaffold failure opens no PR"

s="$(new_case)"; before="$(snap "$s")"; prepare "$s" >/dev/null
out="$(sp "$s" --abandon "the override is entangled with a repo name")"; rc=$?
assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "5g --abandon exits non-zero"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "entangled with a repo name" "5g --abandon files the reason"
assert_eq "$(snap "$s")" "$before" "5g --abandon leaves the hub clone byte-identical"
out="$(sp "$s" --abandon "second")"
assert_eq "$(open_escalations "$s")" "1" "5h a repeat for the same branch dedups to one entry"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "Last-seen" "5h the repeat bumps Last-seen"

# ── 6. no hash manifest in the PR ────────────────────────────────────────────────────────────────
s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(sp "$s" --finish)"; rc=$?
assert_eq "$rc" "0" "6. a port finishes"
br="$(ls "$s/hub/.git/refs/heads" | grep '^sync-auto')"
assert_eq "$(git -C "$s/hub" diff --name-only origin/main "$br" 2>/dev/null)" "templates/$REL" "6. the branch carries only the override's file, no manifest"
assert_not_contains "$(cat "$s/gh-rec.txt")" "Manifest regen" "6. the PR body names no manifest regen"

# ── 7. access posture ───────────────────────────────────────────────────────────────────────────
posture() { # <label> <origin> <parent> <perm>
  local s; s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
  STUB_ORIGIN="$2" STUB_PARENT="$3" STUB_PERM="$4" _GOVERN_OWN_LOGIN=adopter sp "$s" --finish >/dev/null
  LAST_REC="$(cat "$s/gh-rec.txt")"
}
posture A anshss/shiploop "" ADMIN
assert_contains "$LAST_REC" "create --repo anshss/shiploop" "7A direct: PR targets the hub"
assert_contains "$LAST_REC" "head sync-auto" "7A direct: bare head"
assert_not_contains "$LAST_REC" ":sync-auto" "7A direct: no owner prefix"
assert_not_contains "$LAST_REC" "fork " "7A direct: no fork"
posture B adopter/shiploop anshss/shiploop ADMIN
assert_contains "$LAST_REC" "create --repo anshss/shiploop" "7B fork: PR targets the parent"
assert_contains "$LAST_REC" "head adopter:sync-auto" "7B fork: cross-repo head"
posture C anshss/shiploop "" READ
assert_contains "$LAST_REC" "fork repo fork anshss/shiploop --clone=false" "7C plain-clone: forks"
assert_contains "$LAST_REC" "head adopter:sync-auto" "7C plain-clone: cross-repo head"
posture D anshss/shiploop "" ""
assert_not_contains "$LAST_REC" "fork " "7D unknown permission never forks"
assert_contains "$LAST_REC" "head sync-auto" "7D degrades to a direct PR"

# ── 8. open / merged PR, lock ───────────────────────────────────────────────────────────────────
s="$(new_case)"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN STUB_OPEN=31 sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "8. open PR → exit 0"
assert_contains "$out" "#31" "8. names the open PR"
assert_not_contains "$(git -C "$s/hub" branch --list 'sync-auto-*')" "sync-auto" "8. open PR → no branch cut"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN STUB_MERGED=32 sp "$s" --prepare)"
assert_contains "$out" "#32" "8. merged PR is named"
assert_contains "$out" "already merged" "8. merged PR → not ported again"
mkdir -p "$s/lock"; printf '%s\n' "$$" > "$s/lock/holder"
out="$(GOVERN_SYNC_PORT_LOCK="$s/lock" sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "8. lock held → exit 0"
assert_contains "$out" "held by another run" "8. lock held → says so"
assert_not_contains "$(git -C "$s/hub" branch --list 'sync-auto-*')" "sync-auto" "8. lock held → no branch cut"

# ── 9. no headless claude ───────────────────────────────────────────────────────────────────────
assert_eq "$(grep -cE 'claude -p|CLAUDE_BIN|--permission-mode' "$TOOL")" "0" "9. sync-port.sh spawns no headless claude"

# ── 11. the comparison reads the published hub ──────────────────────────────────────────────────
s="$(new_case)"; publish "$s" "$REL" "$(cat "$s/harness/.shiploop/overrides/$REL")"
out="$(sp "$s" --dry-run)"
assert_contains "$out" "nothing to port" "11. --dry-run fetches, so it sees the override is already published"
out="$(sp "$s" --prepare)"
assert_eq "$([ -f "$s/harness/.shiploop/overrides/$REL" ] && echo kept || echo gone)" "gone" "11. an override equal to origin/main is removed though the clone is behind"

s="$(new_case)"; cp "$s/harness/.shiploop/overrides/$REL" "$s/hub/templates/$REL"
out="$(sp "$s" --prepare)"
assert_eq "$([ -f "$s/harness/.shiploop/overrides/$REL" ] && echo kept || echo gone)" "kept" "11. an override equal only to the clone's edited file is kept"
assert_contains "$out" "PORTER_CONTEXT=" "11. and it is ported"

s="$(new_case)"; before="$(snap "$s")"; mv "$s/hub.git" "$s/gone.git"
out="$(sp "$s" --dry-run)"; rc=$?
assert_eq "$rc:$(open_escalations "$s")" "1:0" "11. --dry-run without a reachable origin fails and files nothing"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc:$(open_escalations "$s")" "1:1" "11. --prepare without a reachable origin escalates"
assert_eq "$(snap "$s")" "$before" "11. that refusal leaves the hub clone byte-identical"

# ── 12. an existing branch ──────────────────────────────────────────────────────────────────────
s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo by hand'
w="$(wt "$s")"; tip="$(git -C "$w" rev-parse HEAD)"; br="$(git -C "$w" branch --show-current)"
rm -f "$s/harness/logs/govern/sync-port/port-state"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "12. a branch with commits stops --prepare cleanly"
assert_eq "$(git -C "$s/hub" rev-parse "$br")" "$tip" "12. its commits are kept"
assert_contains "$out" "$br" "12. names the branch"
assert_contains "$out" "--finish" "12. says how to continue"
assert_not_contains "$out" "PORTER_CONTEXT=" "12. hands out no porter context"
git -C "$s/hub" worktree remove --force "$w" 2>/dev/null
out="$(sp "$s" --prepare)"
assert_eq "$(git -C "$(wt "$s")" rev-parse HEAD)" "$tip" "12. a removed worktree comes back with the commits"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN sp "$s" --finish)"; rc=$?
assert_eq "$rc" "0" "12. --finish continues from the state it wrote"
assert_contains "$(cat "$s/gh-rec.txt")" "create --repo acme/shiploop" "12. and opens the PR"

s="$(new_case)"; prepare "$s" >/dev/null; w="$(wt "$s")"; printf 'echo half\n' >> "$w/templates/$REL"
out="$(sp "$s" --prepare)"
assert_contains "$out" "uncommitted changes" "12. uncommitted work in the worktree stops --prepare too"
assert_contains "$(cat "$w/templates/$REL")" "echo half" "12. and is kept"

s="$(new_case)"; prepare "$s" >/dev/null; w="$(wt "$s")"
publish "$s" govern/other.sh 'echo newer'
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc:$(wt "$s")" "0:$w" "12. an untouched leftover worktree is reused"
assert_contains "$out" "PORTER_CONTEXT=" "12. and handed to the porter"
assert_eq "$(cat "$w/templates/govern/other.sh")" "echo newer" "12. after being brought up to origin/main"
rm -rf "$w"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "0" "12. a worktree folder deleted by hand does not block the next run"
assert_eq "$([ -f "$w/templates/$REL" ] && echo yes || echo no)" "yes" "12. it is checked out again"

# The branch sits in the hub clone itself, with nothing committed on it: that checkout is not ours.
s="$(new_case)"; prepare "$s" >/dev/null; w="$(wt "$s")"; br="$(git -C "$w" branch --show-current)"
git -C "$s/hub" worktree remove --force "$w" 2>/dev/null
git -C "$s/hub" symbolic-ref HEAD "refs/heads/$br"; before="$(snap "$s")"
out="$(sp "$s" --prepare)"; rc=$?
assert_eq "$rc" "1" "12. a branch checked out in the hub clone itself is refused"
assert_contains "$out" "not the port's own worktree" "12. and says why"
assert_eq "$(snap "$s")" "$before" "12. that refusal leaves the hub clone byte-identical"

assert_done
