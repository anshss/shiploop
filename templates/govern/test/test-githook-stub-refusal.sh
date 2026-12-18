#!/usr/bin/env bash
# lib/githooks.sh never copies the workspace's one-line .githooks stub into a sub-repo: a stub there
# runs the resolver through a path relative to itself that points nowhere, and every commit fails.
#   1. served beside templates/githooks/, the source is the full hook and the install matches it;
#   2. a lib copy with no githooks/ beside it, over a workspace whose .githooks/ holds full hooks,
#      falls back to those (a workspace scaffolded before the plugin served the hooks);
#   3. the same copy over a workspace whose .githooks/ holds the stubs: subrepo_hook_src prints
#      nothing and returns 1, both installers refuse with a message, the sub-repo's hooks are left
#      as they were, and the audit reports skip;
#   4. sourced from zsh, where BASH_SOURCE is unset, the installer refuses instead of installing the
#      stub (skipped when zsh is not installed).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
LIB="$DIR/../../lib/githooks.sh"
[ -f "$LIB" ] || { echo "SKIP: lib/githooks.sh not found"; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
stub() { printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/../scripts/lib/hub-resolve.sh" --run githooks/%s "$@"\n' "$1"; }
full() { printf '#!/usr/bin/env bash\n# wsp-lint-fix marker\n# the full %s hook\necho running %s\nexit 0\n' "$1" "$1"; }
mk_sub() { # <dir>: a sub-repo with a sentinel pre-existing prepare-commit-msg
  mkdir -p "$1" && git -C "$1" init -q && printf '#!/bin/sh\n# operator sentinel\n' > "$1/.git/hooks/prepare-commit-msg"
}

# A plugin-shaped tree (lib/ beside githooks/) and a bare lib copy (nothing beside it).
mkdir -p "$T/plugin/lib" "$T/plugin/githooks" "$T/copy/lib"
cp "$LIB" "$T/plugin/lib/githooks.sh"; cp "$LIB" "$T/copy/lib/githooks.sh"
for h in pre-commit prepare-commit-msg; do full "$h" > "$T/plugin/githooks/$h"; done

# Workspaces: one whose .githooks holds stubs (today's layout), one holding full hooks (older).
mkdir -p "$T/ws-stub/.githooks" "$T/ws-full/.githooks"
for h in pre-commit prepare-commit-msg; do stub "$h" > "$T/ws-stub/.githooks/$h"; full "$h" > "$T/ws-full/.githooks/$h"; done
mk_sub "$T/ws-stub/alpha"; mk_sub "$T/ws-full/alpha"; mk_sub "$T/ws-stub/beta"

# ── 1. served from the plugin ──
out="$(bash -c 'source "$1"; subrepo_hook_src "$2" prepare-commit-msg' _ "$T/plugin/lib/githooks.sh" "$T/ws-stub")"
assert_eq "$out" "$T/plugin/lib/../githooks/prepare-commit-msg" "1. beside templates/githooks/, the source is the plugin's full hook"
bash -c 'source "$1"; install_subrepo_attribution_hook "$2" "$2/beta"' _ "$T/plugin/lib/githooks.sh" "$T/ws-stub" >/dev/null 2>&1
assert_eq "$(cmp -s "$T/plugin/githooks/prepare-commit-msg" "$T/ws-stub/beta/.git/hooks/prepare-commit-msg" && echo same || echo differs)" "same" \
  "1. the install copies the full hook"

# ── 2. an older workspace's full hooks still serve as the fallback ──
out="$(bash -c 'source "$1"; subrepo_hook_src "$2" pre-commit' _ "$T/copy/lib/githooks.sh" "$T/ws-full")"
assert_eq "$out" "$T/ws-full/.githooks/pre-commit" "2. no githooks/ beside the lib: the workspace's full hook is the source"

# ── 3. the stub is refused ──
out="$(bash -c 'source "$1"; subrepo_hook_src "$2" pre-commit; echo "rc=$?"' _ "$T/copy/lib/githooks.sh" "$T/ws-stub")"
assert_eq "$out" "rc=1" "3. only a stub to offer: no source printed, rc 1"
err="$(bash -c 'source "$1"; install_subrepo_attribution_hook "$2" "$2/alpha"; echo "rc=$?"' _ "$T/copy/lib/githooks.sh" "$T/ws-stub" 2>&1)"
assert_contains "$err" "rc=1" "3. the attribution installer refuses"
assert_contains "$err" "one-line prepare-commit-msg stub" "3. and says why"
assert_contains "$(cat "$T/ws-stub/alpha/.git/hooks/prepare-commit-msg")" "operator sentinel" "3. the sub-repo's hook is left as it was"
err="$(bash -c 'source "$1"; install_subrepo_pre_commit_hook "$2" "$2/alpha"; echo "rc=$?"' _ "$T/copy/lib/githooks.sh" "$T/ws-stub" 2>&1)"
assert_contains "$err" "rc=1" "3. the pre-commit installer refuses"
assert_eq "$([ -e "$T/ws-stub/alpha/.git/hooks/pre-commit" ] && echo present || echo absent)" "absent" "3. no pre-commit stub is written"
assert_eq "$(bash -c 'source "$1"; audit_subrepo_hooks "$2" "$2/alpha"' _ "$T/copy/lib/githooks.sh" "$T/ws-stub" | tr '\n' ' ')" \
  "prepare-commit-msg skip pre-commit skip " "3. the audit has nothing to compare against: skip, never match"

# ── 4. sourced from zsh ──
if command -v zsh >/dev/null 2>&1; then
  mk_sub "$T/ws-stub/gamma"
  err="$(cd "$T/ws-stub" && zsh -c 'source "$1"; install_subrepo_attribution_hook "$2" "$2/gamma"; echo "rc=$?"' _ "$T/plugin/lib/githooks.sh" "$T/ws-stub" 2>&1)"
  assert_contains "$err" "rc=1" "4. from zsh the installer refuses instead of copying the stub"
  assert_contains "$(cat "$T/ws-stub/gamma/.git/hooks/prepare-commit-msg")" "operator sentinel" "4. and leaves the sub-repo's hook as it was"
else
  echo "note: zsh not installed, case 4 not run"
fi

assert_done
