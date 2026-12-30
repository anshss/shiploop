#!/usr/bin/env bash
# wrap.sh — wrap-in-place transform for /shiploop:setup.
#
# Turns the CURRENT git repo into a shiploop workspace WITHOUT the empty-parent
# ritual: it moves the repo's contents into a subfolder of the same path, then
# scaffolds the workspace root where the repo used to be. The outer path stays
# stable (~/code/myproject remains what you cd into; the repo now lives at
# ~/code/myproject/<name>/).
#
# ── Architecture (load-bearing) ──────────────────────────────────────────────
# The ENTIRE preflight → move → verify → scaffold → verify → rollback sequence
# is ONE script invoked in a single call. The rollback trap is armed from before
# the first move to after the final verify, so a Ctrl-C or crash at ANY point
# leaves the repo either fully wrapped or fully restored — NEVER half-disassembled.
# commands/setup.md invokes this; it never orchestrates the moves itself.
#
# This is NOT a workspace mechanism script — it is a one-time setup-time transform
# run from the plugin/hub. It is intentionally not installed into scaffolded
# workspaces (it lives in templates/lib/, which scaffold does not auto-copy).
#
# ── Exit codes (setup.md branches on these) ─────────────────────────────────
#   0  wrapped + scaffolded OK (with --preflight: all checks pass, nothing touched)
#   1  transform failed mid-flight — trap rolled the layout back; .wrap-undo.sh kept
#   2  usage / argument error (nothing touched)
#   3  hard preflight refusal, no override (nothing touched)
#   4  subfolder-name collision (setup.md re-prompts for a name)
#   5  warn+confirm preflight not yet confirmed (setup.md asks, re-invokes with --confirm-*)
#
# ── --preflight (read-only) ──────────────────────────────────────────────────
# Runs ONLY the preflight checks and exits — nothing is moved or written. Same
# exit codes (0/3/4/5) and the same NEEDS-CONFIRM[--confirm-x] lines, so setup.md
# can surface EVERY refusal and confirm-item during its single upfront interview
# instead of pausing mid-transform. Only --name is required (--org/--repos are
# scaffold inputs and not needed for the checks).
#
# ── Test seams (env, undocumented for users) ────────────────────────────────
#   WRAP_TEST_FAIL_AT=<moving|pre-rename|renamed|scaffolding>  force failure at a phase
#   WRAP_TEST_HANG_BEFORE_RENAME=1                             sleep before the rename (for SIGINT injection)
#
# ── --greenfield mode ─────────────────────────────────────────────────────────
# A second mode of THIS script (not a new script) for the mirror-image case: fresh mode
# found ZERO sub-repos, so there is no existing repo to wrap — one must be materialized.
# Reuses the dangerous parts (staging move, pre-written undo, rollback trap, scaffold
# invocation, final verify); skips the git-repo-specific preflight and verify_move, which
# assert things about a repo that does not exist yet.
#
#   wrap.sh --greenfield --name <N> [--org <ORG>] [--move "<e1> <e2> …"] [--preflight] [--yes]
#
# Order: write undo -> move ONLY --move entries into staging, rename staging to <N> (empty
# --move = just an empty <N>) -> git init -q in <N> -> if <N> has no non-.git content, write
# a one-line README.md -> git add -A + commit (operator identity, falling back to
# -c user.email=scaffold@shiploop -c user.name=scaffold when unset) -> detect-inputs.sh
# --mode fresh (run AFTER the move, so a just-moved package.json is visible) -> run_scaffold
# with the resulting repos_spec -> verify_final. Greenfield's undo differs from wrap's: it
# restores only the originally-moved entries to root, then rm -rf's <N> INCLUDING the .git
# this mode created — there is no pre-existing repo to preserve, unlike wrap-in-place.
#
# ── --beside mode ─────────────────────────────────────────────────────────────
# The default for an existing repo: nothing in the repo moves. The workspace is a new sibling
# folder holding the usual layout, with the repo linked in as its one sub-repo:
#
#   wrap.sh --beside --name <N> [--beside-dir <path>] [--org <ORG>] --repos <spec> [--preflight] [--yes]
#
# <path> defaults to <repo's parent>/<N>-workspace. Order: preflight (repo root with a .git
# directory; <path> absent or empty, outside the repo; a pointer already naming a live workspace
# refuses) -> mkdir <path> -> <path>/<N> as an absolute symlink to the repo -> scaffold.sh
# --workspace-dir <path> --git-init (sub-repo hooks skipped, setup installs them once this
# succeeds) -> <repo>/.git/shiploop-workspace holds one line, <path>, so a session opened inside
# the repo is told where the workspace is -> verify (repo HEAD, branch and status unchanged; the
# link gitignored and untracked at the workspace root). --preflight prints `beside_dir=<path>` and
# `worktree_base=<path>/.wt` on stdout. Rollback removes <path> (its contents when it existed
# empty) and the pointer this run wrote; the repo's tree, .git and history are never written,
# so there is no undo script and no manifest in the repo.
#
set -uo pipefail

# ── Constants ────────────────────────────────────────────────────────────────
UNDO_FILE=".wrap-undo.sh"
MANIFEST_FILE=".wrap-manifest"
STAGING_GLOB=".wrap-staging.*"

# Top-level paths scaffold.sh creates (its --git-init `git add` set + component
# dirs + seeds). Baked into the undo manifest BEFORE scaffold runs so the manifest
# exists for the whole scaffolding window (a hard SIGKILL mid-scaffold still leaves
# a usable .wrap-undo.sh). Post-scaffold reconciliation appends anything extra.
SCAFFOLD_TOPLEVEL=".git scripts governor .githooks queue .claude .worktrees validation package.json .gitignore CLAUDE.md learnings.md README.md"

# ── Logging ──────────────────────────────────────────────────────────────────
log()  { printf '── %s\n' "$*" >&2; }
info() { printf '   %s\n' "$*" >&2; }
warn() { printf '!! %s\n' "$*" >&2; }
refuse() { printf 'REFUSE: %s\n' "$*" >&2; exit 3; }

# ── Args ─────────────────────────────────────────────────────────────────────
WORKSPACE_DIR=""
NAME=""
PM="npm"
ORG=""
REPOS_SPEC=""
MERGE_ALLOWLIST=""
AUTONOMY=""            # --autonomy, passed to scaffold.sh (its default: pr-only)
PROJECT_FILE=""        # --project-file, passed to scaffold.sh (the "This project" text)
CLAUDE_SECTION=1       # 0 = --no-claude-section, passed to scaffold.sh
WORKTREE_BASE=""
SCAFFOLD=""
PROFILE=""             # --profile thin|full, passed to scaffold.sh (its default: thin for a new workspace)
TEMPLATES_DIR=""
KEEP_UNDO=0
DETECT=0
PREFLIGHT_ONLY=0
YES=0
GREENFIELD=0
MOVE_LIST=""
BESIDE=0
BESIDE_DIR=""
# Confirm flags for the warn+confirm preflights.
CONFIRM_CLOUD=0
CONFIRM_NESTED=0
CONFIRM_SYMLINKS=0
CONFIRM_LIVE_WRITER=0
CONFIRM_MAINTENANCE=0

usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    --workspace-dir)     WORKSPACE_DIR="$2"; shift 2 ;;
    --name)              NAME="$2"; shift 2 ;;
    --pm)                PM="$2"; shift 2 ;;
    --org)               ORG="$2"; shift 2 ;;
    --repos)             REPOS_SPEC="$2"; shift 2 ;;
    --merge-allowlist)   MERGE_ALLOWLIST="$2"; shift 2 ;;
    --worktree-base)     WORKTREE_BASE="$2"; shift 2 ;;
    --profile)           PROFILE="$2"; shift 2 ;;
    --autonomy)          AUTONOMY="$2"; shift 2 ;;
    --project-file)      PROJECT_FILE="$2"; shift 2 ;;
    --no-claude-section) CLAUDE_SECTION=0; shift ;;
    --scaffold)          SCAFFOLD="$2"; shift 2 ;;
    --templates)         TEMPLATES_DIR="$2"; shift 2 ;;
    --keep-undo)         KEEP_UNDO=1; shift ;;
    --detect)            DETECT=1; shift ;;
    --preflight)         PREFLIGHT_ONLY=1; shift ;;
    --yes|-y)            YES=1; shift ;;
    --greenfield)        GREENFIELD=1; shift ;;
    --move)              MOVE_LIST="$2"; shift 2 ;;
    --beside)            BESIDE=1; shift ;;
    --beside-dir)        BESIDE_DIR="$2"; shift 2 ;;
    --confirm-cloud-sync)   CONFIRM_CLOUD=1; shift ;;
    --confirm-nested)       CONFIRM_NESTED=1; shift ;;
    --confirm-symlinks)     CONFIRM_SYMLINKS=1; shift ;;
    --confirm-live-writer)  CONFIRM_LIVE_WRITER=1; shift ;;
    --confirm-maintenance)  CONFIRM_MAINTENANCE=1; shift ;;
    -h|--help)           usage ;;
    *) printf 'wrap.sh: unknown arg: %s\n' "$1" >&2; exit 2 ;;
  esac
done

# scaffold.sh runs after the move, so a bad value is caught here, before anything is touched.
case "$AUTONOMY" in ""|observe|pr-only|auto) ;; *) printf 'wrap.sh: --autonomy must be observe|pr-only|auto (got: %s)\n' "$AUTONOMY" >&2; exit 2 ;; esac
if [ -n "$PROJECT_FILE" ]; then
  case "$PROJECT_FILE" in /*) ;; *) PROJECT_FILE="$PWD/$PROJECT_FILE" ;; esac
  [ -f "$PROJECT_FILE" ] || { printf 'wrap.sh: --project-file does not exist: %s\n' "$PROJECT_FILE" >&2; exit 2; }
fi

# Resolve workspace dir (the repo root to wrap). pwd -P (physical path) so it matches
# git's `rev-parse --show-toplevel`, which resolves symlinks (e.g. macOS /var ->
# /private/var). A logical-path mismatch would false-trip the "not at repo root" refusal.
[ -n "$WORKSPACE_DIR" ] || WORKSPACE_DIR="$(pwd)"
WORKSPACE_DIR="$(cd "$WORKSPACE_DIR" 2>/dev/null && pwd -P)" || { printf 'wrap.sh: bad --workspace-dir\n' >&2; exit 2; }
cd "$WORKSPACE_DIR" || { printf 'wrap.sh: cannot cd into workspace dir\n' >&2; exit 2; }

# ── Mode detection (the setup-entry six-row table) ───────────────────────────
# Single tested source of truth for what /shiploop:setup should do in this folder.
# Prints exactly one token; setup.md branches on it.
#   upgrade           already a shiploop workspace (scripts/lib/workspace.sh present)
#   wrap              at the ROOT of a git repo whose .git is a DIRECTORY  → offer wrap-in-place
#   fresh             not inside any git repo                              → existing fresh scaffold
#   refuse:gitfile    .git is a FILE (linked worktree / submodule)         → refuse
#   refuse:bare       bare repository                                       → refuse
#   refuse:below-root inside a git repo but below its root                 → refuse (cd to root)
detect_mode() {
  if [ -f scripts/lib/workspace.sh ]; then echo upgrade; return; fi
  if [ -f .git ]; then echo refuse:gitfile; return; fi
  # Bare repo first: it has no working tree, so `--show-toplevel` is empty and would
  # otherwise look like "not a repo" (fresh).
  if [ "$(git rev-parse --is-bare-repository 2>/dev/null || true)" = "true" ]; then echo refuse:bare; return; fi
  local toplevel; toplevel="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -z "$toplevel" ]; then echo fresh; return; fi
  if [ -d .git ] && [ "$toplevel" = "$WORKSPACE_DIR" ]; then echo wrap; return; fi
  echo refuse:below-root
}

if [ "$DETECT" -eq 1 ]; then
  detect_mode
  exit 0
fi

[ -n "$NAME" ] || { printf 'wrap.sh: --name <subfolder> is required\n' >&2; exit 2; }
if [ "$PREFLIGHT_ONLY" -eq 0 ]; then
  # --org may be empty: a repo with no remote has none.
  # Greenfield computes REPOS_SPEC itself from detect-inputs.sh AFTER the move (a
  # package.json that just moved in is invisible before then) — not a caller input.
  if [ "$GREENFIELD" -eq 0 ]; then
    [ -n "$REPOS_SPEC" ] || { printf 'wrap.sh: --repos is required (forwarded to scaffold)\n' >&2; exit 2; }
  fi
fi

# Resolve scaffold.sh + templates (defaults relative to this script: templates/lib/wrap.sh).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -n "$SCAFFOLD" ] || SCAFFOLD="$SCRIPT_DIR/../../scaffold.sh"
[ -f "$SCAFFOLD" ] || { printf 'wrap.sh: scaffold.sh not found (pass --scaffold): %s\n' "$SCAFFOLD" >&2; exit 2; }
[ -z "$TEMPLATES_DIR" ] && [ -d "$SCRIPT_DIR/.." ] && TEMPLATES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# ── Transform state (read by the rollback trap) ─────────────────────────────
PHASE="preflight"
STAGING=""
FAIL_REASON=""

# ── Rollback machinery ───────────────────────────────────────────────────────
# Move every top-level entry of $1 back into the workspace root (cwd). NUL-safe,
# handles dotfiles and names with spaces. No subshell (process substitution) so a
# failing mv is visible to the caller.
_restore_from_dir() {
  local src="$1" e
  local -a es=()
  [ -d "$src" ] || return 0
  while IFS= read -r -d '' e; do es+=("$e"); done < <(find "$src" -maxdepth 1 -mindepth 1 -print0)
  for e in "${es[@]:-}"; do
    [ -n "$e" ] || continue
    mv -- "$e" ./ 2>/dev/null || warn "rollback: could not move $e back"
  done
}

# Greenfield-only restore: move back ONLY the entries that were originally moved
# (never .git or the synthetic README this mode writes — those never existed at
# the root), then rm -rf the whole $NAME dir. Unlike wrap's _restore_from_dir,
# this must NOT sweep every top-level entry of $NAME back — that would drag the
# .git this mode created out into the workspace root as a loose directory.
_restore_greenfield() {
  local m
  for m in $MOVE_LIST; do
    [ -n "$m" ] || continue
    [ -e "$NAME/$m" ] && { mv -- "$NAME/$m" ./ 2>/dev/null || warn "rollback: could not move $m back"; }
  done
  rm -rf -- "$NAME" 2>/dev/null || warn "rollback: could not remove $NAME"
}

# Delete scaffold outputs left at root (everything EXCEPT the wrapped subfolder and
# the wrap artifacts). Used by the scaffolding-phase rollback, where the manifest
# may not be finalized yet — so it works purely from the invariant "after a good
# move, the only legit non-scaffold root entry is <name>".
_delete_scaffold_outputs() {
  local e b
  local -a es=()
  while IFS= read -r -d '' e; do es+=("$e"); done < <(find . -maxdepth 1 -mindepth 1 -print0)
  for e in "${es[@]:-}"; do
    [ -n "$e" ] || continue
    b="$(basename "$e")"
    case "$b" in
      "$NAME"|"$UNDO_FILE"|"$MANIFEST_FILE"|.wrap-staging.*) continue ;;
    esac
    rm -rf -- "$e" 2>/dev/null || warn "rollback: could not remove $e"
  done
}

rollback_and_exit() {
  local ec="${1:-1}"
  # Ignore INT/TERM for the whole restore rather than disarming to the default:
  # SIG_IGN discards any duplicate or in-flight signal (a second INT cannot
  # reenter the handler or kill the shell mid-restore), and the mv/find children
  # inherit the ignore, so nothing interrupts the moves. Once entered, the
  # rollback completes.
  trap '' INT TERM
  trap - ERR EXIT
  case "$PHASE" in
    preflight|done)
      : ;;   # nothing moved (preflight) or already succeeded+cleaned (done)
    beside)
      # nothing in the repo moved: drop the workspace this run made and the pointer it wrote
      _rollback_beside
      warn "beside install FAILED: ${FAIL_REASON:-unknown}; the repo was not touched and $BESIDE_DIR was removed."
      exit "$ec"
      ;;
    moving|pre-rename)
      # entries are (partly) in staging; move them back, drop staging
      _restore_from_dir "$STAGING"
      rmdir "$STAGING" 2>/dev/null || true
      ;;
    renamed)
      # staging was renamed to <name>; move its entries back, drop <name>
      if [ "$GREENFIELD" -eq 1 ]; then
        _restore_greenfield
      else
        _restore_from_dir "$NAME"
        rmdir "$NAME" 2>/dev/null || true
      fi
      ;;
    scaffolding)
      # scaffold (partly) ran; delete its outputs, then move <name> back
      _delete_scaffold_outputs
      if [ "$GREENFIELD" -eq 1 ]; then
        _restore_greenfield
      else
        _restore_from_dir "$NAME"
        rmdir "$NAME" 2>/dev/null || true
      fi
      ;;
  esac
  # Drop the (now-stale) manifest: post-rollback the paths it lists (.git,
  # package.json, CLAUDE.md, …) name the RESTORED ORIGINAL repo, not scaffold
  # output — so a subsequent run of the retained .wrap-undo.sh must NOT act on
  # them. With the manifest gone the retained undo script is a safe no-op, while
  # still satisfying the contract that .wrap-undo.sh stays on failure.
  rm -f "$MANIFEST_FILE" 2>/dev/null || true
  warn "wrap FAILED (phase=$PHASE): ${FAIL_REASON:-unknown} — original layout restored."
  [ -f "$UNDO_FILE" ] && warn "manual undo still available (safe no-op after this rollback): $WORKSPACE_DIR/$UNDO_FILE"
  exit "$ec"
}

abort()     { FAIL_REASON="$1"; rollback_and_exit 1; }
on_signal() { FAIL_REASON="interrupted by signal"; rollback_and_exit 1; }

# ── Preflight helpers ────────────────────────────────────────────────────────
# Warn+confirm findings accumulate here; if any remain unconfirmed we exit 5 with
# all of them listed so setup.md can ask once and re-invoke with the flags.
NEEDS_CONFIRM=()

# Read a [core] key from a RAW git config file without invoking git on the repo.
# Critical: an absolute core.worktree that points at a missing path makes EVERY
# `git ...` invocation from inside the repo fail ("fatal: Invalid path") — even
# `git config --file` (git still does repository discovery first). So the only way
# to see a poisoning core.worktree is to parse the ini ourselves. Section-aware:
# `[core]`, `[remote "x"]`, etc. Prints the value (empty if unset).
raw_core_key() { # <config-file> <key>
  [ -f "$1" ] || return 0
  awk -v key="$(printf '%s' "$2" | tr 'A-Z' 'a-z')" '
    function trim(s){ sub(/^[ \t]+/,"",s); sub(/[ \t]+$/,"",s); return s }
    /^[ \t]*\[/ { s=$0; sub(/^[ \t]*\[[ \t]*/,"",s); sub(/[ \t"\]].*$/,"",s); section=tolower(s); next }
    {
      if (section=="core") {
        low=tolower($0)
        if (low ~ "^[ \t]*" key "[ \t]*=") { v=$0; sub(/^[ \t]*[^=]*=[ \t]*/,"",v); print trim(v); exit }
      }
    }
  ' "$1"
}

# Resolve a symlink target to an absolute path (best-effort, portable). Prints the
# resolved absolute path of the target's directory + basename, or empty on failure.
resolve_symlink_abs() {
  local link="$1" tgt dir base
  tgt="$(readlink "$link" 2>/dev/null)" || return 1
  case "$tgt" in
    /*) printf '%s' "$tgt"; return 0 ;;
  esac
  dir="$(dirname "$link")"
  base="$(basename "$tgt")"
  local tdir="$dir/$(dirname "$tgt")"
  local resolved
  resolved="$(cd "$tdir" 2>/dev/null && pwd)" || return 1
  printf '%s/%s' "$resolved" "$base"
}

preflight() {
  log "wrap preflight (all fail-closed) — $WORKSPACE_DIR"

  # 3 (early) — .git must be a DIRECTORY. A .git FILE is a linked worktree /
  # submodule checkout; wrapping it corrupts the main repo's back-pointers.
  if [ -f .git ]; then
    local mainrepo
    mainrepo="$(sed -n 's/^gitdir: //p' .git 2>/dev/null | sed -n '1p')"
    refuse ".git is a FILE (linked worktree or submodule checkout) — wrapping it would corrupt the main repo. Main repo gitdir: ${mainrepo:-<unreadable>}. Out of scope for v1."
  fi
  [ -d .git ] || refuse "no .git directory here — not at the root of a git repo. cd to the repo root and re-run."

  # 5 (moved EARLY — must run before any git command) — absolute-path git config
  # that a relocation would strand. Read RAW: a bad core.worktree poisons every
  # `git ...` from inside the repo, so a git-based read would silently miss it.
  local cw ch
  cw="$(raw_core_key .git/config worktree)"
  if [ -n "$cw" ]; then
    refuse "local git config sets core.worktree ($cw) — relocating would strand it. Remove it (git config --local --unset core.worktree) or wrap manually. v1 does not auto-repair."
  fi
  ch="$(raw_core_key .git/config hooksPath)"
  case "$ch" in
    /*) refuse "local git config sets an ABSOLUTE core.hooksPath ($ch) — relocating would strand it. Make it relative or unset it first." ;;
  esac
  # includeIf gitdir with an absolute path in local config
  if [ -f .git/config ] && grep -Eiq '^[[:space:]]*\[includeif "gitdir:/' .git/config 2>/dev/null; then
    refuse "local git config has an [includeIf \"gitdir:/abs...\"] section — an absolute gitdir condition breaks on relocation. Remove/relativize it first."
  fi
  # submodule configs — absolute worktree/hooksPath only (a submodule ALWAYS has a
  # RELATIVE core.worktree pointing back at its checkout; that is normal and moves fine).
  if [ -d .git/modules ]; then
    local smc smw smh
    while IFS= read -r smc; do
      [ -n "$smc" ] || continue
      smw="$(raw_core_key "$smc" worktree)"
      case "$smw" in /*) refuse "submodule config $smc sets an ABSOLUTE core.worktree ($smw) — relocation would strand it. v1 refuses; resolve it first." ;; esac
      smh="$(raw_core_key "$smc" hooksPath)"
      case "$smh" in /*) refuse "submodule config $smc sets an absolute core.hooksPath ($smh) — resolve it first." ;; esac
    done < <(find .git/modules -name config -type f 2>/dev/null)
  fi

  # bare repo — nothing to wrap
  if [ "$(git rev-parse --is-bare-repository 2>/dev/null)" = "true" ]; then
    refuse "this is a bare repository — nothing to wrap."
  fi

  # must be AT the repo root (not below it)
  local toplevel
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)"
  if [ -n "$toplevel" ] && [ "$toplevel" != "$WORKSPACE_DIR" ]; then
    refuse "not at the repo root — cd to the repo root ($toplevel) and re-run."
  fi

  # 1 — clean tracked state (untracked files are allowed; they move with the folder)
  local dirty_tracked
  dirty_tracked="$(git status --porcelain 2>/dev/null | grep -v '^??' || true)"
  if [ -n "$dirty_tracked" ]; then
    refuse "working tree has uncommitted tracked changes (or an unmerged path). Commit or stash first:"$'\n'"$dirty_tracked"
  fi

  # 2 — no in-progress git operation
  local gd; gd="$(git rev-parse --git-dir 2>/dev/null)"; gd="${gd:-.git}"
  if [ -e "$gd/MERGE_HEAD" ] || [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ] \
     || [ -e "$gd/CHERRY_PICK_HEAD" ] || [ -e "$gd/REVERT_HEAD" ] || [ -e "$gd/BISECT_LOG" ]; then
    refuse "a git operation is in progress (merge/rebase/cherry-pick/revert/bisect) — finish or abort it first."
  fi

  # 4 — no LIVE linked worktrees. Prunable (stale, dead-gitdir) worktrees are just
  # dangling pointers `git worktree prune` clears non-destructively — a stale pointer
  # from a deleted temp checkout must NOT hard-refuse the wrap (that forced a manual
  # prune + a second preflight round-trip, splitting setup's single interview in two).
  # Count only NON-prunable entries here (read-only); the real wrap prunes the dead
  # ones just before moving. LIVE linked worktrees still refuse — v1 can't repair them.
  local wt_live
  wt_live="$(git worktree list --porcelain 2>/dev/null | awk '
    /^worktree /{ have=1; prunable=0 }
    /^prunable/{ prunable=1 }
    /^$/{ if (have && !prunable) n++; have=0 }
    END{ if (have && !prunable) n++; print n+0 }')"
  if [ "${wt_live:-1}" -gt 1 ]; then
    refuse "this repo has LIVE linked worktrees ($wt_live). Remove them (git worktree remove ...) before wrapping — v1 does not auto-repair worktree gitdir pointers."
  fi

  # git maintenance register (global config carries the absolute path) — warn hard
  if grep -Fq "$WORKSPACE_DIR" <<< "$(git config --global --get-regexp '^maintenance\.repo$' 2>/dev/null)"; then
    if [ "$CONFIRM_MAINTENANCE" -eq 0 ]; then
      NEEDS_CONFIRM+=("--confirm-maintenance|git maintenance is registered for this repo (global config holds the OLD absolute path $WORKSPACE_DIR). After wrapping, re-register: git maintenance unregister (old) then git -C $WORKSPACE_DIR/$NAME maintenance register.")
    fi
  fi

  # 6 — escaping relative symlinks at root
  local esc="" l abs
  local -a links=()
  while IFS= read -r -d '' l; do links+=("$l"); done < <(find . -maxdepth 1 -mindepth 1 -type l -print0 2>/dev/null)
  for l in "${links[@]:-}"; do
    [ -n "$l" ] || continue
    abs="$(resolve_symlink_abs "$l")" || continue
    case "$abs/" in
      "$WORKSPACE_DIR"/*) : ;;                 # target stays inside the folder — fine
      *) esc="$esc  $l -> $(readlink "$l")"$'\n' ;;
    esac
  done
  if [ -n "$esc" ]; then
    if [ "$CONFIRM_SYMLINKS" -eq 0 ]; then
      NEEDS_CONFIRM+=("--confirm-symlinks|root symlinks point OUTSIDE the folder; their relative targets will silently retarget one level deeper after wrapping:"$'\n'"$esc")
    fi
  fi

  # 7 — single filesystem (cross-device child turns rename into copy+delete)
  # st_dev portable: GNU stat FIRST (BSD's `-f '%d'` form). On GNU, `stat -f` means
  # --file-system and takes no format argument, so `stat -f '%d' <path>` reads '%d' as a
  # FILENAME: it prints fs info for <path> to stdout AND exits nonzero, and appending the
  # `stat -c` fallback concatenates a multi-line blob that differs per path, making every
  # entry look cross-device (this refused every clean repo on Linux). Same order as
  # stat_mtime in govern/lib/common.sh.
  local root_dev e edev
  root_dev="$(stat -c '%d' . 2>/dev/null || stat -f '%d' . 2>/dev/null || echo '')"
  if [ -n "$root_dev" ]; then
    local -a entries=()
    while IFS= read -r -d '' e; do entries+=("$e"); done < <(find . -maxdepth 1 -mindepth 1 -print0)
    for e in "${entries[@]:-}"; do
      [ -n "$e" ] || continue
      case "$(basename "$e")" in "$UNDO_FILE"|"$MANIFEST_FILE"|.wrap-staging.*) continue ;; esac
      edev="$(stat -c '%d' "$e" 2>/dev/null || stat -f '%d' "$e" 2>/dev/null || echo "$root_dev")"
      if [ "$edev" != "$root_dev" ]; then
        refuse "$e is on a DIFFERENT filesystem than the workspace root — the move would become a copy+delete (slow, non-atomic, and risks a partial .git). Resolve the cross-device mount before wrapping."
      fi
    done
  fi
  # cloud-sync path match — warn hard + confirm
  case "$WORKSPACE_DIR" in
    *"/Mobile Documents/"*|*"/Dropbox/"*|*"/Google Drive"*|*"/OneDrive"*|*"/Library/CloudStorage/"*)
      if [ "$CONFIRM_CLOUD" -eq 0 ]; then
        NEEDS_CONFIRM+=("--confirm-cloud-sync|this folder looks like a cloud-synced location ($WORKSPACE_DIR). A sync daemon can race the move and corrupt .git. Pause syncing first, then confirm.")
      fi ;;
  esac

  # 8 — nested inside another git working tree
  local anc="$WORKSPACE_DIR"
  while [ "$anc" != "/" ]; do
    anc="$(dirname "$anc")"
    if [ -e "$anc/.git" ]; then
      if [ "$CONFIRM_NESTED" -eq 0 ]; then
        NEEDS_CONFIRM+=("--confirm-nested|this repo is nested inside another git working tree at $anc — wrapping here creates a workspace inside that outer repo. Usually you want to wrap the OUTER repo instead. Confirm to proceed anyway.")
      fi
      break
    fi
  done

  # 10 — no pre-existing wrap artifacts (would be skipped by the move / clobbered by the undo write)
  if [ -e "$UNDO_FILE" ]; then refuse "$UNDO_FILE already exists — remove it first (a stale one would be clobbered)."; fi
  if [ -e "$MANIFEST_FILE" ]; then refuse "$MANIFEST_FILE already exists — remove it first."; fi
  if ls -d $STAGING_GLOB >/dev/null 2>&1; then refuse "a $STAGING_GLOB staging dir already exists — remove it first."; fi

  # 9 — subfolder name collision, case-insensitively
  local existing
  existing="$(find . -maxdepth 1 -mindepth 1 -iname "$NAME" 2>/dev/null | sed -n '1p')"
  if [ -n "$existing" ]; then
    local got; got="$(basename "$existing")"
    if [ "$got" != "$NAME" ]; then
      printf 'COLLISION: an entry named "%s" already exists — clashes with "%s" case-insensitively on this filesystem. Choose a different subfolder name.\n' "$got" "$NAME" >&2
    else
      printf 'COLLISION: an entry named "%s" already exists here — choose a different subfolder name.\n' "$NAME" >&2
    fi
    exit 4
  fi

  # 11 — live-writer warning (dev servers / IDE indexers recreate caches at the OLD root)
  if [ "$CONFIRM_LIVE_WRITER" -eq 0 ]; then
    NEEDS_CONFIRM+=("--confirm-live-writer|stop dev servers and heavy IDE indexers before wrapping — a live writer can recreate .next/-style caches at the OLD root and orphan files outside $NAME/.")
  fi

  # If any warn+confirm findings remain, list them and exit 5.
  if [ "${#NEEDS_CONFIRM[@]}" -gt 0 ]; then
    log "wrap needs confirmation before proceeding:"
    local nc
    for nc in "${NEEDS_CONFIRM[@]}"; do
      printf 'NEEDS-CONFIRM[%s]: %s\n' "${nc%%|*}" "${nc#*|}" >&2
    done
    exit 5
  fi

  # 12 — record verification baselines
  PRE_HEAD="$(git rev-parse HEAD 2>/dev/null || echo '')"
  PRE_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"
  PRE_STATUS="$(git status --porcelain 2>/dev/null || true)"
  PRE_SUBMODULES=""
  if [ -f .gitmodules ]; then
    PRE_SUBMODULES="$(git submodule status 2>/dev/null || true)"
  fi
  info "preflight OK — HEAD=${PRE_HEAD:-<none>} branch=${PRE_BRANCH:-<detached>}"
}

# Names greenfield refuses to use for <N> — they clash with a path scaffold.sh
# itself owns at the workspace root; a sub-repo with one of these names could
# never coexist with the workspace it is about to be scaffolded into.
GREENFIELD_RESERVED_NAMES="scripts governor queue logs validation .worktrees .claude node_modules"
# Top-level entries a greenfield run never offers to move — they are either the
# reserved names above or paths a fresh setup run legitimately leaves at root
# (agent/session state, specs, plans) and must not fold into the new sub-repo.
GREENFIELD_RESERVED_ENTRIES=".git .claude .omc .specs .plans node_modules scripts governor queue logs validation .worktrees"

greenfield_preflight() {
  log "greenfield preflight (all fail-closed) — $WORKSPACE_DIR"

  local mode; mode="$(detect_mode)"
  [ "$mode" = "fresh" ] || refuse "not a greenfield folder (detect_mode=$mode) — greenfield only applies where detect_mode is fresh (no existing repo, no existing workspace)."

  case "$NAME" in
    .*) refuse "greenfield name '$NAME' cannot start with '.'." ;;
    */*) refuse "greenfield name '$NAME' cannot contain '/'." ;;
  esac
  local r
  for r in $GREENFIELD_RESERVED_NAMES; do
    if [ "$NAME" = "$r" ]; then
      printf 'COLLISION: "%s" is a workspace-owned path — choose a different sub-repo name.\n' "$NAME" >&2
      exit 4
    fi
  done

  # 9 — subfolder name collision, case-insensitively (same check as wrap's).
  local existing
  existing="$(find . -maxdepth 1 -mindepth 1 -iname "$NAME" 2>/dev/null | sed -n '1p')"
  if [ -n "$existing" ]; then
    printf 'COLLISION: an entry named "%s" already exists here — choose a different sub-repo name.\n' "$(basename "$existing")" >&2
    exit 4
  fi

  # 10 — no pre-existing wrap artifacts.
  if [ -e "$UNDO_FILE" ]; then refuse "$UNDO_FILE already exists — remove it first (a stale one would be clobbered)."; fi
  if [ -e "$MANIFEST_FILE" ]; then refuse "$MANIFEST_FILE already exists — remove it first."; fi
  if ls -d $STAGING_GLOB >/dev/null 2>&1; then refuse "a $STAGING_GLOB staging dir already exists — remove it first."; fi

  [ -w "$WORKSPACE_DIR" ] || refuse "$WORKSPACE_DIR is not writable."

  # Print the loose top-level entries, classified, so the caller can render a
  # choice without parsing `ls` itself. Reserved entries are never movable.
  local e b
  while IFS= read -r -d '' e; do
    b="$(basename "$e")"
    case "$b" in "$UNDO_FILE"|"$MANIFEST_FILE") continue ;; esac
    case " $GREENFIELD_RESERVED_ENTRIES " in
      *" $b "*) printf 'loose=%s|reserved\n' "$b" ;;
      *)        printf 'loose=%s|movable\n' "$b" ;;
    esac
  done < <(find . -maxdepth 1 -mindepth 1 -print0)

  info "greenfield preflight OK — $WORKSPACE_DIR ready to become $NAME/"
}

# ── --beside ─────────────────────────────────────────────────────────────────
BESIDE_CREATED_DIR=0     # 1 when this run created $BESIDE_DIR (rollback removes it whole)
BESIDE_WROTE_POINTER=0   # 1 when this run wrote the repo's pointer file
BESIDE_POINTER=""        # <repo git dir>/shiploop-workspace

beside_preflight() {
  log "beside preflight (all fail-closed): $WORKSPACE_DIR"

  if [ -f .git ]; then
    refuse ".git is a FILE (a linked worktree or submodule checkout). Run setup from the repo's main checkout."
  fi
  [ -d .git ] || refuse "no .git directory here: not at the root of a git repo. cd to the repo root and re-run."
  if [ "$(git rev-parse --is-bare-repository 2>/dev/null)" = "true" ]; then
    refuse "this is a bare repository: there is no working tree to link."
  fi
  local toplevel
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)"
  if [ -n "$toplevel" ] && [ "$toplevel" != "$WORKSPACE_DIR" ]; then
    refuse "not at the repo root. cd to the repo root ($toplevel) and re-run."
  fi

  case "$NAME" in
    .*) refuse "sub-repo name '$NAME' cannot start with '.'." ;;
    */*) refuse "sub-repo name '$NAME' cannot contain '/'." ;;
  esac
  local r
  for r in $GREENFIELD_RESERVED_NAMES; do
    if [ "$NAME" = "$r" ]; then
      printf 'COLLISION: "%s" is a workspace-owned path. Choose a different sub-repo name.\n' "$NAME" >&2
      exit 4
    fi
  done

  # A pointer naming a live workspace means this repo is already installed: a second workspace
  # beside the first would split its tickets and worktrees, so refuse and name the existing one.
  BESIDE_POINTER="$WORKSPACE_DIR/.git/shiploop-workspace"
  if [ -f "$BESIDE_POINTER" ]; then
    local prev=""
    IFS= read -r prev < "$BESIDE_POINTER" || true
    if [ -n "$prev" ] && [ -f "$prev/scripts/lib/workspace.sh" ]; then
      refuse "this repo already has a shiploop workspace at $prev. Open Claude there (/shiploop:update upgrades it), or delete $BESIDE_POINTER to set up another."
    fi
  fi

  [ -n "$BESIDE_DIR" ] || BESIDE_DIR="$(dirname "$WORKSPACE_DIR")/$NAME-workspace"
  case "$BESIDE_DIR" in /*) ;; *) BESIDE_DIR="$(pwd -P)/$BESIDE_DIR" ;; esac
  BESIDE_DIR="${BESIDE_DIR%/}"
  case "$BESIDE_DIR/" in
    "$WORKSPACE_DIR"/*) refuse "the workspace folder ($BESIDE_DIR) would sit inside the repo. Pick a folder outside it." ;;
  esac
  if [ -e "$BESIDE_DIR" ] || [ -L "$BESIDE_DIR" ]; then
    if [ ! -d "$BESIDE_DIR" ] || [ -L "$BESIDE_DIR" ] \
       || [ -n "$(find "$BESIDE_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
      printf 'COLLISION: %s already exists and is not an empty folder. Choose a different workspace folder.\n' "$BESIDE_DIR" >&2
      exit 4
    fi
  else
    [ -w "$(dirname "$BESIDE_DIR")" ] || refuse "$(dirname "$BESIDE_DIR") is not writable: the workspace folder cannot be created there."
  fi

  PRE_HEAD="$(git rev-parse HEAD 2>/dev/null || echo '')"
  PRE_BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"
  PRE_STATUS="$(git status --porcelain 2>/dev/null || true)"

  printf 'beside_dir=%s\n' "$BESIDE_DIR"
  local wt_base="$BESIDE_DIR/.wt"
  [ -z "${SHIPLOOP_WORKTREE_HOME:-}" ] || wt_base="${SHIPLOOP_WORKTREE_HOME%/}/$(basename "$BESIDE_DIR").wt"
  printf 'worktree_base=%s\n' "$wt_base"
  info "beside preflight OK: the workspace will be $BESIDE_DIR, with $NAME linked to $WORKSPACE_DIR"
}

_rollback_beside() {
  if [ "$BESIDE_WROTE_POINTER" -eq 1 ]; then
    rm -f -- "$BESIDE_POINTER" 2>/dev/null || warn "rollback: could not remove $BESIDE_POINTER"
  fi
  [ -n "$BESIDE_DIR" ] && [ -d "$BESIDE_DIR" ] || return 0
  # rm -rf never follows the <N> symlink: the link goes, the repo it points at stays.
  if [ "$BESIDE_CREATED_DIR" -eq 1 ]; then
    rm -rf -- "$BESIDE_DIR" 2>/dev/null || warn "rollback: could not remove $BESIDE_DIR"
  else
    find "$BESIDE_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null \
      || warn "rollback: could not empty $BESIDE_DIR"
  fi
  return 0
}

do_beside() {
  PHASE="beside"
  if [ ! -d "$BESIDE_DIR" ]; then
    mkdir -p "$BESIDE_DIR" || abort "could not create $BESIDE_DIR"
    BESIDE_CREATED_DIR=1
  fi
  ln -s "$WORKSPACE_DIR" "$BESIDE_DIR/$NAME" || abort "could not link $BESIDE_DIR/$NAME to $WORKSPACE_DIR"
  [ "${WRAP_TEST_FAIL_AT:-}" = "beside-linked" ] && abort "test-injected failure after the link"

  log "scaffolding the workspace at $BESIDE_DIR ($NAME linked to $WORKSPACE_DIR)"
  # --skip-subrepo-hooks: a rollback removes only what this run made outside the repo, so the
  # repo's hooks dir is written by setup's finalization, once this run has succeeded.
  local -a sc_args=(
    --workspace-dir "$BESIDE_DIR"
    --pm "$PM" --org "$ORG" --repos "$REPOS_SPEC"
    --merge-allowlist "$MERGE_ALLOWLIST"
    --skip-subrepo-hooks
    --git-init --verify --yes
  )
  [ -n "$WORKTREE_BASE" ] && sc_args+=(--worktree-base "$WORKTREE_BASE")
  [ -n "$TEMPLATES_DIR" ] && sc_args+=(--templates "$TEMPLATES_DIR")
  [ -n "$PROFILE" ] && sc_args+=(--profile "$PROFILE")
  [ -n "$AUTONOMY" ] && sc_args+=(--autonomy "$AUTONOMY")
  [ -n "$PROJECT_FILE" ] && sc_args+=(--project-file "$PROJECT_FILE")
  [ "$CLAUDE_SECTION" -eq 0 ] && sc_args+=(--no-claude-section)
  bash "$SCAFFOLD" "${sc_args[@]}" || abort "scaffold.sh failed"
  [ "${WRAP_TEST_FAIL_AT:-}" = "beside-scaffolded" ] && abort "test-injected failure after scaffold"

  printf '%s\n' "$BESIDE_DIR" > "$BESIDE_POINTER" || abort "could not write $BESIDE_POINTER"
  BESIDE_WROTE_POINTER=1
}

verify_beside() {
  log "verify beside install"
  local now
  now="$(git rev-parse HEAD 2>/dev/null || echo '')"
  [ "$now" = "$PRE_HEAD" ] || abort "the repo's HEAD changed during setup ($PRE_HEAD -> ${now:-<none>})"
  now="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"
  [ "$now" = "$PRE_BRANCH" ] || abort "the repo's branch changed during setup ($PRE_BRANCH -> ${now:-<none>})"
  now="$(git status --porcelain 2>/dev/null || true)"
  [ "$now" = "$PRE_STATUS" ] || abort "the repo's git status changed during setup: something wrote into its tree"
  [ -f "$BESIDE_DIR/scripts/lib/workspace.sh" ] || abort "scaffold did not produce $BESIDE_DIR/scripts/lib/workspace.sh"
  [ -d "$BESIDE_DIR/.git" ] || abort "scaffold did not initialize the workspace root git repo"
  [ -L "$BESIDE_DIR/$NAME" ] || abort "$BESIDE_DIR/$NAME is not the link to the repo"
  git -C "$BESIDE_DIR" check-ignore -q "$NAME" 2>/dev/null \
    || abort "$NAME is NOT gitignored at the workspace root (it would be committed into the workspace repo)"
  [ -z "$(git -C "$BESIDE_DIR" ls-files -- "$NAME" 2>/dev/null)" ] \
    || abort "$NAME is tracked by the workspace repo"
  info "beside verify OK: the repo is untouched, $BESIDE_DIR is scaffolded, $NAME is linked and gitignored"
}

# ── The move ─────────────────────────────────────────────────────────────────
write_undo_script() {
  # Written BEFORE any move so a hard crash still leaves a usable undo. It reads
  # .wrap-manifest at RUN time (guarded — absent is fine) to delete scaffold
  # outputs, then moves <name>/ (or a leftover staging dir) contents back to root.
  cat > "$UNDO_FILE" <<UNDO
#!/usr/bin/env bash
# .wrap-undo.sh — reverse a shiploop wrap-in-place. Safe to run from the workspace
# root. Deletes ONLY the scaffold-created paths listed in .wrap-manifest (so files
# you added at the root after wrapping are spared), then moves your repo back to
# where it was and removes itself.
set -uo pipefail
cd "\$(dirname "\$0")" || exit 1
SUBDIR="$NAME"

restore_dir() {
  local d="\$1" e
  local -a es=()
  [ -d "\$d" ] || return 0
  while IFS= read -r -d '' e; do es+=("\$e"); done < <(find "\$d" -maxdepth 1 -mindepth 1 -print0)
  for e in "\${es[@]:-}"; do
    [ -n "\$e" ] || continue
    mv -- "\$e" ./ || echo "undo: could not move \$e back" >&2
  done
  rmdir "\$d" 2>/dev/null || true
}

# 1. delete scaffold-created paths (explicit manifest — never a blind wipe)
if [ -f .wrap-manifest ]; then
  while IFS= read -r p; do
    [ -n "\$p" ] || continue
    case "\$p" in "\$SUBDIR"|.wrap-undo.sh|.wrap-manifest) continue ;; esac
    rm -rf -- "\$p" 2>/dev/null || echo "undo: could not remove \$p" >&2
  done < .wrap-manifest
fi

# 2. move the wrapped repo (or a crashed-mid-move staging dir) back to root
restore_dir "\$SUBDIR"
for s in .wrap-staging.*; do [ -d "\$s" ] && restore_dir "\$s"; done

# 3. remove manifest + self
rm -f .wrap-manifest
rm -f -- "\$0"
echo "unwrapped: original layout restored."
UNDO
  chmod +x "$UNDO_FILE"
  log "wrote undo script: $WORKSPACE_DIR/$UNDO_FILE (run it to reverse the wrap before completion)"
}

do_move() {
  STAGING=".wrap-staging.$$"
  mkdir "$STAGING" || abort "could not create staging dir $STAGING"

  write_undo_script

  PHASE="moving"
  # Enumerate explicitly — never `mv * .*` (globs . and ..). Exclude our own artifacts.
  local -a entries=()
  local e
  while IFS= read -r -d '' e; do entries+=("$e"); done < <(
    find . -maxdepth 1 -mindepth 1 \
      ! -name "$STAGING" ! -name "$UNDO_FILE" ! -name "$MANIFEST_FILE" -print0
  )
  local moved=0
  for e in "${entries[@]:-}"; do
    [ -n "$e" ] || continue
    mv -- "$e" "$STAGING/" || abort "move failed for $e"
    moved=$((moved+1))
    if [ "${WRAP_TEST_FAIL_AT:-}" = "moving" ] && [ "$moved" -ge 1 ]; then
      abort "test-injected failure during moving"
    fi
  done
  info "moved $moved entr$([ "$moved" = 1 ] && echo y || echo ies) into staging"

  PHASE="pre-rename"
  [ "${WRAP_TEST_FAIL_AT:-}" = "pre-rename" ] && abort "test-injected failure before rename"
  if [ "${WRAP_TEST_HANG_BEFORE_RENAME:-0}" = "1" ]; then
    info "TEST: hanging before rename (awaiting signal)"
    # Long enough that the injecting test observes the staging window even under
    # a loaded parallel suite runner. The group-INT usually kills the sleep
    # directly (immediate trap), but a host's bash may swallow it group-wide, in
    # which case the transform completes normally past this seam.
    sleep 60
  fi

  mv -- "$STAGING" "$NAME" || abort "could not rename staging to $NAME"
  PHASE="renamed"
  [ "${WRAP_TEST_FAIL_AT:-}" = "renamed" ] && abort "test-injected failure after rename"
}

verify_move() {
  log "verify move (HEAD / branch / status snapshot / submodules must be byte-identical)"
  local now_head now_branch now_status now_subm
  now_head="$(git -C "$NAME" rev-parse HEAD 2>/dev/null || echo '')"
  [ "$now_head" = "$PRE_HEAD" ] || abort "HEAD changed after move ($PRE_HEAD -> ${now_head:-<none>})"
  now_branch="$(git -C "$NAME" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '')"
  [ "$now_branch" = "$PRE_BRANCH" ] || abort "branch changed after move ($PRE_BRANCH -> ${now_branch:-<none>})"
  now_status="$(git -C "$NAME" status --porcelain 2>/dev/null || true)"
  [ "$now_status" = "$PRE_STATUS" ] || abort "git status not byte-identical after move (a stale worktree path or lost untracked file) — refusing."
  if [ -f "$NAME/.gitmodules" ]; then
    now_subm="$(git -C "$NAME" submodule status 2>/dev/null || true)"
    [ "$now_subm" = "$PRE_SUBMODULES" ] || abort "submodule status/SHAs changed after move — refusing."
  fi
  info "move verified — repo intact at $NAME/"
}

write_greenfield_undo_script() {
  # Written BEFORE any move, same lifeline discipline as write_undo_script. Differs
  # in what it restores: it moves back ONLY the entries this run originally moved
  # (never .git or the synthetic README — neither existed at the root before this
  # run), then removes <name>/ entirely. There is no pre-existing repo to preserve.
  cat > "$UNDO_FILE" <<UNDO
#!/usr/bin/env bash
# .wrap-undo.sh — reverse a shiploop greenfield scaffold. Safe to run from the
# workspace root. Deletes ONLY the scaffold-created paths listed in .wrap-manifest,
# moves the entries this run moved back to root, then removes <name>/ entirely —
# including the .git this mode created, since (unlike wrap-in-place) there is no
# pre-existing repo underneath it to preserve.
set -uo pipefail
cd "\$(dirname "\$0")" || exit 1
SUBDIR="$NAME"

# 1. delete scaffold-created paths (explicit manifest — never a blind wipe)
if [ -f .wrap-manifest ]; then
  while IFS= read -r p; do
    [ -n "\$p" ] || continue
    case "\$p" in "\$SUBDIR"|.wrap-undo.sh|.wrap-manifest) continue ;; esac
    rm -rf -- "\$p" 2>/dev/null || echo "undo: could not remove \$p" >&2
  done < .wrap-manifest
fi

# 2. move back only the originally-moved entries, then drop <name>/ wholesale
for e in $MOVE_LIST; do
  [ -e "\$SUBDIR/\$e" ] && { mv -- "\$SUBDIR/\$e" ./ || echo "undo: could not move \$e back" >&2; }
done
rm -rf -- "\$SUBDIR"
for s in .wrap-staging.*; do rm -rf -- "\$s"; done

# 3. remove manifest + self
rm -f .wrap-manifest
rm -f -- "\$0"
echo "un-scaffolded: original layout restored."
UNDO
  chmod +x "$UNDO_FILE"
  log "wrote undo script: $WORKSPACE_DIR/$UNDO_FILE (run it to reverse the greenfield scaffold before completion)"
}

do_greenfield_move() {
  STAGING=".wrap-staging.$$"
  mkdir "$STAGING" || abort "could not create staging dir $STAGING"

  write_greenfield_undo_script

  PHASE="moving"
  local -a entries=()
  local e
  for e in $MOVE_LIST; do
    [ -n "$e" ] || continue
    [ -e "$e" ] || abort "cannot move '$e' — no such entry at $WORKSPACE_DIR"
    entries+=("$e")
  done
  local moved=0
  for e in "${entries[@]:-}"; do
    [ -n "$e" ] || continue
    mv -- "$e" "$STAGING/" || abort "move failed for $e"
    moved=$((moved+1))
    if [ "${WRAP_TEST_FAIL_AT:-}" = "moving" ] && [ "$moved" -ge 1 ]; then
      abort "test-injected failure during moving"
    fi
  done
  info "moved $moved entr$([ "$moved" = 1 ] && echo y || echo ies) into staging"

  PHASE="pre-rename"
  [ "${WRAP_TEST_FAIL_AT:-}" = "pre-rename" ] && abort "test-injected failure before rename"

  mv -- "$STAGING" "$NAME" || abort "could not rename staging to $NAME"
  PHASE="renamed"
  [ "${WRAP_TEST_FAIL_AT:-}" = "renamed" ] && abort "test-injected failure after rename"

  git init -q -- "$NAME" || abort "git init failed in $NAME"

  # If nothing but .git landed in <N>, write a one-line README so there is
  # something to commit.
  if [ -z "$(find "$NAME" -mindepth 1 -maxdepth 1 ! -name .git -print -quit)" ]; then
    printf '# %s\n' "$NAME" > "$NAME/README.md"
  fi

  (
    cd "$NAME" || exit 1
    git add -A || exit 1
    if git config user.email >/dev/null 2>&1; then
      git commit -q -m "init: greenfield scaffold"
    else
      git -c user.email=scaffold@shiploop -c user.name=scaffold commit -q -m "init: greenfield scaffold"
    fi
  ) || abort "initial commit failed in $NAME"
}

verify_greenfield() {
  log "verify greenfield init ($NAME/.git created, clean initial commit)"
  [ -d "$NAME/.git" ] || abort "git init did not create $NAME/.git"
  # PRE_HEAD is verify_final's shared drift check (used by both modes) — seed it
  # here with the commit this run just created, since greenfield has no PRE-move
  # HEAD to compare against.
  PRE_HEAD="$(git -C "$NAME" rev-parse HEAD 2>/dev/null || echo '')"
  [ -n "$PRE_HEAD" ] || abort "no commit found in $NAME after git init"
  local st; st="$(git -C "$NAME" status --porcelain 2>/dev/null || true)"
  [ -z "$st" ] || abort "git status not clean in $NAME after the initial commit"
  info "greenfield verified — $NAME/ is a clean git repo"
}

# ── Scaffold + manifest ──────────────────────────────────────────────────────
run_scaffold() {
  # Seed the manifest with the KNOWN scaffold top-level paths BEFORE scaffold runs,
  # so the undo script is usable even if scaffold is SIGKILLed mid-run.
  : > "$MANIFEST_FILE"
  local p
  for p in $SCAFFOLD_TOPLEVEL; do printf '%s\n' "$p" >> "$MANIFEST_FILE"; done

  PHASE="scaffolding"
  [ "${WRAP_TEST_FAIL_AT:-}" = "scaffolding" ] && abort "test-injected scaffold failure"

  log "scaffolding workspace root (wrapped repo pre-registered as $NAME)"
  # --skip-subrepo-hooks: the moved sub-repo's .git/hooks must stay untouched while
  # the byte-identical rollback is armed. Wrap-mode setup installs sub-repo hooks in
  # W4, after this wrap succeeds and the undo lifeline is retired.
  local -a sc_args=(
    --workspace-dir "$WORKSPACE_DIR"
    --pm "$PM" --org "$ORG" --repos "$REPOS_SPEC"
    --merge-allowlist "$MERGE_ALLOWLIST"
    --skip-subrepo-hooks
    --git-init --verify --yes
  )
  [ -n "$WORKTREE_BASE" ] && sc_args+=(--worktree-base "$WORKTREE_BASE")
  [ -n "$TEMPLATES_DIR" ] && sc_args+=(--templates "$TEMPLATES_DIR")
  [ -n "$PROFILE" ] && sc_args+=(--profile "$PROFILE")
  [ -n "$AUTONOMY" ] && sc_args+=(--autonomy "$AUTONOMY")
  [ -n "$PROJECT_FILE" ] && sc_args+=(--project-file "$PROJECT_FILE")
  [ "$CLAUDE_SECTION" -eq 0 ] && sc_args+=(--no-claude-section)
  bash "$SCAFFOLD" "${sc_args[@]}" || abort "scaffold.sh failed — rolling back"

  # Reconcile: append any top-level scaffold output not already predicted.
  local e b
  local -a es=()
  while IFS= read -r -d '' e; do es+=("$e"); done < <(find . -maxdepth 1 -mindepth 1 -print0)
  for e in "${es[@]:-}"; do
    [ -n "$e" ] || continue
    b="$(basename "$e")"
    case "$b" in "$NAME"|"$UNDO_FILE"|"$MANIFEST_FILE"|.wrap-staging.*) continue ;; esac
    grep -Fxq "$b" "$MANIFEST_FILE" 2>/dev/null || printf '%s\n' "$b" >> "$MANIFEST_FILE"
  done

  # Seam: fail AFTER scaffold has created real files, to exercise the trap's
  # scaffold-output cleanup (_delete_scaffold_outputs) against actual output.
  [ "${WRAP_TEST_FAIL_AT:-}" = "post-scaffold" ] && abort "test-injected post-scaffold failure"
}

verify_final() {
  log "final end-to-end verify"
  # Wrapped repo still intact at its new home.
  local now_head
  now_head="$(git -C "$NAME" rev-parse HEAD 2>/dev/null || echo '')"
  [ "$now_head" = "$PRE_HEAD" ] || abort "wrapped repo HEAD drifted after scaffold"
  # Workspace root scaffolded: config + git init present.
  [ -f scripts/lib/workspace.sh ] || abort "scaffold did not produce scripts/lib/workspace.sh"
  [ -d .git ] || abort "scaffold did not initialize the workspace root git repo"
  # The wrapped subfolder must be gitignored at the root (not swept into the root commit).
  if ! git check-ignore -q "$NAME" 2>/dev/null; then
    abort "wrapped subfolder $NAME/ is NOT gitignored at the root — refusing (it would be committed into the workspace repo)."
  fi
  info "final verify OK — workspace root scaffolded, $NAME/ intact and gitignored"
}

# ── Main ─────────────────────────────────────────────────────────────────────
trap on_signal INT TERM

if [ "$BESIDE" -eq 1 ]; then
  [ "$GREENFIELD" -eq 0 ] || { printf 'wrap.sh: --beside and --greenfield are exclusive\n' >&2; exit 2; }
  beside_preflight
  if [ "$PREFLIGHT_ONLY" -eq 1 ]; then
    log "preflight-only: all checks pass; nothing written."
    exit 0
  fi
  do_beside
  verify_beside
  PHASE="done"
  trap - INT TERM ERR EXIT
  log "beside install complete: workspace $BESIDE_DIR/  (repo untouched at $WORKSPACE_DIR, linked as $NAME)"
  exit 0
fi

if [ "$GREENFIELD" -eq 1 ]; then
  greenfield_preflight

  if [ "$PREFLIGHT_ONLY" -eq 1 ]; then
    log "preflight-only: all checks pass — nothing moved. Safe to scaffold as $NAME/."
    exit 0
  fi

  log "greenfield scaffold — a new sub-repo will be created at $NAME/"
  do_greenfield_move
  verify_greenfield

  # Compute repos_spec now that the move landed — detection must run AFTER the
  # move, or a package.json that just moved in is invisible.
  DET_OUT="$(bash "$SCRIPT_DIR/detect-inputs.sh" --workspace-dir "$WORKSPACE_DIR" --mode fresh)" \
    || abort "detect-inputs.sh failed after greenfield init"
  REPOS_SPEC="$(printf '%s\n' "$DET_OUT" | sed -n 's/^repos_spec=//p')"
  [ -n "$REPOS_SPEC" ] || abort "detect-inputs.sh found no repos_spec for $NAME after greenfield init"

  run_scaffold
  verify_final
else
  preflight

  if [ "$PREFLIGHT_ONLY" -eq 1 ]; then
    log "preflight-only: all checks pass — nothing moved. Safe to wrap."
    exit 0
  fi

  log "wrapping $WORKSPACE_DIR — repo will move into $NAME/"
  # Clear stale (prunable) worktree pointers so they don't ride along into the moved
  # repo. Only dead-gitdir pointers are removed; live worktrees were refused in preflight.
  git worktree prune 2>/dev/null || true
  do_move
  verify_move
  run_scaffold
  verify_final
fi

# Success: retire the undo lifeline (unless asked to keep it).
PHASE="done"
trap - INT TERM ERR EXIT
if [ "$KEEP_UNDO" -eq 1 ]; then
  info "wrap verified — keeping undo script at $WORKSPACE_DIR/$UNDO_FILE (--keep-undo)"
else
  log "wrap verified — removing undo script"
  rm -f "$UNDO_FILE" "$MANIFEST_FILE"
fi

if [ "$GREENFIELD" -eq 1 ]; then
  log "greenfield scaffold complete: $WORKSPACE_DIR/  (new repo at $NAME/)"
else
  log "wrap-in-place complete: $WORKSPACE_DIR/  (repo now at $NAME/)"
fi
exit 0
