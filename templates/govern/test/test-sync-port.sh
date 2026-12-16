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
#   4. One override, ported cleanly → --prepare cuts the branch and writes the porter's context;
#      --finish opens ONE PR whose diff is exactly that override's file; nothing is merged.
#   5. Fail-closed, each filing an escalation, opening NO PR: the porter leaks a forbidden identity
#      string, changes a file that is no override, commits nothing, or leaves uncommitted work;
#      --abandon files one; a repeat for the same branch bumps Last-seen instead of a new entry.
#   6. The hub's hash manifest is regenerated in-branch when the port touches a mechanism file, left
#      alone when it does not, and named in the PR body when status is unclassifiable.
#   7. Access posture: direct-access → same-repo PR; fork → cross-repo PR; plain-clone → `gh repo
#      fork` + cross-repo PR; unknown permission → degrades to direct.
#   8. An open or merged PR for the same overrides is not ported again; a held lock exits 0.
#   9. sync-port.sh spawns no headless `claude`.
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
GOVERN_META_REPO_SLUG="acme/shiploop"
wsp_repo_slug() { case "\$1" in shiploop) printf '%s' "\$GOVERN_META_REPO_SLUG";; *) printf '%s/%s' "\$GITHUB_ORG" "\$1";; esac; }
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
  case "${MECH_STUB:-}" in
    mech)
      mkdir -p "$T/tools"
      printf '#!/usr/bin/env bash\n[ "$1" = "--list-mechanism-files" ] && printf "govern/spawn-worker.sh\\tscripts/govern/spawn-worker.sh\\n"\nexit 0\n' > "$T/scaffold.sh"
      printf '#!/usr/bin/env bash\nprintf "regenerated-manifest\\n"\n' > "$T/tools/gen-mechanism-hashes.sh"
      chmod +x "$T/scaffold.sh" "$T/tools/gen-mechanism-hashes.sh" ;;
    nomech)
      printf '#!/usr/bin/env bash\n[ "$1" = "--list-mechanism-files" ] && printf "govern/some-other.sh\\tscripts/govern/some-other.sh\\n"\nexit 0\n' > "$T/scaffold.sh"
      chmod +x "$T/scaffold.sh" ;;
  esac
  git -C "$T" init -q; git -C "$T" config user.email t@t; git -C "$T" config user.name t
  git -C "$T" add -A; git -C "$T" commit -qm "init hub"
  git init --bare -q "$TBARE"
  git -C "$T" remote add origin "$TBARE"
  git -C "$T" push -q origin HEAD:main
  git -C "$T" fetch -q origin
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

# The porter: a few git commands in the hub clone, on the branch --prepare cut.
porter_commit() { # <s> <line> [file]
  local f="${3:-$1/hub/templates/$REL}"
  printf '%s\n' "$2" >> "$f"
  git -C "$1/hub" add -A; git -C "$1/hub" commit -qm "port: stub change"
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
s="$(new_case)"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN sp "$s" --dry-run)"; rc=$?
assert_eq "$rc" "0" "3. --dry-run → exit 0"
assert_contains "$out" "DRY RUN" "3. announces DRY RUN"
assert_contains "$out" "$REL" "3. lists the override"
assert_not_contains "$(git -C "$s/hub" branch --list 'sync-auto-*')" "sync-auto" "3. dry-run cuts NO branch"
assert_eq "$([ -s "$s/gh-rec.txt" ] && echo yes || echo no)" "no" "3. dry-run opens nothing"

# ── 4. one override → a PR containing only that change ──────────────────────────────────────────
s="$(new_case)"
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN prepare "$s")"; rc=$?
assert_eq "$rc" "0" "4. --prepare → exit 0"
ctx="$(printf '%s\n' "$out" | sed -n 's/^PORTER_CONTEXT=//p')"
br="$(printf '%s\n' "$out" | sed -n 's/^BRANCH=//p')"
assert_eq "$([ -f "$ctx" ] && echo yes || echo no)" "yes" "4. --prepare writes the porter context"
ctxbody="$(cat "$ctx" 2>/dev/null)"
assert_contains "$ctxbody" "template porting subagent" "4. context carries the porter instructions"
assert_contains "$ctxbody" "$s/harness/.shiploop/overrides/$REL" "4. context names the override"
assert_contains "$ctxbody" "acmeorg" "4. context lists the forbidden identity strings"
assert_eq "$(git -C "$s/hub" branch --show-current)" "$br" "4. hub clone is on the cut branch"
porter_commit "$s" 'echo "local improvement"'
out="$(STUB_ORIGIN=acme/shiploop STUB_PERM=ADMIN sp "$s" --finish)"; rc=$?
rec="$(cat "$s/gh-rec.txt")"
assert_eq "$rc" "0" "4. --finish → exit 0"
assert_contains "$out" "pull/7" "4. prints the PR url"
assert_contains "$rec" "create --repo acme/shiploop" "4. PR targets the hub"
assert_eq "$(git -C "$s/hub" diff --name-only origin/main...$br)" "templates/$REL" "4. the branch changes only the override's file"
assert_not_contains "$rec" "pr merge" "4. nothing merged"
assert_eq "$(git -C "$s/hub" branch --show-current)" "main" "4. hub clone restored to main after the PR"
assert_eq "$(open_escalations "$s")" "0" "4. no escalation filed"

# ── 5. fail-closed gates ────────────────────────────────────────────────────────────────────────
gate_case() { # <label> <expected-text> <porter-fn>
  local s out
  s="$(new_case)"; prepare "$s" >/dev/null
  "$3" "$s"
  out="$(sp "$s" --finish)"; local rc=$?
  assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "$1: --finish fails closed"
  assert_contains "$out" "$2" "$1: reason surfaced"
  assert_not_contains "$(cat "$s/gh-rec.txt")" "create" "$1: no PR opened"
  assert_eq "$(open_escalations "$s")" "1" "$1: one escalation filed"
  assert_eq "$(git -C "$s/hub" branch --show-current)" "main" "$1: hub clone restored to main"
}
p_leak() { porter_commit "$1" 'echo "deploy for acmeorg"'; }
p_stray() { porter_commit "$1" 'echo stray' "$1/hub/templates/govern/other.sh"; porter_commit "$1" 'echo "x"'; }
p_nothing() { :; }
p_dirty() { porter_commit "$1" 'echo ok'; printf 'x\n' >> "$1/hub/templates/govern/other.sh"; }
gate_case "5a leak"     "FORBIDDEN identity" p_leak
gate_case "5b stray"    "not one of the overrides" p_stray
gate_case "5c nothing"  "committed NOTHING" p_nothing
gate_case "5d dirty"    "UNCOMMITTED" p_dirty

s="$(new_case)"; prepare "$s" >/dev/null
printf 'echo "bad syntax' >> "$s/hub/templates/$REL"; git -C "$s/hub" add -A; git -C "$s/hub" commit -qm bad
out="$(sp "$s" --finish)"; rc=$?
assert_contains "$out" "ESCALATED" "5e bash -n failure escalates"
assert_eq "$(grep -c "bash -n" "$s/harness/governor/escalations.md")" "1" "5e escalation names bash -n"

s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(SCAFFOLD_CMD=/usr/bin/false sp "$s" --finish)"; rc=$?
assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "5f scaffold failure fails closed"
assert_not_contains "$(cat "$s/gh-rec.txt")" "create" "5f scaffold failure opens no PR"

s="$(new_case)"; prepare "$s" >/dev/null
out="$(sp "$s" --abandon "the override is entangled with a repo name")"; rc=$?
assert_eq "$([ "$rc" -ne 0 ] && echo nonzero || echo zero)" "nonzero" "5g --abandon exits non-zero"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "entangled with a repo name" "5g --abandon files the reason"
assert_eq "$(git -C "$s/hub" branch --show-current)" "main" "5g --abandon restores the hub clone"
out="$(sp "$s" --abandon "second")"
assert_eq "$(open_escalations "$s")" "1" "5h a repeat for the same branch dedups to one entry"
assert_contains "$(cat "$s/harness/governor/escalations.md")" "Last-seen" "5h the repeat bumps Last-seen"

# ── 6. hash manifest regen ──────────────────────────────────────────────────────────────────────
s="$(MECH_STUB=mech new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(sp "$s" --finish)"; rc=$?
assert_eq "$rc" "0" "6. mechanism port → exit 0"
br="$(ls "$s/hub/.git/refs/heads" | grep '^sync-auto')"
assert_eq "$(git -C "$s/hub" show "$br:templates/lib/mechanism-hashes.txt" 2>/dev/null)" "regenerated-manifest" "6. manifest regenerated in-branch"
s="$(MECH_STUB=nomech new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(sp "$s" --finish)"
br="$(ls "$s/hub/.git/refs/heads" | grep '^sync-auto')"
assert_eq "$(git -C "$s/hub" show "$br:templates/lib/mechanism-hashes.txt" 2>/dev/null | wc -l | tr -d ' ')" "0" "6. non-mechanism port leaves the manifest alone"
s="$(new_case)"; prepare "$s" >/dev/null; porter_commit "$s" 'echo ok'
out="$(sp "$s" --finish)"
assert_contains "$(cat "$s/gh-rec.txt")" "Manifest regen required" "6. unclassifiable → the PR body names the regen"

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

assert_done
