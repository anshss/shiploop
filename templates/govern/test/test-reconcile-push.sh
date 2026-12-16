#!/usr/bin/env bash
# Regression for /shiploop:push — locks the invariants the command
# depends on but doesn't own itself (sync-templates.sh does the work; this test verifies it honors
# the mirror filter).
#
# Contract:
#   2. Drift on a mirrored mechanism script → sync-templates --check exit 3.
#   3. workspace.sh-only change → NOT surfaced as drift (config sink filtered).
#   4. package.json-only change → NOT surfaced as drift (workspace-specific).
#   (sync-port.sh's own contract, which no longer reads drift, is test-sync-port.sh.)
#
# Every heavy dep is stubbed via the script's env seams.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

SYNCTPL="$(cd "$DIR/.." && pwd)/sync-templates.sh"

assert_not_contains() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then
    printf 'FAIL - %s\n       [%s] unexpectedly found\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

ROOT="$(mktemp -d)"; trap 'rm -rf "$ROOT"' EXIT

# Build a sandbox mirroring test-sync-port.sh's shape.
# Pass "" as arg1 for the inert (no-upstream) case; unset/no-arg → default upstream.
mk_sandbox() { # <upstream-repo-value>
  local upstream_val="${1-shiploop}"
  local s; s="$(mktemp -d "$ROOT/case.XXXXXX")"
  local H="$s/harness" T="$s/templates" TBARE="$s/templates.git"
  {
  mkdir -p "$H/scripts/govern" "$H/scripts/lib" "$H/governor" "$H/queue"
  mkdir -p "$T/templates/govern/test" "$T/templates/lib"

  cat > "$H/scripts/lib/workspace.sh" <<EOF
#!/usr/bin/env bash
set -uo pipefail
META_ROOT="\${META_ROOT:-$H}"
META_NAME="acmeproduct"
ROOT_PM="npm"
GITHUB_ORG="AcmeOrg"
REPOS=(alpha web)
GOVERN_MERGE_REPOS="alpha"
GOVERN_UPSTREAM_HARNESS_REPO="$upstream_val"
GOVERN_UPSTREAM_HARNESS_DIR="$T"
GOVERN_META_REPO_SLUG="acme/shiploop"
wsp_repo_slug() { case "\$1" in shiploop) printf '%s' "\$GOVERN_META_REPO_SLUG";; *) printf '%s/%s' "\$GITHUB_ORG" "\$1";; esac; }
wsp_repo_localdir() { case "\$1" in shiploop) printf '%s' "$T";; *) printf '%s/%s' "\$META_ROOT" "\$1";; esac; }
wsp_is_merge_repo() { local r="\$1" a; for a in \$GOVERN_MERGE_REPOS; do [ "\$r" = "\$a" ] && return 0; done; return 1; }
EOF
  printf 'echo run\n' > "$H/scripts/govern/spawn-worker.sh"
  printf '# marker placeholder\n' > "$H/scripts/govern/.templates-synced-at"
  printf '# Escalations\n\n## Open\n' > "$H/governor/escalations.md"
  printf '# tickets\n' > "$H/queue/tickets.md"
  # Also seed package.json + a git-tracked marker file so we can create workspace-only drift.
  printf '{"name":"acme","scripts":{}}\n' > "$H/package.json"
  git -C "$H" init -q; git -C "$H" config user.email t@t; git -C "$H" config user.name t
  git -C "$H" add -A; git -C "$H" commit -qm init
  local BASE; BASE="$(git -C "$H" rev-parse HEAD)"

  # Template counterparts.
  printf 'echo run\n' > "$T/templates/govern/spawn-worker.sh"
  printf '#!/usr/bin/env bash\nMETA_NAME="__META_NAME__"\nGITHUB_ORG="__GITHUB_ORG__"\nREPOS=(__REPOS__)\n' > "$T/templates/lib/workspace.sh"
  printf 'echo assert\n' > "$T/templates/govern/test/assert.sh"
  git -C "$T" init -q; git -C "$T" config user.email t@t; git -C "$T" config user.name t
  git -C "$T" add -A; git -C "$T" commit -qm "init templates"
  git init --bare -q "$TBARE"
  git -C "$T" remote add origin "$TBARE"
  git -C "$T" push -q origin HEAD:main
  git -C "$T" fetch -q origin

  # Marker at BASE.
  GOVERN_DIR="$H/scripts/govern" GOVERN_SYNC_MARKER="$H/scripts/govern/.templates-synced-at" \
    GOVERN_TEMPLATE_DIR="$T/templates/govern" \
    bash "$SYNCTPL" --mark "$BASE"
  git -C "$H" add -A; git -C "$H" commit -qm "mark base"
  } >/dev/null 2>&1
  printf '%s\n' "$s"
}

tool_env() { # <sandbox>
  local s="$1" H="$s/harness" T="$s/templates"
  export GOVERN_WS_ROOT="$H"
  export GOVERN_DIR="$H/scripts/govern"
  export GOVERN_SYNC_MARKER="$H/scripts/govern/.templates-synced-at"
  export GOVERN_TEMPLATE_DIR="$T/templates/govern"
  export GOVERN_TEMPLATE_REPO_DIR="$T"
  export GOVERN_NO_PUSH=1
}

mk_merge_stub() { cat > "$1" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$2"
exit 0
EOF
chmod +x "$1"; }

# ── Case 2: drift on a MIRRORED file → sync-templates reports drift ────────
s="$(mk_sandbox)"
printf 'echo v2\n' >> "$s/harness/scripts/govern/spawn-worker.sh"
git -C "$s/harness" add -A; git -C "$s/harness" commit -qm "feat: improve spawn-worker"
out="$( tool_env "$s"; bash "$SYNCTPL" --check 2>&1 )"; rc=$?
assert_eq "$rc" "3" "2. mirrored drift → sync-templates exit 3"
assert_contains "$out" "improve spawn-worker" "2. drift lists the commit subject"

# ── Case 3: workspace.sh-only change → NOT surfaced as drift ────────────────
s="$(mk_sandbox)"
printf '# operator custom var\nMY_KNOB="secret"\n' >> "$s/harness/scripts/lib/workspace.sh"
git -C "$s/harness" add -A; git -C "$s/harness" commit -qm "chore(workspace): operator knob"
out="$( tool_env "$s"; bash "$SYNCTPL" --check 2>&1 )"; rc=$?
assert_eq "$rc" "0" "3. workspace.sh change → NOT drift (exit 0)"
assert_contains "$out" "in sync" "3. reports still-in-sync"
files="$( tool_env "$s"; bash "$SYNCTPL" --files 2>&1 )"
assert_not_contains "$files" "workspace.sh" "3. workspace.sh never listed in --files"

# ── Case 4: package.json-only change → NOT surfaced as drift ────────────────
# (package.json has NO template counterpart — the template is generated fresh
# each time, no mirror file. Workspace-specific by design.)
s="$(mk_sandbox)"
printf '{"name":"acme","scripts":{"custom":"echo hi"}}\n' > "$s/harness/package.json"
git -C "$s/harness" add -A; git -C "$s/harness" commit -qm "chore: operator script"
out="$( tool_env "$s"; bash "$SYNCTPL" --check 2>&1 )"; rc=$?
assert_eq "$rc" "0" "4. package.json change → NOT drift (exit 0)"

assert_done
