#!/usr/bin/env bash
# scaffold.sh — deterministic scaffolder for shiploop.
#
# Extracted from commands/setup.md so the agent no longer performs mechanical
# file copies. The command still owns the interview + detection; this script
# owns the byte-level file operations that must be idempotent and reproducible.
#
# Usage (fresh scaffold):
#   scaffold.sh \
#     --workspace-dir /path/to/workspace \
#     --pm npm \
#     --org my-github-org \
#     --repos "api:3080:npm run dev,console:3000:pnpm dev,site::" \
#     --merge-allowlist "api" \
#     --worktree-base '$HOME/code/workspace.wt' \
#     [--profile thin|full] [--name <workspace-name>] [--autonomy observe|pr-only|auto] \
#     [--project-file <file>] [--no-claude-section] \
#     --git-init \
#     --verify \
#     --yes
#
# --profile picks the install profile written into workspace.sh (templates/lib/profile.sh): thin
# (the default for a new workspace) or full. On an existing workspace it defaults to the profile its
# workspace.sh already names (none named = full), so a refresh never changes it. --name names the
# workspace (package.json, README, CLAUDE.md); the default is the one repo's name when there is
# exactly one, else the folder name.
#
# --org may be empty or left out: a repo with no remote has none, and everything but opening a PR
# works without it. --autonomy is the trust-ladder rung written into workspace.sh (default pr-only;
# a rewrite of an existing workspace.sh keeps the org and rung it already has unless a flag says
# otherwise). --project-file holds the "This project" text, put between the two marker comments of
# the root CLAUDE.md when nothing is there yet. A folder that already has a CLAUDE.md of its own gets
# a shiploop section at its end, between the same markers; --no-claude-section leaves the file alone.
#
# Usage (refresh one component in place):
#   scaffold.sh --workspace-dir . --component githooks
#
# A workspace holds config and data, never a copy of a mechanism file: the plugin serves every
# mechanism script, hook, agent and command (templates/lib/hub-resolve.sh, hooks/hooks.json). What
# this script writes is scripts/lib/workspace.sh (the config), scripts/lib/hub-resolve.sh (the
# bootstrap resolver every npm script and git hook runs through), one-line .githooks stubs (git
# needs a file on disk), the seeds, and package.json keys that run through the resolver. A
# workspace scaffolded before that holds copies; templates/migration/migrate.sh retires them once.
#
# Components: workspace-sh, bootstrap, githooks, workflows, rules, seeds, readme, gitignore,
#             package-json, settings, all
#   merge-tier (additive, idempotent, safe on an existing workspace, what /update runs):
#             settings-merge, package-json-merge, workspace-sh-merge, config-merge
#
# The script is IDEMPOTENT: re-running it never clobbers scripts/lib/workspace.sh (the ONE file
# holding per-workspace customization). Seed files (queue/, CLAUDE.md, governor/preferences.md)
# are never overwritten if present.

set -euo pipefail

# ── Resolve templates directory (dual-mode: plugin OR legacy clone) ──────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATES_DIR=""

# ── Hub version (VERSION file at hub root — the update-channel anchor) ──────
# Read it lazily; not every code path needs it. --version + the stamp file both
# use hub_version(). If the file is missing (very old hub clone), fall back to
# "unknown" so the script still runs.
hub_version() {
  if [ -f "$SCRIPT_DIR/VERSION" ]; then
    awk 'NF && $0 !~ /^#/ {print $1; exit}' "$SCRIPT_DIR/VERSION"
  else
    echo unknown
  fi
}

# ── Defaults ────────────────────────────────────────────────────────────────
WORKSPACE_DIR=""
PM="npm"
PM_EXPLICIT=0          # --pm given? if not, hydrate_from_workspace_sh may override the default
ORG=""
ORG_EXPLICIT=0         # --org given? an empty value counts: "no remote" is an answer
AUTONOMY=""            # observe | pr-only | auto; resolved by autonomy_rung when no flag is given
PROJECT_FILE=""        # --project-file: the "This project" text for the root CLAUDE.md
CLAUDE_SECTION=1       # 0 = --no-claude-section: an existing CLAUDE.md gets no shiploop section
REPOS_SPEC=""
MERGE_ALLOWLIST=""
WORKTREE_BASE=""
COMPONENT="all"
COMPONENT_EXPLICIT=0
DO_GIT_INIT=0
DO_VERIFY=0
YES=0
VERBOSE=0
DIFF_ONLY=0
PROFILE=""             # thin | full; resolved after the workspace dir is known (see --profile)
SEEDED_CLAUDE=0        # this run wrote CLAUDE.md where there was none: a new workspace
WS_NAME=""             # --name; resolved lazily by workspace_name
SKIP_SUBREPO_HOOKS=0   # wrap.sh sets this: it must not mutate the moved sub-repo's
                       # .git/hooks before its byte-identical rollback point retires.

usage() {
  awk 'NR > 1 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"
  exit 2
}

log()   { printf '── %s\n' "$*" >&2; }
info()  { printf '   %s\n' "$*" >&2; }
warn()  { printf '!! %s\n' "$*" >&2; }
die()   { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ── Parse flags ─────────────────────────────────────────────────────────────
while [ "$#" -gt 0 ]; do
  case "$1" in
    --workspace-dir)     WORKSPACE_DIR="$2"; shift 2 ;;
    --pm)                PM="$2"; PM_EXPLICIT=1; shift 2 ;;
    --org)               ORG="$2"; ORG_EXPLICIT=1; shift 2 ;;
    --autonomy)          AUTONOMY="$2"; shift 2 ;;
    --project-file)      PROJECT_FILE="$2"; shift 2 ;;
    --no-claude-section) CLAUDE_SECTION=0; shift ;;
    --repos)             REPOS_SPEC="$2"; shift 2 ;;
    --merge-allowlist)   MERGE_ALLOWLIST="$2"; shift 2 ;;
    --worktree-base)     WORKTREE_BASE="$2"; shift 2 ;;
    --templates)         TEMPLATES_DIR="$2"; shift 2 ;;
    --component)         COMPONENT="$2"; COMPONENT_EXPLICIT=1; shift 2 ;;
    --git-init)          DO_GIT_INIT=1; shift ;;
    --verify)            DO_VERIFY=1; shift ;;
    --yes|-y)            YES=1; shift ;;
    --verbose|-v)        VERBOSE=1; shift ;;
    --diff-only)         DIFF_ONLY=1; shift ;;
    --skip-subrepo-hooks) SKIP_SUBREPO_HOOKS=1; shift ;;
    --profile)           PROFILE="$2"; shift 2 ;;
    --name)              WS_NAME="$2"; shift 2 ;;
    --version)           hub_version; exit 0 ;;
    -h|--help)           usage ;;
    *)                   die "unknown flag: $1 (see --help)" ;;
  esac
done

case "$AUTONOMY" in ""|observe|pr-only|auto) ;; *) die "--autonomy must be observe|pr-only|auto (got: $AUTONOMY)" ;; esac
if [ -n "$PROJECT_FILE" ]; then
  # Absolute before the cd into the workspace below.
  case "$PROJECT_FILE" in /*) ;; *) PROJECT_FILE="$PWD/$PROJECT_FILE" ;; esac
  [ -f "$PROJECT_FILE" ] || die "--project-file does not exist: $PROJECT_FILE"
fi

# ── Resolve templates ───────────────────────────────────────────────────────
if [ -z "$TEMPLATES_DIR" ]; then
  if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && [ -d "$CLAUDE_PLUGIN_ROOT/templates" ]; then
    TEMPLATES_DIR="$CLAUDE_PLUGIN_ROOT/templates"
  elif [ -d "$SCRIPT_DIR/templates" ]; then
    TEMPLATES_DIR="$SCRIPT_DIR/templates"
  else
    die "cannot locate templates/ — pass --templates or set CLAUDE_PLUGIN_ROOT"
  fi
fi
[ -d "$TEMPLATES_DIR" ] || die "templates dir does not exist: $TEMPLATES_DIR"
T="$TEMPLATES_DIR"

# The one-line stub each .githooks/<hook> holds: git runs a file on disk, the resolver serves the
# hook from the plugin. Relative to the stub, so it works in the main checkout and in every
# worktree of the workspace.
GITHOOKS="pre-commit pre-push prepare-commit-msg"
githook_stub() { # <hook>
  printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/../scripts/lib/hub-resolve.sh" --run githooks/%s "$@"\n' "$1"
}

# ── Read-only mode detection ────────────────────────────────────────────────
# --verify or --diff-only, standalone (no fresh-scaffold flags), against an
# already-scaffolded workspace: skip the writer phase entirely and only run
# the verification checks. Fresh-scaffold flags = --org, --repos, or an
# explicit --component (any of these means "you're writing something").
VERIFY_ONLY=0
if { [ "$DO_VERIFY" -eq 1 ] || [ "$DIFF_ONLY" -eq 1 ]; } \
   && [ -z "$ORG" ] && [ -z "$REPOS_SPEC" ] && [ "$COMPONENT_EXPLICIT" -eq 0 ]; then
  VERIFY_ONLY=1
fi

# ── Validate workspace ──────────────────────────────────────────────────────
# In read-only mode, default WORKSPACE_DIR to the current dir so an operator
# can just run `scaffold.sh --verify` from inside their scaffolded workspace.
if [ -z "$WORKSPACE_DIR" ]; then
  if [ "$VERIFY_ONLY" -eq 1 ]; then
    WORKSPACE_DIR="$(pwd)"
  else
    die "--workspace-dir is required"
  fi
fi
mkdir -p "$WORKSPACE_DIR"
WORKSPACE_DIR="$(cd "$WORKSPACE_DIR" && pwd)"
cd "$WORKSPACE_DIR"

case "$PM" in npm|pnpm|yarn|bun) ;; *) die "--pm must be npm|pnpm|yarn|bun (got: $PM)" ;; esac

# Was this folder a workspace before this run? Read before any component writes workspace.sh.
NEW_WORKSPACE=1
if [ -f scripts/lib/workspace.sh ]; then NEW_WORKSPACE=0; fi

# ── Install profile ─────────────────────────────────────────────────────────
# The profile an existing workspace.sh names (thin | full; a workspace.sh with no SHIPLOOP_PROFILE
# line is full), read before any component writes, so a refresh of an existing workspace keeps its
# profile and only a brand-new one gets thin.
profile_of_workspace_sh() {
  local v
  v="$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?SHIPLOOP_PROFILE=["'"'"']?(\$\{SHIPLOOP_PROFILE:-)?([a-z]+).*/\3/p' scripts/lib/workspace.sh 2>/dev/null | tail -1)"
  case "$v" in thin|full) printf '%s\n' "$v" ;; *) printf 'full\n' ;; esac
}
if [ -z "$PROFILE" ]; then
  if [ -f scripts/lib/workspace.sh ]; then PROFILE="$(profile_of_workspace_sh)"; else PROFILE="thin"; fi
fi
case "$PROFILE" in thin|full) ;; *) die "--profile must be thin|full (got: $PROFILE)" ;; esac

# ── Parse repos spec: "name:port:cmd,name:port:cmd" ─────────────────────────
declare -a REPO_NAMES=()
declare -a REPO_PORTS=()
declare -a REPO_CMDS=()

if [ -n "$REPOS_SPEC" ]; then
  # Split by comma, then by first two colons (cmd may contain colons).
  IFS=',' read -r -a _entries <<<"$REPOS_SPEC"
  for entry in "${_entries[@]}"; do
    [ -n "$entry" ] || continue
    _name="${entry%%:*}"; _rest="${entry#*:}"
    if [ "$_rest" = "$entry" ]; then
      # no colon → just a name
      REPO_NAMES+=("$_name"); REPO_PORTS+=(""); REPO_CMDS+=("")
      continue
    fi
    _port="${_rest%%:*}"; _cmd="${_rest#*:}"
    if [ "$_cmd" = "$_rest" ]; then _cmd=""; fi
    REPO_NAMES+=("$_name")
    REPO_PORTS+=("$_port")
    REPO_CMDS+=("$_cmd")
  done
fi

# ── Hydrate repo/PM facts from an existing workspace.sh ─────────────────────
# The config components (readme, gitignore, package-json-merge) need REPO_NAMES +
# PM to render accurate content. A fresh scaffold passes --repos/--pm; /shiploop:update
# passes NEITHER, because the operator's answers already live in scripts/lib/workspace.sh.
# Without this, an update-driven README/gitignore would render the default PM ("npm") and
# a generic repo list — the exact defect ticket #4 records. Read the real values instead.
#
# Sourced in a SUBSHELL so workspace.sh's exports (GOVERN_*, set -u interactions) can
# never leak into the scaffolder's own environment; only the printed fields come back.
hydrate_from_workspace_sh() {
  [ "${#REPO_NAMES[@]}" -eq 0 ] || return 0        # explicit --repos always wins
  [ -f scripts/lib/workspace.sh ] || return 0
  local hydrated
  hydrated="$(
    # shellcheck disable=SC1091
    . scripts/lib/workspace.sh >/dev/null 2>&1 || exit 0
    printf 'PM\t%s\n' "${ROOT_PM:-}"
    # `${REPOS[@]+...}` keeps this safe under `set -u` when workspace.sh is a stub
    # that never defines the array (a half-scaffolded or hand-trimmed workspace).
    for j in ${REPOS[@]+"${!REPOS[@]}"}; do
      printf 'REPO\t%s\t%s\t%s\n' "${REPOS[$j]}" "${REPO_PORTS[$j]:-}" "${REPO_CMDS[$j]:-}"
    done
  )" || return 0
  local kind a b c
  while IFS=$'\t' read -r kind a b c; do
    case "$kind" in
      # Reject un-substituted placeholders. A workspace.sh copied straight from the
      # template (a half-finished scaffold, or someone restoring the raw template) still
      # reads REPOS=(__REPOS__), and taking that literally minted a bogus `dev:__REPOS__`
      # npm script. Treat any __X__ value as "no answer recorded" and skip it.
      PM)   case "$a" in ''|*__*__*) ;; *) [ "$PM_EXPLICIT" -eq 0 ] && PM="$a" ;; esac ;;
      REPO) case "$a" in ''|*__*__*) ;; *) REPO_NAMES+=("$a"); REPO_PORTS+=("$b"); REPO_CMDS+=("$c") ;; esac ;;
    esac
  done <<<"$hydrated"
  [ "${#REPO_NAMES[@]}" -gt 0 ] && [ "$VERBOSE" -eq 1 ] && \
    info "hydrated ${#REPO_NAMES[@]} repo(s) + pm=$PM from scripts/lib/workspace.sh"
  return 0
}

# workspace_name: what the workspace is called in package.json, README.md and the CLAUDE.md seed:
# --name, else the META_NAME an existing workspace.sh records, else the one repo's name when there is
# exactly one, else the folder name. A single repo names its workspace, never an outer folder that
# only holds it.
workspace_name() {
  if [ -n "$WS_NAME" ]; then printf '%s\n' "$WS_NAME"; return 0; fi
  local v=""
  if [ -f scripts/lib/workspace.sh ]; then
    v="$(. scripts/lib/workspace.sh >/dev/null 2>&1 || exit 0; printf '%s' "${META_NAME:-}")"
    case "$v" in ''|*__*__*) v="" ;; esac
  fi
  if [ -z "$v" ]; then
    hydrate_from_workspace_sh
    if [ "${#REPO_NAMES[@]}" -eq 1 ]; then v="${REPO_NAMES[0]}"; else v="$(basename "$WORKSPACE_DIR")"; fi
  fi
  printf '%s\n' "$v"
}

# resolve_worktree_base — the WORKTREE_BASE value actually in effect for this workspace.
# component_settings/component_settings_merge need it to know whether the worktree base sits
# outside the workspace root (needs an additionalDirectories grant) even on `/shiploop:update`,
# which never passes --worktree-base and never re-runs the interview. Priority: an explicit
# --worktree-base flag > the value already written into the workspace's OWN
# scripts/lib/workspace.sh (the only place an existing fleet's answer still lives) > the same
# default_worktree_base that component_workspace_sh would write on a truly fresh scaffold.
resolve_worktree_base() {
  if [ -n "$WORKTREE_BASE" ]; then printf '%s\n' "$WORKTREE_BASE"; return 0; fi
  if [ -f scripts/lib/workspace.sh ]; then
    local v
    v="$(. scripts/lib/workspace.sh >/dev/null 2>&1 || exit 0; printf '%s' "${WORKTREE_BASE:-}")"
    case "$v" in ''|*__*__*) ;; *) printf '%s\n' "$v"; return 0 ;; esac
  fi
  default_worktree_base
}

# default_worktree_base: `.wt/` under the workspace root, or
# $SHIPLOOP_WORKTREE_HOME/<workspace folder>.wt when that is set.
default_worktree_base() {
  if [ -n "${SHIPLOOP_WORKTREE_HOME:-}" ]; then
    printf '%s\n' "${SHIPLOOP_WORKTREE_HOME%/}/$(basename "$WORKSPACE_DIR").wt"
  else
    printf '%s\n' "$WORKSPACE_DIR/.wt"
  fi
}

# wt_base_outside_root — true (0) when <wt_base> is NOT the workspace root or under it.
wt_base_outside_root() { # <wt_base> <root>
  case "$1" in "$2"|"$2"/*) return 1 ;; *) return 0 ;; esac
}

# linked_subrepo_dirs: the physical path of every sub-repo that is a symlink (a repo installed
# beside its workspace), one per line. Claude Code resolves symlinks before its working-directory
# check, so without a grant a session at the workspace root can neither Read nor Edit a linked
# repo's files. A sub-repo that is a real directory needs no grant and prints nothing.
linked_subrepo_dirs() {
  local r
  hydrate_from_workspace_sh
  for r in ${REPO_NAMES[@]+"${REPO_NAMES[@]}"}; do
    [ -n "$r" ] && [ -L "$WORKSPACE_DIR/$r" ] && [ -d "$WORKSPACE_DIR/$r" ] || continue
    (cd -P "$WORKSPACE_DIR/$r" 2>/dev/null && pwd -P) || true
  done
  return 0
}

# github_org: the org in effect: --org when it was given (empty included), else the one an existing
# workspace.sh records, else empty.
github_org() {
  local v="$ORG"
  if [ "$ORG_EXPLICIT" -eq 0 ] && [ -f scripts/lib/workspace.sh ]; then
    v="$(. scripts/lib/workspace.sh >/dev/null 2>&1 || exit 0; printf '%s' "${GITHUB_ORG:-}")"
    case "$v" in *__*__*) v="" ;; esac
  fi
  printf '%s\n' "$v"
}

# autonomy_rung: the rung to write: --autonomy, else the one an existing workspace.sh names (none
# named = auto, which is how the merge gate reads such a file), else pr-only for a new workspace.
# Read from the file's text, never by sourcing it: an exported GOVERN_AUTONOMY would win there.
autonomy_rung() {
  local v
  if [ -n "$AUTONOMY" ]; then printf '%s\n' "$AUTONOMY"; return 0; fi
  if [ ! -f scripts/lib/workspace.sh ]; then printf 'pr-only\n'; return 0; fi
  v="$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?GOVERN_AUTONOMY=["'"'"']?(\$\{GOVERN_AUTONOMY:-)?([a-z-]+).*/\3/p' scripts/lib/workspace.sh 2>/dev/null | tail -1)"
  case "$v" in observe|pr-only|auto) printf '%s\n' "$v" ;; *) printf 'auto\n' ;; esac
}

# ── Component implementations ───────────────────────────────────────────────

component_dirs() {
  mkdir -p scripts/lib governor .worktrees .claude .githooks queue
  touch .worktrees/.gitkeep
}

component_workspace_sh() {
  log "component: workspace.sh (config file)"

  [ "${#REPO_NAMES[@]}" -gt 0 ] || die "--repos required (at least one)"

  # Default: inside the workspace root (gitignored `.wt/`), so a worker's Read/Write/Edit there
  # is covered by the workspace's own working-directory grant with no trust step. $WORKSPACE_DIR
  # is already resolved absolute (line ~137), so this is safe to embed directly, unlike the old
  # sibling default it replaces.
  local wt_base="${WORKTREE_BASE:-$(default_worktree_base)}"
  local meta_name; meta_name="$(workspace_name)"
  local org; org="$(github_org)"
  local rung; rung="$(autonomy_rung)"
  if [ "$ORG_EXPLICIT" -eq 0 ] && [ -n "$org" ]; then
    info "kept GITHUB_ORG=\"$org\" from the existing workspace.sh (--org \"\" clears it)"
  fi
  [ -n "$org" ] || info "no GitHub org (no repo has a remote yet): a worker cannot open a PR until one does"

  # Build quoted arrays for placeholders.
  local repos_join=""; local cmds_join=""; local ports_join=""
  local i
  for i in "${!REPO_NAMES[@]}"; do
    repos_join+="${REPO_NAMES[$i]} "
    cmds_join+="\"${REPO_CMDS[$i]}\" "
    if [ -z "${REPO_PORTS[$i]}" ]; then
      ports_join+='"" '
    else
      ports_join+="${REPO_PORTS[$i]} "
    fi
  done
  repos_join="${repos_join% }"
  cmds_join="${cmds_join% }"
  ports_join="${ports_join% }"

  if [ -f scripts/lib/workspace.sh ] && [ "$YES" -eq 0 ]; then
    warn "scripts/lib/workspace.sh already exists — refusing to overwrite (pass --yes to force)"
    return 0
  fi

  # Substitute placeholders.
  local content; content="$(cat "$T/lib/workspace.sh")"
  content="${content//__META_NAME__/$meta_name}"
  content="${content//__GITHUB_ORG__/$org}"
  content="${content//__REPOS__/$repos_join}"
  content="${content//__REPO_CMDS__/$cmds_join}"
  content="${content//__REPO_PORTS__/$ports_join}"
  content="${content//__WORKTREE_BASE__/$wt_base}"
  content="${content//__GOVERN_MERGE_REPOS__/$MERGE_ALLOWLIST}"
  content="${content//__SHIPLOOP_PROFILE__/$PROFILE}"
  content="${content//__GOVERN_AUTONOMY__/$rung}"
  # Set ROOT_PM (line: ROOT_PM="npm").
  content="$(printf '%s\n' "$content" | sed -E "s|^ROOT_PM=\".*\"|ROOT_PM=\"$PM\"|")"

  printf '%s\n' "$content" > scripts/lib/workspace.sh
  chmod 644 scripts/lib/workspace.sh
  info "wrote scripts/lib/workspace.sh"

}

# component_bootstrap: scripts/lib/hub-resolve.sh, the workspace's one copy of a mechanism file.
# Every npm script and git hook stub runs `bash scripts/lib/hub-resolve.sh --run <path>`, and the
# resolver finds the plugin from there, so it must sit in the workspace itself. Refreshed to the
# plugin's copy on every run.
component_bootstrap() {
  log "component: bootstrap resolver (scripts/lib/hub-resolve.sh)"
  mkdir -p scripts/lib
  if ! cmp -s "$T/lib/hub-resolve.sh" scripts/lib/hub-resolve.sh; then
    cp "$T/lib/hub-resolve.sh" scripts/lib/hub-resolve.sh
    info "wrote scripts/lib/hub-resolve.sh"
  fi
  return 0
}

# root_active_hooks: "<hook>\t<path>" for every hook git runs for the workspace root today that
# pointing core.hooksPath at .githooks would switch off. Nothing when it already points there, when
# the root is not a repo of its own, or for a file identical to the plugin's own hook. A
# core.hooksPath set outside this repo's config is not looked at.
root_active_hooks() {
  local hp dir h
  [ -d .git ] || return 0
  hp="$(git config --local --get core.hooksPath 2>/dev/null || true)"
  case "${hp%/}" in
    .githooks|./.githooks|"$WORKSPACE_DIR/.githooks") return 0 ;;
    "")
      [ -z "$(git config --get core.hooksPath 2>/dev/null || true)" ] || return 0
      dir=".git/hooks" ;;
    *) dir="$hp" ;;
  esac
  for h in applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit prepare-commit-msg \
           commit-msg post-commit pre-rebase post-checkout post-merge pre-push post-rewrite pre-auto-gc \
           post-index-change reference-transaction; do
    [ -f "$dir/$h" ] && [ -x "$dir/$h" ] || continue
    if [ -f "$T/githooks/$h" ] && cmp -s "$T/githooks/$h" "$dir/$h"; then continue; fi
    printf '%s\t%s\n' "$h" "$dir/$h"
  done
  return 0
}

# githooks_preflight: stop before anything is written when the root has a working hook that has no
# .githooks/<hook>.d/ seam to move into (only pre-commit has one), or one that lives in a hooks folder
# the owner chose (husky and the like), which is theirs to change.
githooks_preflight() {
  local h f stuck=""
  while IFS=$'\t' read -r h f; do
    [ -n "$h" ] || continue
    [ "$f" = ".git/hooks/pre-commit" ] || stuck+="${stuck:+, }$f"
  done < <(root_active_hooks)
  [ -z "$stuck" ] || die "this folder has git hooks that shiploop's own would switch off: $stuck. Nothing was written. Move or remove them, then run this again (a check that runs before a commit can go in .githooks/pre-commit.d/)."
  return 0
}

# githooks_keep_pre_commit: the root's own .git/hooks/pre-commit moves into .githooks/pre-commit.d/,
# whose executables shiploop's pre-commit runs in name order.
githooks_keep_pre_commit() {
  local h f dest n=1
  while IFS=$'\t' read -r h f; do
    [ "$f" = ".git/hooks/pre-commit" ] || continue
    mkdir -p .githooks/pre-commit.d
    dest=".githooks/pre-commit.d/existing-pre-commit"
    while [ -e "$dest" ]; do n=$((n+1)); dest=".githooks/pre-commit.d/existing-pre-commit-$n"; done
    mv "$f" "$dest"
    info "moved your $f to $dest: it still runs before every commit, now in the sub-repos too"
  done < <(root_active_hooks)
  return 0
}

# park_edit <installed> <rel> <shipped>: before a copy that differs from the plugin's is replaced,
# keep it at .shiploop/overrides-pending/<rel> (nothing serves that folder), its diff beside it.
# No record of earlier shipped versions exists for these files, so any difference counts as an edit.
# Returns 1 when it cannot be kept (a different copy is already parked there, or the write failed):
# the caller then leaves the installed file alone.
park_edit() {
  local inst="$1" rel="$2" shipped="$3"
  local dest=".shiploop/overrides-pending/$rel"
  [ -f "$inst" ] || return 0
  cmp -s "$inst" "$shipped" && return 0
  if [ -e "$dest" ] && ! cmp -s "$inst" "$dest"; then
    warn "$inst differs from the plugin's and $dest already holds another copy: left as-is. Move or delete the parked copy, then re-run."
    return 1
  fi
  if ! { mkdir -p "$(dirname "$dest")" && cp -p "$inst" "$dest"; }; then
    warn "could not park $inst at $dest: left as-is"
    return 1
  fi
  diff -u -L "plugin/$rel" -L "$inst" "$shipped" "$inst" > "$dest.diff" || true
  info "parked $inst at $dest (diff: $dest.diff) before replacing it"
  return 0
}

# component_githooks: the one-line .githooks stubs, and core.hooksPath. A stub that differs from
# the current one is parked, then rewritten.
component_githooks() {
  log "component: git hooks (.githooks stubs that run the plugin's hooks)"
  mkdir -p .githooks
  local h
  for h in $GITHOOKS; do
    # A full hook here is a copy an older scaffold installed: the migration parks it if it carries
    # local edits, so it is never overwritten from here.
    if [ -f ".githooks/$h" ] && ! grep -q 'hub-resolve.sh" --run githooks/' ".githooks/$h"; then
      warn ".githooks/$h is a copied hook, left as-is: run templates/migration/migrate.sh (/shiploop:update) first"
      continue
    fi
    githook_stub "$h" > ".githooks/$h.tmp"
    if cmp -s ".githooks/$h.tmp" ".githooks/$h"; then rm -f ".githooks/$h.tmp"
    elif park_edit ".githooks/$h" "githooks/$h" ".githooks/$h.tmp"; then mv ".githooks/$h.tmp" ".githooks/$h"
    else rm -f ".githooks/$h.tmp"; fi
    chmod +x ".githooks/$h"
  done
  # Activate hooks in the harness root (idempotent).
  if [ -d .git ]; then
    githooks_keep_pre_commit
    git config core.hooksPath .githooks
    info "activated core.hooksPath = .githooks"
  else
    info "no .git yet — core.hooksPath activation deferred to first git init"
  fi
}

# Workspace-shadowing workflows + skill. The tiered `deep-research.js` file ships with
# `meta.name: 'deep-research-tiered'` so it does NOT collide with the built-in `deep-research`
# by name (an in-session probe on 2026-07-05 confirmed a workspace copy with the same name did
# NOT shadow the built-in — the fallback is the safe route regardless of fresh-session
# precedence). The paired `.claude/skills/deep-research-tiered/SKILL.md` carries the built-in
# deep-research skill's trigger language plus a preference note so the router picks the
# workspace override in this workspace.
component_workflows() {
  log "component: workflows + skill (model-tiered .claude/workflows/ + .claude/skills/deep-research-tiered/)"
  if [ -d "$T/workflows" ]; then
    mkdir -p .claude/workflows
    local wf wfname
    for wf in "$T"/workflows/*.js; do
      [ -f "$wf" ] || continue
      wfname="$(basename "$wf")"
      park_edit ".claude/workflows/$wfname" "workflows/$wfname" "$wf" || continue
      cp "$wf" ".claude/workflows/$wfname"
    done
    info "installed .claude/workflows/"
  else
    info "no workflow templates present — skipping"
  fi
  if [ -d "$T/skills" ]; then
    local skdir
    for skdir in "$T"/skills/*/; do
      [ -d "$skdir" ] || continue
      local skname; skname="$(basename "$skdir")"
      [ -f "$skdir/SKILL.md" ] || continue
      mkdir -p ".claude/skills/$skname"
      park_edit ".claude/skills/$skname/SKILL.md" "skills/$skname/SKILL.md" "${skdir%/}/SKILL.md" || continue
      cp "$skdir/SKILL.md" ".claude/skills/$skname/SKILL.md"
    done
    info "installed .claude/skills/"
  fi
}

# component_rules: the native path-scoped rules (templates/rules/shiploop-*.md) a thin install uses
# in place of the rules-on-touch hook's path packs. Claude Code loads a .claude/rules/*.md file whose
# `paths:` frontmatter matches a file a session reads, writes or edits. The files are copies, kept
# identical to the plugin's on every run (an edited one is parked first): they belong to shiploop (a
# workspace's own rules go in other files), and a symlink to the plugin would not load (a rule linked from outside the project
# loads only when it has no `paths:`). A full workspace gets none: rules-on-touch delivers the same
# packs there, and leaves any pack whose native copy exists to Claude Code.
component_rules() {
  log "component: native path rules (.claude/rules/shiploop-*.md)"
  if [ "$PROFILE" != "thin" ]; then
    info "full profile: the rules-on-touch hook delivers the rule packs; no native copies"
    return 0
  fi
  local f b
  mkdir -p .claude/rules
  for f in "$T"/rules/*.md; do
    [ -f "$f" ] || continue
    b="$(basename "$f")"
    cmp -s "$f" ".claude/rules/$b" && continue
    park_edit ".claude/rules/$b" "rules/$b" "$f" || continue
    cp "$f" ".claude/rules/$b"
    info "wrote .claude/rules/$b"
  done
  return 0
}

# seed_pristine — is $1 (an installed seed file) byte-identical to SOME version of
# seed $2 that shiploop has shipped? Consults templates/lib/seed-hashes.txt.
#
# A hit proves the operator never edited the file, which is the ONLY condition under
# which replacing it with the current seed is lossless. A miss (including "no manifest
# available") means "assume customized" and is always safe — worst case the workspace
# keeps a seed one version behind, which is exactly today's behavior.
seed_pristine() {
  local file="$1" name="$2"
  local manifest="$T/lib/seed-hashes.txt"
  [ -f "$file" ] || return 1
  [ -f "$manifest" ] || return 1
  local h
  h="$(shasum -a 256 "$file" 2>/dev/null | cut -d' ' -f1)" || return 1
  [ -n "$h" ] || return 1
  grep -Fq "$h  $name" "$manifest"
}

# seed_install — fill if absent; losslessly upgrade if provably unedited; else leave alone.
seed_install() {
  local template="$1" dest="$2" name="$3"
  [ -f "$template" ] || return 0
  if [ ! -f "$dest" ]; then
    cp "$template" "$dest"
    return 0
  fi
  diff -q "$dest" "$template" >/dev/null 2>&1 && return 0     # already current
  if seed_pristine "$dest" "$name"; then
    cp "$template" "$dest"
    info "upgraded $dest (was an unedited shipped seed — no local content to lose)"
  else
    [ "$VERBOSE" -eq 1 ] && info "$dest differs from the current seed but carries local edits — left untouched"
  fi
  return 0
}

# ── Rendered seeds ──────────────────────────────────────────────────────────
# The CLAUDE.md seeds carry two placeholders filled from the workspace's own facts, so no `<repo>`
# survives into a new workspace: `__WORKSPACE__` in the title line and a `__REPO_TABLE__` line that
# becomes the repo table (thin: each repo's dev, test and run commands and port, as
# templates/lib/detect-inputs.sh --repo-dir finds them; full: folder, remote, dev command, port).

# seed_cell <value>: a table cell, the value as code or "none".
seed_cell() { if [ -n "$1" ]; then printf '`%s`' "$1"; else printf 'none'; fi; }

# seed_repo_table <thin|full>: the rendered repo table, header included.
seed_repo_table() {
  hydrate_from_workspace_sh
  local org i name det dtest drun
  org="$(github_org)"
  if [ "$1" = "thin" ]; then
    printf '| Repo | Dev | Test | Run | Port |\n|---|---|---|---|---|\n'
  else
    printf '| Folder | Remote | Dev command | Port |\n|--------|--------|-------------|------|\n'
  fi
  for i in ${REPO_NAMES[@]+"${!REPO_NAMES[@]}"}; do
    name="${REPO_NAMES[$i]}"
    if [ "$1" = "thin" ]; then
      dtest=""; drun=""
      if [ -d "$WORKSPACE_DIR/$name" ] && [ -f "$T/lib/detect-inputs.sh" ]; then
        det="$(bash "$T/lib/detect-inputs.sh" --repo-dir "$WORKSPACE_DIR/$name" 2>/dev/null || true)"
        dtest="$(printf '%s\n' "$det" | sed -n 's/^test=//p' | sed -n '1p')"
        drun="$(printf '%s\n' "$det" | sed -n 's/^run=//p' | sed -n '1p')"
      fi
      printf '| `%s/` | %s | %s | %s | %s |\n' "$name" "$(seed_cell "${REPO_CMDS[$i]:-}")" "$(seed_cell "$dtest")" \
        "$(seed_cell "$drun")" "$(seed_cell "${REPO_PORTS[$i]:-}")"
    else
      printf '| `%s/` | %s | %s | %s |\n' "$name" "$(seed_cell "${org:+$org/$name}")" \
        "$(seed_cell "${REPO_CMDS[$i]:-}")" "$(seed_cell "${REPO_PORTS[$i]:-}")"
    fi
  done
  return 0
}

# render_seed <template> <thin|full>: the template with both placeholders filled.
render_seed() {
  local name table line
  name="$(workspace_name)"
  table="$(seed_repo_table "$2")"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      __REPO_TABLE__) printf '%s\n' "$table" ;;
      *) printf '%s\n' "${line//__WORKSPACE__/$name}" ;;
    esac
  done < "$1"
}

# seed_pristine_rendered <installed> <manifest-name> <thin|full>: is the installed file a rendering of
# SOME shipped version of the seed? Put the rendered parts back as placeholders (the title line's
# name, the repo table as rendered now) and look the result up in seed-hashes.txt, the same lossless
# test seed_pristine makes for an unrendered seed.
seed_pristine_rendered() {
  local manifest="$T/lib/seed-hashes.txt" content first rest name table h
  [ -f "$1" ] && [ -f "$manifest" ] || return 1
  name="$(workspace_name)"
  table="$(seed_repo_table "$3")"
  content="$(cat "$1")"
  content="${content/"$table"/__REPO_TABLE__}"
  first="${content%%$'\n'*}"; rest="${content#*$'\n'}"
  first="${first//"$name"/__WORKSPACE__}"
  h="$(printf '%s\n%s\n' "$first" "$rest" | shasum -a 256 2>/dev/null | cut -d' ' -f1)" || return 1
  [ -n "$h" ] || return 1
  grep -Fq "$h  $2" "$manifest"
}

# ── The "This project" section ──────────────────────────────────────────────
# Both CLAUDE.md seeds carry two fixed marker comments with nothing between them. What setup or a
# later session writes there (who uses the project, how changes reach main, how it is tested) belongs
# to the project: a seed upgrade compares the file with that text taken out, and carries it over.
# Changing either marker line strands the text in every workspace that has one.
PROJECT_START='<!-- This project: start. Text between these two lines survives upgrades. -->'
PROJECT_END='<!-- This project: end -->'

# project_markers_ok <file>: rc 0 when the file holds each marker once, in order.
project_markers_ok() {
  awk -v s="$PROJECT_START" -v e="$PROJECT_END" '
    $0 == s { ns++; if (ne) bad = 1 }
    $0 == e { ne++; if (!ns) bad = 1 }
    END { exit !(ns == 1 && ne == 1 && !bad) }' "$1"
}
# project_text <file>: the lines between the markers. project_strip <file>: every other line.
project_text()  { awk -v s="$PROJECT_START" -v e="$PROJECT_END" '$0 == e { f = 0 } f { print } $0 == s { f = 1 }' "$1"; }
project_strip() { awk -v s="$PROJECT_START" -v e="$PROJECT_END" '$0 == e { f = 0 } !f { print } $0 == s { f = 1 }' "$1"; }
# project_fill <file> <text file>: put the text file's lines right after the start marker.
project_fill() {
  local out
  out="$(mktemp)"
  awk -v s="$PROJECT_START" -v t="$2" '{ print } $0 == s { while ((getline l < t) > 0) print l }' "$1" > "$out"
  cat "$out" > "$1"
  rm -f "$out"
}

# project_file_text: --project-file's text, under a "## This project" heading (added when the file has
# none), without any marker line of its own.
project_file_text() {
  [ -n "$PROJECT_FILE" ] || return 0
  grep -q '^## This project[[:space:]]*$' "$PROJECT_FILE" || printf '## This project\n\n'
  awk -v s="$PROJECT_START" -v e="$PROJECT_END" '$0 != s && $0 != e' "$PROJECT_FILE"
}

# project_section_apply <had CLAUDE.md before this run: 0|1>: --project-file's text goes between the
# markers when nothing is there yet. A new workspace set up over a CLAUDE.md of the owner's own (no
# markers) gets the markers at the file's end, holding that text and the parts of the thin seed such
# a file cannot have: the repo table, the working rules, the workspace habits. The rest of the file
# is not touched.
project_section_apply() {
  local text
  [ -f CLAUDE.md ] || return 0
  text="$(mktemp)"
  project_file_text > "$text"
  if project_markers_ok CLAUDE.md; then
    if [ -s "$text" ] && ! project_text CLAUDE.md | awk 'NF { f = 1 } END { exit !f }'; then
      project_fill CLAUDE.md "$text"
      info "wrote the \"This project\" section into CLAUDE.md"
    fi
  elif [ "$1" -eq 1 ] && [ "$NEW_WORKSPACE" -eq 1 ] && [ "$COMPONENT" = "all" ] \
       && ! grep -qFx -e "$PROJECT_START" -e "$PROJECT_END" CLAUDE.md; then
    if [ "$CLAUDE_SECTION" -eq 0 ]; then
      info "CLAUDE.md left as it is (--no-claude-section)"
    else
      [ ! -s "$text" ] || printf '\n' >> "$text"
      render_seed "$T/seed/thin/CLAUDE.md" thin | awk '
        /^## / { keep = ($0 == "## Repos and commands" || $0 == "## Working rules" || $0 == "## Habits that keep this workspace working") }
        keep' >> "$text"
      {
        # A last line with no newline would otherwise run into the marker.
        [ -z "$(tail -c 1 CLAUDE.md)" ] || printf '\n'
        printf '\n%s\n' "$PROJECT_START"
        cat "$text"
        printf '%s\n' "$PROJECT_END"
      } >> CLAUDE.md
      info "added the shiploop section at the end of your CLAUDE.md"
    fi
  fi
  rm -f "$text"
  return 0
}

# seed_install_rendered <template> <dest> <manifest-name> <thin|full>: seed_install for a rendered
# seed: fill if absent; replace when the copy, without its "This project" text, is provably an
# unedited shipped version (rendered or not), and put that text into the new one; else leave it alone.
seed_install_rendered() {
  local tmp bare kept
  [ -f "$1" ] || return 0
  tmp="$(mktemp)"
  render_seed "$1" "$4" > "$tmp"
  if [ ! -f "$2" ]; then cat "$tmp" > "$2"; rm -f "$tmp"; return 0; fi
  bare="$(mktemp)"; kept="$(mktemp)"
  if project_markers_ok "$2"; then
    project_strip "$2" > "$bare"
    project_text "$2" > "$kept"
  else
    cat "$2" > "$bare"
  fi
  if diff -q "$bare" "$tmp" >/dev/null 2>&1; then
    :     # already current
  elif seed_pristine "$bare" "$3" || seed_pristine_rendered "$bare" "$3" "$4"; then
    if [ -s "$kept" ]; then project_fill "$tmp" "$kept"; fi
    cat "$tmp" > "$2"
    info "upgraded $2 (an unedited shipped seed: no local content to lose)"
  elif [ "$VERBOSE" -eq 1 ]; then
    info "$2 differs from the current seed but carries local edits: left untouched"
  fi
  rm -f "$tmp" "$bare" "$kept"
  return 0
}

component_seeds() {
  log "component: seeds (fill if absent; upgrade only when provably unedited; profile=$PROFILE)"
  seed_install "$T/seed/tickets.md"        queue/tickets.md        tickets.md
  seed_install "$T/seed/tickets-parked.md" queue/tickets-parked.md tickets-parked.md
  seed_install "$T/seed/learnings.md"      learnings.md            learnings.md
  seed_install "$T/seed/focus.md"          queue/focus.md          focus.md
  local had_claude=1
  [ -f CLAUDE.md ] || { SEEDED_CLAUDE=1; had_claude=0; }
  if [ "$PROFILE" = "thin" ]; then
    # The thin seed: what is installed, how to switch each piece on, the ability habit. It names
    # no appendix; a workspace switched to full gets CLAUDE-APPENDIX.md on its next update.
    seed_install_rendered "$T/seed/thin/CLAUDE.md" CLAUDE.md thin/CLAUDE.md thin
  else
    seed_install_rendered "$T/seed/CLAUDE.md"      CLAUDE.md CLAUDE.md      full
    # The on-demand half of the CLAUDE.md split. CLAUDE.md is re-sent every turn; this is not, so it is
    # where reference tables and rule rationale live. Seeded even on an existing fleet whose CLAUDE.md
    # predates the split — an absent appendix is what makes operators keep growing the always-on file.
    seed_install "$T/seed/CLAUDE-APPENDIX.md" CLAUDE-APPENDIX.md     CLAUDE-APPENDIX.md
  fi
  project_section_apply "$had_claude"
  # The governor's operator data, filled when absent and never touched after.
  local pref
  mkdir -p governor
  for pref in preferences.md escalations.md; do
    [ -f "governor/$pref" ] || cp "$T/governor/$pref" "governor/$pref"
  done
  info "seeds present"
}

component_readme() {
  log "component: README.md (workspace landing page)"

  # /shiploop:update passes neither --pm nor --repos, so without this the README would
  # render the default PM and "the repos under this workspace" instead of the real list
  # (ticket #4, defect (1)). Read the operator's actual answers out of workspace.sh.
  hydrate_from_workspace_sh

  # Never clobber an existing README — the workspace root's README is operator-owned
  # documentation once written. On a fresh scaffold the root has none (a wrapped repo's
  # own README moved into its subfolder), so this only ever writes on first setup.
  if [ -f README.md ]; then
    info "README.md already present — leaving as-is"
    return 0
  fi

  local meta_name; meta_name="$(workspace_name)"

  # Human-readable sub-repo list for the landing page (falls back gracefully if
  # invoked as a standalone --component readme with no --repos).
  local repos_list=""
  if [ "${#REPO_NAMES[@]}" -gt 0 ]; then
    local i
    for i in "${!REPO_NAMES[@]}"; do
      repos_list+="\`${REPO_NAMES[$i]}\`, "
    done
    repos_list="${repos_list%, }"
  else
    repos_list="the repos under this workspace"
  fi

  local full_line=""
  if [ "$PROFILE" = "full" ]; then
    full_line="
The full profile also runs the routing reminders, the end-of-turn reconcile, rule packs delivered as
surfaces are touched, escalations, and the lesson pipeline that writes a worker's lesson into
\`CLAUDE.md\`."
  fi

  local content
  content=$(cat <<EOF
# $meta_name on shiploop

This workspace holds $repos_list and runs [shiploop](https://github.com/anshss/shiploop), a
Claude Code plugin, in the **$PROFILE** profile. What it adds here:

- **Worktrees:** \`$PM run worktree:new -- <name>\` gives a task its own checkout, branch and port
  slot; \`$PM run worktree:rm -- <name>\` removes it.
- **Workers:** a piece of work written down in \`queue/tickets.md\` goes to a \`shiploop:worker\`
  subagent (\`$PM run govern:dispatch -- <N>\` prints the call). The worker implements it in its own
  worktree and stops at an open PR for you to review; you steer it while it runs.
- **Learnings:** the newest dated entries in \`learnings.md\` open every session.
- **The ability habit:** a need met twice becomes a script, a skill or a scoped rule. shiploop points
  out a command or an edit that keeps repeating, once per session.
$full_line

Everyday commands:

\`\`\`bash
$PM run doctor            # health check, and which shiploop components are on
$PM run dev               # start every repo's dev server
\`\`\`

The profile and each component's switch live in \`scripts/lib/workspace.sh\`. Docs: the shiploop
plugin's README and CONFIGURATION.md, at <https://github.com/anshss/shiploop>.
EOF
)
  printf '%s\n' "$content" > README.md
  info "wrote README.md"
}

component_gitignore() {
  log "component: .gitignore"
  # Same reason as component_readme: an update-driven run knows the repos + PM only
  # through workspace.sh. Without hydration the file and the report would carry the wrong
  # lockfile ignores and no sub-repo lines at all.
  hydrate_from_workspace_sh
  # `/<repo>`, never `/<repo>/`: a trailing slash matches directories only, so a sub-repo linked
  # in as a symlink (an install beside an existing repo) would stay tracked.
  local subrepo_lines=""
  local i
  for i in "${!REPO_NAMES[@]}"; do
    subrepo_lines+="/${REPO_NAMES[$i]}"$'\n'
  done
  subrepo_lines="${subrepo_lines%$'\n'}"

  local lockfile_lines=""
  case "$PM" in
    npm)  lockfile_lines=$'/pnpm-lock.yaml\n/yarn.lock\n/bun.lockb' ;;
    pnpm) lockfile_lines=$'/pnpm-lock.yaml\n/package-lock.json\n/yarn.lock\n/bun.lockb' ;;
    yarn) lockfile_lines=$'/package-lock.json\n/pnpm-lock.yaml\n/bun.lockb' ;;
    bun)  lockfile_lines=$'/package-lock.json\n/pnpm-lock.yaml\n/yarn.lock' ;;
  esac

  # Substitute multiline placeholders line-by-line (portable, pure bash).
  local content=""
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      __SUBREPO_IGNORES__)      content+="$subrepo_lines"$'\n' ;;
      __ROOT_LOCKFILE_IGNORES__) content+="$lockfile_lines"$'\n' ;;
      *)                         content+="$line"$'\n' ;;
    esac
  done < "$T/gitignore"

  if [ -f .gitignore ]; then
    # An existing .gitignore is the operator's, and a template pattern it lacks may have been removed
    # on purpose, so most missing patterns are named and left for a hand edit. The runtime lines are
    # added: they name files only shiploop writes, some with this machine's paths in them, so nobody
    # took them out on purpose and leaving one out puts such a file in the next commit.
    local missing="" n=0 add="" na=0 runtime=0
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      case "$line" in
        "# workspace runtime"*|"# Worktree state"*)               runtime=1; continue ;;
        "# Root lockfile policy"*|"# Auto-generated planning"*)   runtime=0; continue ;;
        \#*) continue ;;
      esac
      if grep -Fxq -e "$line" -e "${line%/}" -e "/$line" .gitignore 2>/dev/null; then
        # A re-include works only below the pattern it takes back, which this run may be adding.
        case "$line" in '!'*) case "$add" in *".worktrees/*"*) add+="$line"$'\n' ;; esac ;; esac
        continue
      fi
      # `/<repo>/` in an existing .gitignore covers every sub-repo that is not a symlink.
      if [ ! -L ".$line" ] && grep -Fxq -- "$line/" .gitignore 2>/dev/null; then
        continue
      fi
      if [ "$runtime" -eq 1 ]; then
        add+="$line"$'\n'; na=$((na+1))
      else
        missing+="${missing:+, }$line"; n=$((n+1))
      fi
    done <<<"$content"
    if [ "$na" -gt 0 ]; then
      {
        [ -z "$(tail -c 1 .gitignore)" ] || printf '\n'
        printf '\n# shiploop runtime files: written on this machine, never source\n%s' "$add"
      } >> .gitignore
      info "added $na shiploop runtime pattern(s) to .gitignore"
    fi
    if [ "$n" -gt 0 ]; then
      info ".gitignore lacks $n template pattern(s), left out (add any you want by hand): $missing"
    elif [ "$na" -eq 0 ]; then
      info ".gitignore already covers every template pattern"
    fi
  else
    printf '%s\n' "$content" > .gitignore
    info "wrote .gitignore"
  fi
  return 0
}

# harness_scripts: "<key><TAB><command>" for every npm script the harness installs under the
# workspace's profile, in the order a fresh package.json lists them. The full profile adds the
# escalation and externalize lanes' entry points, which a thin install leaves out (those components
# are off there, and nothing should point at them). Each repo with a test command
# (templates/lib/detect-inputs.sh --repo-dir) gets `test:<repo>`, run from the root (a worktree's
# root too, whose sub-repo sits at the same relative path); with exactly one repo, `test` runs it.
harness_scripts() {
  local r run='bash scripts/lib/hub-resolve.sh --run' tcmd tests="" ntests=0
  hydrate_from_workspace_sh
  printf 'dev\t%s dev.sh\n' "$run"
  for r in ${REPO_NAMES[@]+"${REPO_NAMES[@]}"}; do
    [ -n "$r" ] && printf 'dev:%s\t%s dev.sh --only %s\n' "$r" "$run" "$r"
  done
  for r in ${REPO_NAMES[@]+"${REPO_NAMES[@]}"}; do
    [ -n "$r" ] && [ -d "$WORKSPACE_DIR/$r" ] && [ -f "$T/lib/detect-inputs.sh" ] || continue
    tcmd="$(bash "$T/lib/detect-inputs.sh" --repo-dir "$WORKSPACE_DIR/$r" 2>/dev/null | sed -n 's/^test=//p' | sed -n '1p')" || tcmd=""
    [ -n "$tcmd" ] || continue
    tests+="test:$r"$'\t'"cd $r && $tcmd"$'\n'
    ntests=$((ntests + 1))
  done
  if [ -n "$tests" ]; then
    printf '%s' "$tests"
    [ "${#REPO_NAMES[@]}" -eq 1 ] && [ "$ntests" -eq 1 ] && printf 'test\t%s run test:%s\n' "$PM" "${REPO_NAMES[0]}"
  fi
  printf 'doctor\t%s doctor.sh\n' "$run"
  printf 'sync\t%s sync.sh\n' "$run"
  printf 'worktree:new\t%s worktree/new.sh\n' "$run"
  printf 'worktree:rm\t%s worktree/rm.sh\n' "$run"
  printf 'worktree:reap\t%s worktree/reap.sh\n' "$run"
  printf 'worktree:status\t%s worktree/status.sh\n' "$run"
  printf 'govern:resolve\t%s govern/resolve-ticket.sh\n' "$run"
  printf 'govern:pre-dispatch\t%s govern/pre-dispatch-check.sh\n' "$run"
  printf 'govern:dispatch-packet\t%s govern/dispatch-packet.sh\n' "$run"
  printf 'govern:dispatch\t%s govern/dispatch.sh\n' "$run"
  printf 'govern:ship\t%s govern/ship.sh\n' "$run"
  if [ "$PROFILE" = "full" ]; then
    printf 'govern:escalations-apply\t%s govern/escalations-apply-answers.sh\n' "$run"
    printf 'govern:escalations-emit\t%s govern/escalations-emit-pending.sh\n' "$run"
  fi
  printf 'govern:status\t%s govern/status.sh\n' "$run"
  printf 'govern:focus\t%s govern/focus.sh\n' "$run"
  printf 'govern:spend\t%s govern/spend.sh\n' "$run"
  printf 'govern:trim\t%s govern/claudemd-trim.sh\n' "$run"
  [ "$PROFILE" = "full" ] && printf 'govern:externalize\t%s govern/externalize-low-tickets.sh\n' "$run"
  printf 'govern:ticket-set\t%s govern/ticket-set.sh\n' "$run"
  printf 'validation:record\t%s govern/validation-record.sh\n' "$run"
  printf 'validation:find\t%s govern/validation-find.sh\n' "$run"
  printf 'preflight:base-ci\t%s govern/preflight-base-ci.sh\n' "$run"
  printf 'preflight:main\t%s govern/preflight-main.sh .\n' "$run"
  printf 'vf\t%s govern/verify-filter.sh\n' "$run"
  return 0
}

# component_package_json: write the root package.json. In a full setup run an existing one is the
# owner's, with scripts, dependencies and a name of its own, so it only gains the script keys it lacks,
# whatever --yes says. Only `--component package-json --yes` rewrites the file.
component_package_json() {
  log "component: package.json"
  if [ "$COMPONENT" = "all" ] && [ -f package.json ]; then
    component_package_json_merge
    return 0
  fi
  local key cmd kept lines=""
  while IFS=$'\t' read -r key cmd; do
    [ -n "$key" ] || continue
    # A test command is the operator's once one is there: an overwrite keeps theirs.
    kept=""
    case "$key" in
      test|test:*)
        [ -f package.json ] && command -v jq >/dev/null 2>&1 \
          && { kept="$(jq -c --arg k "$key" '.scripts[$k] // empty' package.json 2>/dev/null)" || kept=""; } ;;
    esac
    if [ -n "$kept" ]; then
      lines+="    \"$key\": $kept,"$'\n'
    else
      lines+="    \"$key\": \"$cmd\","$'\n'
    fi
  done < <(harness_scripts)
  lines="${lines%,$'\n'}"
  local content
  content=$(cat <<EOF
{
  "name": "$(workspace_name)-workspace",
  "version": "0.1.0",
  "private": true,
  "scripts": {
$lines
  }
}
EOF
)
  if [ -f package.json ] && [ "$YES" -eq 0 ]; then
    warn "package.json exists — leaving as-is (pass --yes to overwrite)"
  else
    printf '%s\n' "$content" > package.json
    info "wrote package.json"
  fi
}

# component_package_json_merge — add the harness's npm-script entrypoints that are
# MISSING from an existing package.json, touching nothing else.
#
# Setup over a folder that has a package.json, and every /shiploop:update, come through here: a script
# a newer plugin adds reaches a workspace this way.
#
# Rules: never overwrite a key the operator already defines (theirs may point at a
# wrapper), never remove keys, never reorder. Only absent keys are added. A key of ours the operator
# runs something else under is named, since that shiploop command is then not reachable by it; a test
# key is theirs by design and is not named.
component_package_json_merge() {
  log "component: package-json-merge (add missing harness scripts to existing package.json)"
  command -v jq >/dev/null 2>&1 || { warn "jq is not installed: package.json left as it is, without shiploop's scripts (install jq, then run --component package-json-merge)"; return 0; }
  if [ ! -f package.json ]; then
    warn "package.json absent — nothing to merge into; run --component package-json to create it"
    return 0
  fi
  if ! jq -e 'type == "object" and ((.scripts // {}) | type) == "object"' package.json >/dev/null 2>&1; then
    warn "package.json is not valid JSON, or its scripts are not an object: left as it is, without shiploop's scripts (fix it, then run --component package-json-merge)"
    return 0
  fi
  hydrate_from_workspace_sh

  # Desired script set: the same harness_scripts list component_package_json writes, for this
  # workspace's profile.
  local desired
  desired="$(harness_scripts | jq -R -s 'split("\n") | map(select(length > 0) | split("\t") | {(.[0]): .[1]}) | add // {}')" \
    || { warn "package-json-merge: jq failed to build the script set"; return 0; }

  # Which harness keys are absent? Computed against the CURRENT file, before any write.
  # `|| true` is load-bearing: a jq failure here must not abort the component under
  # `set -e` (an assignment takes the command substitution's exit status).
  local added
  added="$(jq -r --argjson want "$desired" \
    '(.scripts // {}) as $have
     | [$want | keys[]] | map(. as $k | select($have | has($k) | not)) | join(", ")' \
    package.json 2>/dev/null)" || true

  local taken
  taken="$(jq -r --argjson want "$desired" \
    '(.scripts // {}) as $have
     | [$want | to_entries[] | select(.key | test("^test(:|$)") | not)
        | select(.key as $k | $have | has($k)) | select($have[.key] != .value) | .key] | join(", ")' \
    package.json 2>/dev/null)" || true
  if [ -n "$taken" ]; then
    warn "package.json already has its own script(s) under these names, kept: $taken. The shiploop command of that name is not wired; to use it, add it under another name (bash scripts/lib/hub-resolve.sh --run <path>)"
  fi

  local tmp; tmp="$(mktemp)"
  # Append ONLY the absent keys, after the operator's existing ones. Preserving their
  # order is what makes this idempotent — `$want + $have` would rewrite the file on
  # every run just to reshuffle keys, and each run would look like a real change.
  if jq --argjson want "$desired" '
        (.scripts // {}) as $have
        | .scripts = ($have + ($want | with_entries(. as $e | select($have | has($e.key) | not))))
      ' package.json > "$tmp" 2>/dev/null; then
    if diff -q package.json "$tmp" >/dev/null 2>&1; then
      rm -f "$tmp"
      info "package.json already carries every harness script — no changes (idempotent)"
    else
      cat "$tmp" > package.json; rm -f "$tmp"
      info "added missing script(s): ${added:-<none named>}"
    fi
  else
    rm -f "$tmp"
    warn "jq could not add shiploop's scripts to package.json: left as it is"
  fi
  return 0
}

# component_workspace_sh_merge — append knobs the hub has ADDED since this workspace
# was scaffolded, without touching a single existing line.
#
# workspace.sh is the one file /update must never regenerate (it holds the operator's
# answers). But that also meant a new GOVERN_* knob shipped in the hub seed reached
# only NEW fleets, and every upgrading workspace silently kept the old behavior. Appending only absent knob names is safe:
# the operator's values, ordering, and comments are all preserved.
component_workspace_sh_merge() {
  log "component: workspace-sh-merge (append knobs new since this workspace was scaffolded)"
  local target="scripts/lib/workspace.sh"
  if [ ! -f "$target" ]; then
    warn "$target absent — not a scaffolded workspace; skipping"
    return 0
  fi
  # Identity fields are per-workspace and are NEVER appended — they are answers, not knobs.
  local identity=" META_NAME ROOT_PM GITHUB_ORG REPOS REPO_CMDS REPO_PORTS WORKTREE_BASE SLOT_PORT_STEP SHIPLOOP_PROFILE "
  local added="" line var
  local pending=""            # comment lines immediately above a knob travel with it
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      \#*)  pending+="$line"$'\n'; continue ;;
      "")   pending=""; continue ;;
    esac
    var="$(printf '%s' "$line" | sed -nE 's/^(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2/p')"
    if [ -z "$var" ]; then pending=""; continue; fi
    # Skip identity fields and any line still carrying an install-time placeholder.
    case "$identity" in *" $var "*) pending=""; continue ;; esac
    case "$line" in *__*__*) pending=""; continue ;; esac
    if grep -qE "^[[:space:]]*(export[[:space:]]+)?$var=" "$target"; then
      pending=""; continue
    fi
    if [ -z "$added" ]; then
      printf '\n# ── knobs added by shiploop v%s (appended by /shiploop:update; edit freely) ──\n' \
        "$(hub_version)" >> "$target"
    fi
    [ -n "$pending" ] && printf '%s' "$pending" >> "$target"
    printf '%s\n' "$line" >> "$target"
    added+="$var "
    pending=""
  done < "$T/lib/workspace.sh"

  if [ -n "$added" ]; then
    info "appended new knob(s): $added"
    info "  defaults are conservative — review and tune in $target"
  else
    info "$target already carries every hub knob — no changes (idempotent)"
  fi
  return 0
}

# component_settings: a new .claude/settings.json holds the env keys; an existing one is the owner's
# and only gains what it lacks (component_settings_merge), whatever --yes says. The path grants go to
# settings.local.json either way.
component_settings() {
  log "component: .claude/settings.json"
  if [ -f .claude/settings.json ]; then
    if command -v jq >/dev/null 2>&1; then
      component_settings_merge
    else
      warn ".claude/settings.json exists and jq is not installed: left as it is (install jq, then run --component settings-merge)"
    fi
    return 0
  fi
  # No "hooks" block: the plugin registers every shiploop hook (hooks/hooks.json), and the registry
  # (settings_register_ws_hooks) adds one entry per workspace hook declared in scripts/hooks/.
  cat > .claude/settings.json <<'EOF'
{
  "env": {
    "BASH_DEFAULT_TIMEOUT_MS": "1800000",
    "BASH_MAX_TIMEOUT_MS": "3600000",
    "GOVERN_BG_WAIT_GUARD": "1"
  }
}
EOF
  info "wrote .claude/settings.json"
  settings_local_paths
  if command -v jq >/dev/null 2>&1; then
    settings_register_ws_hooks .claude/settings.json
  elif [ -d scripts/hooks ]; then
    warn "jq not found: the hooks declared in scripts/hooks/ are not registered (install jq, then run --component settings-merge)"
  fi
  return 0
}

# settings_local_paths: the settings that carry this machine's absolute paths, kept in the untracked
# .claude/settings.local.json so no other clone gets them:
#   permissions.additionalDirectories  the worktree base when it sits outside the workspace root (the
#     workspace's own working-directory grant does not cover it), and each linked sub-repo's physical
#     path (linked_subrepo_dirs).
#   claudeMdExcludes  "<base>/*/CLAUDE.md". Every worktree is its own checkout of the workspace root,
#     so it carries its own copy of the root CLAUDE.md one level under the base, and reading any file
#     under it would load that copy on top of the one already loaded. `*` stops at the worktree's
#     name, so a sub-repo's own CLAUDE.md one level deeper is not excluded: it loads natively when
#     the base is inside the workspace root, and through the claudemd-on-touch hook when it is not.
# The same entries leave the tracked settings.json when they are exactly these paths. Every other
# entry in either file stays, in its order. The local file is written first, so a failure between the
# two leaves an entry twice rather than nowhere.
settings_local_paths() {
  local tracked=".claude/settings.json" target=".claude/settings.local.json"
  local wt_base outside=0 linked cur tmp d grants=""
  wt_base="$(resolve_worktree_base)"
  if wt_base_outside_root "$wt_base" "$WORKSPACE_DIR"; then outside=1; fi
  linked="$(linked_subrepo_dirs)"
  mkdir -p .claude

  if ! command -v jq >/dev/null 2>&1; then
    if [ -f "$target" ]; then
      warn "$target exists and jq is not installed: the worktree and linked-repo grants are not added (install jq, then run --component settings-merge)"
      return 0
    fi
    if [ "$outside" -eq 1 ]; then grants="\"$wt_base\""; fi
    while IFS= read -r d; do
      if [ -n "$d" ]; then grants="${grants:+$grants, }\"$d\""; fi
    done <<<"$linked"
    {
      printf '{\n'
      [ -z "$grants" ] || printf '  "permissions": {\n    "additionalDirectories": [%s]\n  },\n' "$grants"
      printf '  "claudeMdExcludes": ["%s/*/CLAUDE.md"]\n}\n' "$wt_base"
    } > "$target"
    info "wrote $target"
    return 0
  fi

  cur="$(mktemp)"; tmp="$(mktemp)"
  if [ -s "$target" ]; then cat "$target" > "$cur"; else printf '{}\n' > "$cur"; fi
  jq --arg wt "$wt_base" --argjson outside "$outside" --arg linked "$linked" --slurpfile t "$tracked" '
    ($linked | split("\n") | map(select(length > 0))) as $links
    | ([$wt] + $links) as $ours
    | ([($t[0].permissions? // {}).additionalDirectories? // [] | .[]? | select(. as $d | any($ours[]; . == $d))]) as $moved
    | reduce ((if $outside == 1 then [$wt] else [] end) + $links + $moved)[] as $d (.;
        if any((.permissions.additionalDirectories // [])[]; . == $d) then .
        else .permissions.additionalDirectories = ((.permissions.additionalDirectories // []) + [$d]) end)
    | ($wt + "/*/CLAUDE.md") as $c
    | if any((.claudeMdExcludes // [])[]; . == $c) then . else .claudeMdExcludes = ((.claudeMdExcludes // []) + [$c]) end
  ' "$cur" > "$tmp" || { rm -f "$cur" "$tmp"; die "jq failed to add the worktree and linked-repo paths to $target"; }
  if [ ! -f "$target" ] || ! cmp -s "$cur" "$tmp"; then
    if [ -f "$target" ] && [ "$(jq -cS . "$cur")" = "$(jq -cS . "$tmp")" ]; then
      :     # only the formatting differs
    else
      cat "$tmp" > "$target"
      info "wrote the worktree and linked-repo paths to $target (this machine only)"
    fi
  fi

  if jq --arg wt "$wt_base" --arg linked "$linked" '
    ([$wt] + ($linked | split("\n") | map(select(length > 0)))) as $ours
    | (if any(.permissions?.additionalDirectories?[]?; . as $d | any($ours[]; . == $d)) then
         .permissions.additionalDirectories |= map(select(. as $d | any($ours[]; . == $d) | not))
         | (if .permissions.additionalDirectories == [] then del(.permissions.additionalDirectories) else . end)
         | (if .permissions == {} then del(.permissions) else . end)
       else . end)
    | ($wt + "/*/CLAUDE.md") as $c
    | (if any(.claudeMdExcludes?[]?; . == $c) then
         .claudeMdExcludes |= map(select(. != $c))
         | (if .claudeMdExcludes == [] then del(.claudeMdExcludes) else . end)
       else . end)
  ' "$tracked" > "$tmp"; then
    if [ "$(jq -cS . "$tracked")" != "$(jq -cS . "$tmp")" ]; then
      cat "$tmp" > "$tracked"
      info "moved this machine's paths out of $tracked"
    fi
  else
    rm -f "$cur" "$tmp"
    die "jq failed to move this machine's paths out of $tracked"
  fi
  rm -f "$cur" "$tmp"
  if [ -n "$(git ls-files -- "$target" 2>/dev/null)" ]; then
    warn "$target is tracked by git, so the paths in it reach every clone: git rm --cached $target"
  fi
  return 0
}

# ── Workspace hooks: the registry ── A workspace's own hook is a file in scripts/hooks/ whose
# header declares it (lib/profile.sh, shiploop_hook_header): `# event:`, and optionally
# `# matcher:`, `# timeout:`, `# component:`. Each declared file gets exactly one entry in
# .claude/settings.json under its event, with the declared matcher and timeout, running it through
# the workspace's own resolver copy, which switches it by its component and runs the workspace file:
#   bash "${CLAUDE_PROJECT_DIR}/scripts/lib/hub-resolve.sh" --hook scripts/hooks/<name>.sh
# CLAUDE_PROJECT_DIR, never an absolute path, so the one entry serves the main checkout and every
# worktree. An entry of exactly that shape is the registry's own: it is removed when its file is
# gone or its header no longer declares that event and matcher, and its timeout follows the header.
# Every other entry belongs to the operator and is never touched (doctor lists it as undeclared).
# The header parser, the event list and the command prefix (SHIPLOOP_WS_HOOK_CMD_PREFIX) are
# lib/profile.sh's, the same ones the hook runner and doctor read.

# ws_hooks_declared: "<event>\t<matcher>\t<timeout>\t<command>" per declared scripts/hooks/*.sh, in
# name order; a file it cannot register is named on stderr. lib/profile.sh is sourced.
ws_hooks_declared() {
  [ -d scripts/hooks ] || return 0
  (
    for f in scripts/hooks/*.sh; do
      [ -f "$f" ] || continue
      n="${f#scripts/hooks/}"
      if ! [[ "$n" =~ ^[A-Za-z0-9._-]+\.sh$ ]]; then
        echo "scripts/hooks/$n: not registered (a hook's file name is letters, digits, '.', '_' and '-')" >&2
        continue
      fi
      shiploop_hook_header "$f" || continue
      if ! shiploop_hook_event_ok "$_slp_hk_event"; then
        echo "$f: not registered (no '# event:' line naming one of: $SHIPLOOP_HOOK_EVENTS)" >&2
        continue
      fi
      t="$_slp_hk_timeout"
      if [ -n "$t" ] && ! [[ "$t" =~ ^[0-9]+$ ]]; then
        echo "$f: '# timeout: $t' is not a whole number of seconds; registered without a timeout" >&2
        t=""
      fi
      printf '%s\t%s\t%s\t%s%s\n' "$_slp_hk_event" "$_slp_hk_matcher" "$t" "$SHIPLOOP_WS_HOOK_CMD_PREFIX" "$n"
    done
  )
}

# settings_register_ws_hooks <settings file>: bring the file's registry entries in line with
# scripts/hooks/ (see above). Writes only when something changed.
settings_register_ws_hooks() {
  local target="$1" decl n tmp notes l
  # shellcheck disable=SC1091
  . "$T/lib/profile.sh"
  notes="$(mktemp)"
  decl="$(ws_hooks_declared 2>"$notes")"
  while IFS= read -r l; do [ -z "$l" ] || info "$l"; done < "$notes"
  rm -f "$notes"
  n=0; [ -z "$decl" ] || n="$(printf '%s\n' "$decl" | grep -c .)"
  tmp="$(mktemp)"
  if ! jq --arg decl "$decl" --arg prefix "$SHIPLOOP_WS_HOOK_CMD_PREFIX" '
    def ours: type == "string" and startswith($prefix)
      and (.[($prefix | length):] | test("^[A-Za-z0-9._-]+\\.sh$"));
    ($decl | split("\n") | map(select(length > 0) | split("\t")
      | {event: .[0], matcher: (.[1] // ""), timeout: (.[2] // ""), command: .[3]})) as $d
    | has("hooks") as $had
    | (.hooks // {}) as $h0
    | .hooks = (reduce ($h0 | keys_unsorted[]) as $ev ($h0;
        if (.[$ev] | type) != "array" then . else
          (.[$ev] | length) as $n0
          | .[$ev] |= [ .[]
              | if type == "object" and (.hooks | type) == "array" then
                  (.matcher // "") as $m
                  | (.hooks | length) as $k0
                  | .hooks |= [ .[]
                      | (.command // null) as $c
                      | if ($c | ours) then
                          ([ $d[] | select(.command == $c and .event == $ev and .matcher == $m) ] | first) as $x
                          | if $x == null then empty
                            elif $x.timeout != "" then .timeout = ($x.timeout | tonumber)
                            else del(.timeout) end
                        else . end ]
                  | if (.hooks | length) == 0 and $k0 > 0 then empty else . end
                else . end ]
          | if (.[$ev] | length) == 0 and $n0 > 0 then del(.[$ev]) else . end
        end))
    | reduce $d[] as $x (.;
        if any((.hooks[$x.event] // [])[];
               (.matcher // "") == $x.matcher and any((.hooks // [])[]; .command == $x.command))
        then .
        else .hooks[$x.event] = ((.hooks[$x.event] // []) + [
          (if $x.matcher != "" then {matcher: $x.matcher} else {} end)
          + {hooks: [ {type: "command", command: $x.command}
                      + (if $x.timeout != "" then {timeout: ($x.timeout | tonumber)} else {} end) ]} ])
        end)
    | if (.hooks | length) == 0 and ($had | not) then del(.hooks) else . end
  ' "$target" > "$tmp"; then
    rm -f "$tmp"
    die "jq failed to register the workspace hooks (scripts/hooks/) in $target"
  fi
  if [ "$(jq -cS . "$target")" != "$(jq -cS . "$tmp")" ]; then
    mv "$tmp" "$target"
    info "registered the workspace hooks in $target ($n declared in scripts/hooks/)"
  else
    rm -f "$tmp"
    [ "$n" -eq 0 ] || info "$target already registers the $n workspace hook(s) declared in scripts/hooks/"
  fi
  return 0
}

# component_settings_merge — add what an EXISTING .claude/settings.json lacks, touching nothing
# else: the env keys the background-task wait depends on and one entry per workspace hook declared in scripts/hooks/ (the registry above). No hand-written hook entry is
# written or touched: the plugin registers shiploop's hooks (hooks/hooks.json), and a workspace
# scaffolded before that sheds its copies of them through templates/migration/migrate.sh.
component_settings_merge() {
  log "component: settings-merge (missing env and worktree keys into existing .claude/settings.json)"
  command -v jq >/dev/null 2>&1 || die "settings-merge needs jq (brew install jq)"
  mkdir -p .claude
  local target=".claude/settings.json"
  if [ ! -f "$target" ]; then
    warn "$target absent — nothing to merge into; run --component settings to create it fresh"
    return 0
  fi

  # ── env: the keys the background-task wait depends on, added only where absent ── A value the
  # operator already set (for the same key) is never touched. BASH_DEFAULT_TIMEOUT_MS sets how long a
  # foreground Bash runs before Claude Code moves it to the background, and BASH_MAX_TIMEOUT_MS the
  # ceiling an explicit `timeout` may ask for; together they keep a long command in the foreground,
  # where its result cannot be stranded. GOVERN_BG_WAIT_GUARD=1 states the stop guard's default.
  local tmp_env; tmp_env="$(mktemp)"
  if jq '
    (.env //= {})
    | reduce (["BASH_DEFAULT_TIMEOUT_MS", "1800000"], ["BASH_MAX_TIMEOUT_MS", "3600000"],
              ["GOVERN_BG_WAIT_GUARD", "1"]) as $kv
        (.; if (.env | has($kv[0])) then . else .env[$kv[0]] = $kv[1] end)
  ' "$target" > "$tmp_env"; then
    if ! diff -q "$target" "$tmp_env" >/dev/null 2>&1; then
      mv "$tmp_env" "$target"
      info "merged missing env keys into $target"
    else
      rm -f "$tmp_env"
    fi
  else
    rm -f "$tmp_env"
    die "jq failed to merge env keys into $target"
  fi

  # Runs on every merge, /shiploop:update included, which passes no --worktree-base:
  # resolve_worktree_base reads the value this workspace's own workspace.sh records.
  settings_local_paths
  settings_register_ws_hooks "$target"
  return 0
}

# probe_files: "installed-path<TAB>expected" for every file a run keeps byte-identical to what the
# plugin ships: the bootstrap resolver, the .githooks stubs (expected "stub:<hook>") and the
# workflows. Shared by --diff-only and the stamp gate so the two can never disagree.
probe_files() {
  local h f skdir skname
  printf 'scripts/lib/hub-resolve.sh\t%s\n' "$T/lib/hub-resolve.sh"
  for h in $GITHOOKS; do printf '.githooks/%s\tstub:%s\n' "$h" "$h"; done
  for f in "$T"/workflows/*.js; do
    [ -f "$f" ] && printf '.claude/workflows/%s\t%s\n' "$(basename "$f")" "$f"
  done
  for skdir in "$T"/skills/*/; do
    [ -f "$skdir/SKILL.md" ] || continue
    skname="$(basename "$skdir")"
    printf '.claude/skills/%s/SKILL.md\t%s/SKILL.md\n' "$skname" "$skdir"
  done
  if [ "$PROFILE" = "thin" ]; then
    for f in "$T"/rules/*.md; do
      [ -f "$f" ] && printf '.claude/rules/%s\t%s\n' "$(basename "$f")" "$f"
    done
  fi
  return 0
}

# migration_pending: 0 when the workspace still holds copied mechanism files (or registers
# shiploop's hooks by workspace path), as templates/migration/migrate.sh --check reports.
migration_pending() {
  [ -f "$T/migration/migrate.sh" ] || return 1
  local rc=0
  bash "$T/migration/migrate.sh" --workspace-dir "$WORKSPACE_DIR" --check >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 3 ]
}

# probe_current <installed> <expected>: 0 when the installed file is what probe_files expects.
probe_current() {
  [ -f "$1" ] || return 1
  case "$2" in
    stub:*) githook_stub "${2#stub:}" | cmp -s - "$1" ;;
    *)      cmp -s "$1" "$2" ;;
  esac
}

# workspace_converged: 0 iff every probe file is current and no migration is pending.
workspace_converged() {
  local installed expected
  while IFS=$'\t' read -r installed expected; do
    [ -n "$installed" ] || continue
    probe_current "$installed" "$expected" || return 1
  done < <(probe_files)
  ! migration_pending
}

# component_stamp: write scripts/lib/.harness-version, the hub VERSION this workspace was last
# converged against, which doctor compares with the installed plugin's. Only a whole run (all,
# config-merge) that leaves the workspace converged stamps it.
component_stamp() {
  case "$COMPONENT" in all|config-merge) ;; *) return 0 ;; esac
  if ! workspace_converged; then
    [ "$VERBOSE" -eq 1 ] && info "not stamping .harness-version — not converged (see --diff-only)"
    return 0
  fi
  local v; v="$(hub_version)"
  mkdir -p scripts/lib
  {
    printf '%s\n' "$v"
    printf '# Written by scaffold.sh — the hub VERSION this workspace was last synced against.\n'
    printf '# Compare with $(hub-VERSION) via doctor.sh to see if a bump is due.\n'
  } > scripts/lib/.harness-version
  [ "$VERBOSE" -eq 1 ] && info "stamped scripts/lib/.harness-version = $v"
  return 0
}

# ── Purge (dead workspace state) ────────────────────────────────────────────

# purge_removed — delete runtime state files nothing in the hub writes or reads any more. Reads
# templates/lib/purge.txt, one entry per non-comment line, in three forms:
#   <path>                  a workspace-relative path; a trailing `/` means a directory, walked file
#                           by file. It goes only when its bytes match the copy recorded in
#                           templates/migration/mechanism-hashes.txt.
#   <path> sha256:<hex>     a file the hub installed that is absent from that record. It goes only
#                           when its bytes hash to <hex>; the directories it leaves empty are pruned
#                           (never .claude, .claude/skills, .claude/commands, .claude/rules, scripts).
#   npm:<key> <command>     the package.json script <key>, deleted only when it equals <command>
#                           exactly. Needs jq and a package.json.
# Any other copy is kept and named (an npm script that differs stays untouched and silent). Copied
# mechanism files are not listed here: templates/migration/migrate.sh retires those.
#
# Two modes: "apply" (writer runs) removes; "warn" (standalone --verify, which
# must not write) only reports. Paths are relative to the workspace root, and
# every one is guarded against absolute/parent-escaping forms so a malformed
# manifest line can never reach outside the workspace.
purge_removed() {
  local mode="${1:-apply}"
  local manifest="$T/lib/purge.txt"
  [ -f "$manifest" ] || return 0
  local line count=0 f path want key cmd
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"; line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    path="$line"; want=""; key=""; cmd=""
    case "$line" in
      npm:*)
        key="${line#npm:}"; key="${key%% *}"
        cmd="${line#npm:"$key"}"; cmd="${cmd#"${cmd%%[![:space:]]*}"}"
        if [ -z "$key" ] || [ -z "$cmd" ]; then warn "purge: ignoring malformed npm entry: $line"; continue; fi
        command -v jq >/dev/null 2>&1 && [ -f package.json ] || continue
        [ "$(jq -r --arg k "$key" --arg c "$cmd" '(.scripts // {})[$k] == $c' package.json 2>/dev/null)" = "true" ] || continue
        if [ "$count" -eq 0 ]; then log "purge: removing dead workspace state"; fi
        count=$((count+1))
        if [ "$mode" = "warn" ]; then
          warn "retired-but-present: npm script '$key' (the next scaffold or /shiploop:update run removes it)"
          continue
        fi
        f="$(mktemp)"
        if jq --arg k "$key" 'del(.scripts[$k])' package.json > "$f"; then
          mv "$f" package.json; info "removed npm script '$key'"
        else
          rm -f "$f"; warn "purge: could not rewrite package.json to drop npm script '$key'"
        fi
        continue ;;
      *" sha256:"*)
        want="${line##* sha256:}"; path="${line% sha256:*}"
        path="${path%"${path##*[![:space:]]}"}" ;;
    esac
    case "$path" in /*|*..*) warn "purge: ignoring unsafe manifest path: $path"; continue ;; esac
    line="$path"
    [ -e "$line" ] || continue
    if [ "$count" -eq 0 ]; then log "purge: removing dead workspace state"; fi
    count=$((count+1))
    if [ "$mode" = "warn" ]; then
      warn "retired-but-present: $line (the next scaffold or /shiploop:update run removes it)"
      continue
    fi
    if [ -d "$line" ] && [ ! -L "$line" ]; then
      local removed=0 kept_here=0
      while IFS= read -r f; do
        if purge_pristine "$f"; then
          rm -f -- "$f"; removed=$((removed+1))
        else
          warn "retired by the hub but kept (unrecognized content): $f"; kept_here=$((kept_here+1))
        fi
      done < <(find "$line" \( -type f -o -type l \) 2>/dev/null)
      find "$line" -depth -type d -empty -delete 2>/dev/null || true
      info "removed $line ($removed file(s) removed, $kept_here kept)"
    elif { [ -n "$want" ] && purge_hash_is "$line" "$want"; } || { [ -z "$want" ] && purge_pristine "$line"; }; then
      rm -f -- "$line"
      info "removed $line"
      if [ -n "$want" ]; then purge_prune_dirs "$line"; fi
    else
      warn "retired by the hub but kept (unrecognized content): $line"
    fi
  done < "$manifest"
  if [ "$count" -gt 0 ] && [ "$mode" != "warn" ]; then
    info "purged $count retired path(s)"
  fi
  return 0
}

# purge_hash_is <file> <hex>: is <file> a regular file whose bytes hash to <hex>?
purge_hash_is() {
  local file="$1" want="$2" h
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  h="$(shasum -a 256 "$file" 2>/dev/null | cut -d' ' -f1)" || return 1
  [ -n "$h" ] && [ "$h" = "$want" ]
}

# purge_prune_dirs <removed-file>: remove the parent directories the file left empty, deepest
# first, stopping at the first one that still holds anything or is a protected workspace dir.
purge_prune_dirs() {
  local d
  d="$(dirname "$1")"
  while [ "$d" != "." ] && [ "$d" != "/" ]; do
    case "$d" in .claude|.claude/skills|.claude/commands|.claude/rules|scripts) break ;; esac
    rmdir "$d" 2>/dev/null || break
    d="$(dirname "$d")"
  done
  return 0
}

# purge_pristine <installed-path>: are the bytes a copy the hub recorded? A symlink, a missing
# record or a miss all mean "keep".
purge_pristine() {
  local file="$1" manifest="$T/migration/mechanism-hashes.txt" h
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  [ -f "$manifest" ] || return 1
  h="$(shasum -a 256 "$file" 2>/dev/null | cut -d' ' -f1)" || return 1
  [ -n "$h" ] || return 1
  grep -Fq "$h  $file" "$manifest"
}

# ── Verification ────────────────────────────────────────────────────────────

verify_scripts() {
  log "verify: bash -n over installed scripts"
  local fail=0 f
  while IFS= read -r f; do
    if ! bash -n "$f" 2>/tmp/scaffold_bashn.err; then
      warn "syntax error: $f"
      sed 's/^/         /' /tmp/scaffold_bashn.err >&2
      fail=1
    fi
  done < <(find scripts .githooks -name '*.sh' -o -name 'pre-push' -o -name 'prepare-commit-msg' -o -name 'pre-commit' 2>/dev/null)
  if [ "$fail" -ne 0 ]; then die "verification failed (see errors above)"; fi
  info "all scripts parse OK"

  log "verify: source scripts/lib/workspace.sh"
  if bash -c "source scripts/lib/workspace.sh && echo REPOS=\${REPOS[*]}" >/dev/null 2>&1; then
    info "workspace.sh sources cleanly"
  else
    die "workspace.sh failed to source"
  fi
}

# ── --diff-only mode ────────────────────────────────────────────────────────
# Report, without writing anything, whether the bootstrap resolver, the .githooks stubs and the
# workflows match what the plugin ships, whether copied mechanism files still await the
# migration, and what config the merge tier would add. Exit 0 if nothing is behind, exit 3 if
# anything is.
# config_drift_report — read-only report on the components that are NOT byte-comparable
# (config + seeds). Deliberately does NOT set the exit-3 drift flag and does NOT gate the
# version stamp: a customized CLAUDE.md or an operator-added npm script is a permanent,
# CORRECT difference, and folding it into the converge signal would leave every real
# workspace reporting "behind" forever. This exists so the drift is VISIBLE — the old
# behavior was silence, which is how a fleet stayed 3 releases behind on config without
# any surface ever saying so.
config_drift_report() {
  local notes=""

  if [ -f package.json ] && command -v jq >/dev/null 2>&1; then
    local missing_scripts
    missing_scripts="$(jq -r '
      (.scripts // {}) as $have
      | $want | map(. as $k | select($have | has($k) | not)) | join(", ")
    ' --argjson want "$(harness_scripts | cut -f1 | jq -R -s 'split("\n") | map(select(length > 0))')" package.json 2>/dev/null)"
    [ -n "$missing_scripts" ] && notes+="  package.json    missing script(s): $missing_scripts"$'\n'
  fi

  if [ -f scripts/lib/workspace.sh ]; then
    local knobs="" kline kvar
    while IFS= read -r kline || [ -n "$kline" ]; do
      case "$kline" in \#*|"") continue ;; *__*__*) continue ;; esac
      kvar="$(printf '%s' "$kline" | sed -nE 's/^(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2/p')"
      [ -n "$kvar" ] || continue
      case " META_NAME ROOT_PM GITHUB_ORG REPOS REPO_CMDS REPO_PORTS WORKTREE_BASE SLOT_PORT_STEP SHIPLOOP_PROFILE " in
        *" $kvar "*) continue ;;
      esac
      grep -qE "^[[:space:]]*(export[[:space:]]+)?$kvar=" scripts/lib/workspace.sh || knobs+="$kvar "
    done < "$T/lib/workspace.sh"
    [ -n "$knobs" ] && notes+="  workspace.sh    knob(s) added since scaffold: $knobs"$'\n'
  fi

  [ -f README.md ] || notes+="  README.md       absent (a bump would create one)"$'\n'

  local sname sdest
  for sname in CLAUDE.md CLAUDE-APPENDIX.md learnings.md focus.md tickets.md tickets-parked.md; do
    case "$sname" in tickets.md|tickets-parked.md|focus.md) sdest="queue/$sname" ;; *) sdest="$sname" ;; esac
    [ -f "$T/seed/$sname" ] || continue
    if [ ! -f "$sdest" ]; then
      notes+="  $sdest — absent (a bump would seed it)"$'\n'
    elif ! diff -q "$sdest" "$T/seed/$sname" >/dev/null 2>&1; then
      if seed_pristine "$sdest" "$sname"; then
        notes+="  $sdest — unedited older seed (a bump upgrades it losslessly)"$'\n'
      fi
      # Customized seeds are intentionally silent: that difference is the operator's work.
    fi
  done

  if [ -n "$notes" ]; then
    log "config + seeds (not byte-comparable; reported, not counted as drift):"
    printf '%s' "$notes" >&2
  else
    log "config + seeds: nothing outstanding"
  fi
  return 0
}

diff_only() {
  local behind=0 drift=0 details="" installed expected line
  while IFS=$'\t' read -r installed expected; do
    [ -n "$installed" ] || continue
    probe_current "$installed" "$expected" && continue
    drift=$((drift+1)); details+="$installed "
  done < <(probe_files)
  if [ "$drift" -eq 0 ]; then
    log "resolver, git hook stubs, workflows: in-sync"
  else
    log "resolver, git hook stubs, workflows: behind ($drift file(s))"
    [ "$VERBOSE" -eq 1 ] && info "  $details"
    behind=1
  fi
  if [ -f "$T/migration/migrate.sh" ]; then
    line="$(bash "$T/migration/migrate.sh" --workspace-dir "$WORKSPACE_DIR" --check 2>/dev/null)" && rc=0 || rc=$?
    if [ "$rc" -eq 3 ]; then
      log "copied mechanism files: $line (templates/migration/migrate.sh --dry-run shows the plan)"
      behind=1
    else
      log "copied mechanism files: none"
    fi
  fi
  config_drift_report
  local stamp="scripts/lib/.harness-version" workspace_v="unknown"
  if [ -f "$stamp" ]; then workspace_v="$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$stamp")"; fi
  local hub_v; hub_v="$(hub_version)"
  log "hub VERSION=$hub_v  workspace stamp=$workspace_v"
  if [ "$behind" -eq 1 ]; then exit 3; fi
  exit 0
}

if [ "$DIFF_ONLY" -eq 1 ]; then
  diff_only
fi

# ── Standalone --verify (read-only against an already-scaffolded workspace) ─
# When VERIFY_ONLY was resolved above, run the verification checks without
# touching a byte on disk (no component_dirs, no writer). Nothing here needs
# --org or --repos — it's a health probe on the existing install.
if [ "$VERIFY_ONLY" -eq 1 ]; then
  log "verify-only mode (no writes) — probing existing scaffold at $WORKSPACE_DIR"
  verify_scripts
  purge_removed warn
  log "verify: standalone check complete"
  exit 0
fi

# ── Main dispatch ───────────────────────────────────────────────────────────

case "$COMPONENT" in all|config-merge|githooks) githooks_preflight ;; esac
component_dirs
# Shed anything the hub used to install and has since retired. Runs on EVERY writer
# invocation (fresh scaffold, single-component refresh, /shiploop:update) so an old
# install converges on the current footprint no matter which component is bumped.
purge_removed apply

case "$COMPONENT" in
  all)
    component_workspace_sh
    component_bootstrap
    component_githooks
    component_workflows
    component_rules
    component_seeds
    component_readme
    component_gitignore
    component_package_json
    component_settings
    ;;
  workspace-sh)   component_workspace_sh ;;
  bootstrap)      component_bootstrap ;;
  githooks)       component_githooks ;;
  workflows)      component_workflows ;;
  rules)          component_rules ;;
  seeds)          component_seeds ;;
  readme)         component_readme ;;
  gitignore)      component_gitignore ;;
  package-json)   component_package_json ;;
  settings)       component_settings ;;
  settings-merge) component_settings_merge ;;
  # The merge tier: additive, idempotent, never clobber operator content. config-merge is what
  # /shiploop:update runs so an existing workspace converges on everything the plugin does not
  # serve itself.
  package-json-merge) component_package_json_merge ;;
  workspace-sh-merge) component_workspace_sh_merge ;;
  config-merge)
    component_bootstrap
    component_githooks
    component_workflows
    component_rules
    component_seeds
    component_readme
    component_gitignore
    component_package_json_merge
    component_workspace_sh_merge
    component_settings_merge
    ;;
  stamp)          : ;;    # component_stamp runs below
  *) die "unknown component: $COMPONENT" ;;
esac

# Update-channel stamp, which doctor compares against the plugin's VERSION.
component_stamp

# ── Optional git init + initial commit ──────────────────────────────────────
if [ "$DO_GIT_INIT" -eq 1 ]; then
  if [ ! -d .git ]; then
    log "git init"
    git init -q
    git config core.hooksPath .githooks
    # `git add` is ATOMIC over its pathspec: one missing path aborts the whole call and stages
    # NOTHING. `validation` is not produced by any component, so this list always contained a
    # non-existent path — and with `2>/dev/null || true` swallowing the error, `--git-init` has been
    # silently producing an EMPTY initial commit. Filter to paths that exist before staging.
    git_add_paths=""
    for p in scripts .githooks governor package.json .gitignore .worktrees/.gitkeep \
             queue learnings.md CLAUDE.md CLAUDE-APPENDIX.md README.md \
             .claude/settings.json .claude/commands .claude/agents .claude/skills .claude/workflows .claude/rules validation; do
      [ -e "$p" ] && git_add_paths="$git_add_paths $p"
    done
    # shellcheck disable=SC2086 — deliberate word splitting into a pathspec list.
    if [ -n "$git_add_paths" ] && git add $git_add_paths; then
      # The commit runs the workspace's .githooks stubs, which find the plugin through the resolver;
      # point it at the plugin doing this scaffold, so the commit lands even where nothing else
      # resolves one yet (a plugin loaded with --plugin-dir, no skills-directory link).
      if [ -f "$SCRIPT_DIR/templates/lib/hub-resolve.sh" ] && [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ]; then
        _scaffold_plugin="$SCRIPT_DIR"
      else
        _scaffold_plugin="${SHIPLOOP_PLUGIN_ROOT:-}"
      fi
      if SHIPLOOP_PLUGIN_ROOT="$_scaffold_plugin" git -c user.email=scaffold@shiploop -c user.name=scaffold \
          commit -q -m "chore: scaffold meta-repo workspace tooling (governor, worktrees, tickets, hooks)"; then
        info "initial commit created ($(git ls-files | wc -l | tr -d ' ') files)"
      else
        warn "the initial commit failed (see git's message above); the files are staged: commit them by hand"
      fi
    else
      warn "nothing staged — skipping the initial commit"
    fi
  else
    info "git already initialized — skipping init"
  fi
fi

# ── First-session marker ────────────────────────────────────────────────────
# A workspace this run seeded gets .git/shiploop-first-session (never committed): the ability-habit
# hook (hooks/ability-habit.sh) reads it at the first session start, asks the session to offer the
# user one repeated action turned into a script or skill, and removes it. A refresh of an existing
# workspace writes none, so a workspace scaffolded before the marker existed never hears it.
if [ "$SEEDED_CLAUDE" -eq 1 ] && [ -d .git ]; then
  : > .git/shiploop-first-session 2>/dev/null || true
fi

# ── Propagate sub-repo commit hooks (attribution + optional lint-fix) ────────
# Moves setup's Phase-3 hook loop into the scaffolder, so a fresh setup no longer
# spends a model turn driving it by hand. Only for a full scaffold (COMPONENT=all —
# fresh or a whole-refresh bump); standalone component runs skip it. wrap.sh passes
# --skip-subrepo-hooks: it MUST NOT mutate the moved sub-repo's .git/hooks while its
# byte-identical rollback is still armed (that would leave hook residue if the wrap
# rolled back or the undo script ran) — wrap-mode setup installs them in W4, after
# the rollback point retires. Isolated in a subshell (source + set changes never
# leak) and best-effort. worktree/new.sh re-runs the same installers per worktree.
if [ "$SKIP_SUBREPO_HOOKS" -eq 0 ] && [ "$COMPONENT" = "all" ] \
   && [ -f scripts/lib/workspace.sh ] && [ -f "$T/lib/githooks.sh" ]; then
  log "propagating sub-repo commit hooks"
  (
    set +e
    # shellcheck disable=SC1091
    . scripts/lib/workspace.sh
    # shellcheck disable=SC1091
    . "$T/lib/githooks.sh"
    for _r in "${REPOS[@]}"; do
      [ -d "$META_ROOT/$_r/.git" ] || [ -f "$META_ROOT/$_r/.git" ] || continue
      if subrepo_hooks_off "$META_ROOT/$_r"; then
        info "  – $_r: no hooks (git config shiploop.hooks is false in this repo)"
        continue
      fi
      if install_subrepo_attribution_hook "$META_ROOT" "$META_ROOT/$_r" >/dev/null 2>&1; then
        info "  ✓ $_r: attribution hook"
      else
        info "  – $_r: attribution hook skipped"
      fi
      if install_subrepo_pre_commit_hook "$META_ROOT" "$META_ROOT/$_r" >/dev/null 2>&1; then
        info "  ✓ $_r: pre-commit hook"
      else
        info "  – $_r: pre-commit hook skipped"
      fi
    done
  ) || true
fi

# ── Verify (bash -n over the installed tree) ────────────────────────────────
if [ "$DO_VERIFY" -eq 1 ]; then
  verify_scripts
fi

log "scaffold: done (component=$COMPONENT workspace=$WORKSPACE_DIR)"
