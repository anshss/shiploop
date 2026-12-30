#!/usr/bin/env bash
# ── Locate the shiploop plugin and serve its mechanism files ──
# Sourced, this file defines ONE candidate list for locating the shiploop plugin (hub_resolve_dir,
# used by doctor.sh's update-channel compare and hub-default knob-drift check, by the SessionStart
# digest's manifest check, and by the runner below) and the resolver every served mechanism path
# goes through (shiploop_resolve).
#
# Executed, it is the runner every plugin hook and every workspace npm script calls through:
#
#   bash hub-resolve.sh --hook <path> [args]   a plugin hook (hooks/hooks.json): the preamble below,
#                                              then the resolved script; for scripts/hooks/<x>.sh, a
#                                              workspace's own hook (.claude/settings.json), the
#                                              preamble, then the workspace's file
#   bash hub-resolve.sh --run  <path> [args]   a workspace npm script (package.json): the resolved
#                                              script, run for the workspace this copy sits in
#                                              (<workspace>/scripts/lib/hub-resolve.sh)
#
# Both modes resolve the workspace's install profile and component switches (lib/profile.sh) into
# the environment first; a hook whose component is switched off exits before it starts.
#
# <path> is a mechanism path relative to the plugin's templates/ (hooks/<x>.sh, govern/<x>.sh,
# worktree/<x>.sh, dev.sh, ...). It resolves to <workspace>/.shiploop/overrides/<path> when that
# file exists, else to <plugin>/templates/<path>. The resolved script runs with GOVERN_WS_ROOT (the
# workspace root) and SHIPLOOP_PLUGIN_ROOT (the plugin root it was served from) exported, so it
# finds the workspace's data and config there and its sibling mechanism files beside itself.
#
# Candidate order: SHIPLOOP_PLUGIN_ROOT (set it to point a workspace at a hub worktree), the live
# plugin root (CLAUDE_PLUGIN_ROOT, present inside a plugin hook), the install paths Claude Code
# records for an installed shiploop plugin, the workspace's declared upstream dir (only when the
# caller has sourced workspace.sh or exported it), the skills-directory link, then the plugin cache.
# The plugin root is found at run time on every call, never frozen at setup, so a plugin update or
# a moved checkout takes effect on the next call. Callers degrade soft when nothing resolves.
#
# A --hook target that exits non-zero (other than 2, Claude Code's blocking code), or a runner that
# is signalled while it runs, adds one line to <workspace>/governor/hook-errors.log: time, hook,
# exit code and the last stderr line, tab separated, 200 lines at most. `npm run doctor` reports
# them. A hard kill at the hook timeout leaves the runner no chance to write, so it is not logged.

# _hub_installed_paths: the install paths Claude Code records for every installed shiploop plugin,
# one per line, from <plugins root>/installed_plugins.json. Prints nothing when there is none.
_hub_installed_paths() {
  local f="${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$HOME/.claude/plugins}/installed_plugins.json"
  [ -f "$f" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r '(.plugins // {}) | to_entries[] | select(.key | startswith("shiploop@"))
           | .value | (if type == "array" then .[] else . end) | .installPath // empty' "$f" 2>/dev/null || true
  else
    awk '/"shiploop@[^"]*"[[:space:]]*:/ { inside = 1; next }
         inside && /"installPath"/ { sub(/.*"installPath"[[:space:]]*:[[:space:]]*"/, ""); sub(/".*/, ""); print }
         inside && /^[[:space:]]*\][[:space:]]*,?[[:space:]]*$/ { inside = 0 }' "$f" 2>/dev/null || true
  fi
  return 0
}

# hub_resolve_dir [probe]: print the first candidate directory containing <probe> (default
# VERSION), or nothing when none resolves. Never an error.
hub_resolve_dir() { # [probe-filename] -> dir
  local probe="${1:-VERSION}" _cand
  local _cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  for _cand in "${SHIPLOOP_PLUGIN_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
    [ -n "$_cand" ] && [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done
  while IFS= read -r _cand; do
    [ -n "$_cand" ] && [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done < <(_hub_installed_paths)
  for _cand in "${GOVERN_UPSTREAM_HARNESS_DIR:-}" \
               "$_cfg/skills/shiploop" \
               "$HOME/.claude/skills/shiploop" \
               "$HOME/.claude/plugins/cache/claude-plugins-official/shiploop"; do
    [ -n "$_cand" ] && [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done
  for _cand in "$HOME"/.claude/plugins/*/shiploop \
               "$HOME"/.claude/plugins/*/*/shiploop \
               "$HOME"/.claude/plugins/cache/*/shiploop/*; do
    [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done
  return 0
}

# shiploop_plugin_root: the plugin root mechanism files are served from: the first candidate
# holding templates/lib/hub-resolve.sh. Prints nothing when none resolves.
shiploop_plugin_root() { hub_resolve_dir templates/lib/hub-resolve.sh; }

# shiploop_installed_path <path>: the workspace path a copy of a mechanism path sits at, in a workspace
# that still holds copies (templates/migration/migrate.sh retires them)
# (hooks/<x>.sh -> scripts/<x>.sh, everything else -> scripts/<path>).
shiploop_installed_path() {
  case "$1" in
    hooks/*) printf 'scripts/%s\n' "${1#hooks/}" ;;
    *)       printf 'scripts/%s\n' "$1" ;;
  esac
}

# _hub_link_children <src-dir> <dst-dir>: symlink every entry of src into dst.
_hub_link_children() {
  local f
  for f in "$1"/* "$1"/.[!.]*; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    ln -s "$f" "$2/${f##*/}" 2>/dev/null || true
  done
  return 0
}

# _hub_overlay_prune <tmp-root> <uid>: remove this user's overlay folders unused for a day, each
# with the link that publishes it.
_hub_overlay_prune() {
  local d link
  for d in "$1/shiploop-overlay-$2-"*.*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    [ -n "$(find "$d" -maxdepth 0 -mmin +1440 2>/dev/null)" ] || continue
    link="${d%.*}"
    if [ -L "$link" ] && [ "$(readlink "$link")" = "$d" ]; then rm -f "$link"; fi
    rm -rf "$d"
  done
  return 0
}

# shiploop_templates_root <workspace> <plugin>: the templates tree to serve <workspace> from.
# Without overrides that is <plugin>/templates. With any file under <workspace>/.shiploop/overrides/,
# it is an overlay: a tree of links to <plugin>/templates with every override linked in place of
# the plugin file it shadows, so a script's sibling lookups (`$DIR/lib/x.sh`) see the overrides too
# and an overridden script finds the plugin's other files beside it. The overlay is built once per
# (plugin, set of plugin files outside test/, set of override paths) under TMPDIR; override contents
# are linked, so edits take effect without a rebuild. The overlay folder's time stamp records its
# last use (refreshed when over an hour old); a build removes overlays unused for a day, never a
# younger one, since a running script may still read it.
shiploop_templates_root() {
  local ws="$1" plugin="$2" ov="$1/.shiploop/overrides" list files key uid tmproot dir tmp full rel src base part
  if [ ! -d "$ov" ]; then printf '%s\n' "$plugin/templates"; return 0; fi
  list="$(cd "$ov" && find . \( -type f -o -type l \) ! -name '.*' 2>/dev/null | LC_ALL=C sort)"
  if [ -z "$list" ]; then printf '%s\n' "$plugin/templates"; return 0; fi
  files="$(cd "$plugin/templates" && find . -name test -prune -o \( -type f -o -type l \) -print 2>/dev/null | LC_ALL=C sort)"
  key="$(printf '%s\n%s\n%s\n%s\n' "$plugin" "$ov" "$list" "$files" | cksum | awk '{print $1}')"
  uid="$(id -u 2>/dev/null || echo 0)"
  tmproot="${TMPDIR:-/tmp}"; tmproot="${tmproot%/}"
  dir="$tmproot/shiploop-overlay-$uid-$key"
  if [ -d "$dir" ]; then
    # The trailing slash makes find and touch act on the folder behind the link.
    [ -z "$(find "$dir/" -maxdepth 0 -mmin +60 2>/dev/null)" ] || touch "$dir/" 2>/dev/null || true
  else
    _hub_overlay_prune "$tmproot" "$uid"
    # A link whose folder is gone would block the publish below.
    [ ! -L "$dir" ] || rm -f "$dir"
    tmp="$dir.$$"
    rm -rf "$tmp"
    mkdir -p "$tmp" 2>/dev/null || { printf '%s\n' "$plugin/templates"; return 0; }
    _hub_link_children "$plugin/templates" "$tmp"
    while IFS= read -r full; do
      full="${full#./}"; rel="$full"
      src="$plugin/templates"; base="$tmp"
      # Turn every directory on the override's path into a real directory of links, so the
      # override can take its file's place without touching the plugin.
      while [ "${rel#*/}" != "$rel" ]; do
        part="${rel%%/*}"; rel="${rel#*/}"
        src="$src/$part"; base="$base/$part"
        if [ -L "$base" ]; then
          rm -f "$base"; mkdir "$base"; [ -d "$src" ] && _hub_link_children "$src" "$base"
        elif [ ! -d "$base" ]; then
          mkdir "$base"
        fi
      done
      rm -f "$base/$rel"
      ln -s "$ov/$full" "$base/$rel" 2>/dev/null || true
    done <<EOF
$list
EOF
    # Publish atomically: a symlink create fails when another builder got there first.
    ln -sn "$tmp" "$dir" 2>/dev/null || rm -rf "$tmp"
  fi
  printf '%s\n' "$dir"
}

# shiploop_resolve <workspace> <path>: the file to run for a mechanism path: the workspace's
# override when present, else the plugin's template, both inside the tree shiploop_templates_root
# names. Prints nothing when no plugin resolves (an override is served only beside the plugin's
# other files) or when neither file exists.
shiploop_resolve() {
  local ws="$1" rel="$2" plugin
  plugin="$(shiploop_plugin_root)"
  [ -n "$plugin" ] || return 0
  if _hub_served "$ws" "$plugin" "$rel"; then
    printf '%s/%s\n' "$(shiploop_templates_root "$ws" "$plugin")" "$rel"
  fi
  return 0
}

# _hub_served <workspace> <plugin> <path>: 0 when an override or a plugin file exists for <path>.
_hub_served() { [ -f "$1/.shiploop/overrides/$3" ] || [ -f "$2/templates/$3" ]; }

# shiploop_overrides_list <workspace>: every override's path (relative to templates/), one per line,
# sorted. The same files shiploop_templates_root links into an overlay.
shiploop_overrides_list() {
  local ov="$1/.shiploop/overrides"
  [ -d "$ov" ] || return 0
  (cd "$ov" && find . \( -type f -o -type l \) ! -name '.*' 2>/dev/null | LC_ALL=C sort | sed 's|^\./||')
  return 0
}

# shiploop_overrides_reconcile <workspace> <plugin-root> [--dry]: the override lifecycle. For every
# override prints "<state><TAB><path>":
#   removed   identical to the plugin's file: nothing local is left in it, so the override is deleted
#             (with --dry it is only reported)
#   shadow    differs from the plugin's file, and the plugin's file changed since the override was
#             first seen: the override hides a newer upstream version
#   unpushed  differs from the plugin's file, upstream unchanged (or a file the plugin lacks): a
#             local change /shiploop:push has not yet landed upstream
# "Changed since first seen" needs a baseline, so the first time an override is seen the plugin's
# file is copied to <workspace>/.shiploop/override-base/<path>; deleting that copy re-baselines.
# A baseline whose override is gone is deleted (not with --dry).
shiploop_overrides_reconcile() {
  local ws="$1" plugin="$2" dry="${3:-}" ov base rel f p b
  ov="$ws/.shiploop/overrides"; base="$ws/.shiploop/override-base"
  if [ -d "$base" ] && [ "$dry" != "--dry" ]; then
    while IFS= read -r rel; do
      rel="${rel#./}"
      [ -n "$rel" ] || continue
      [ -e "$ov/$rel" ] || [ -L "$ov/$rel" ] || rm -f "$base/$rel"
    done < <(cd "$base" && find . -type f 2>/dev/null)
    find "$base" -mindepth 1 -type d -empty -delete 2>/dev/null || true
  fi
  [ -d "$ov" ] && [ -n "$plugin" ] || return 0
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    f="$ov/$rel"; p="$plugin/templates/$rel"; b="$base/$rel"
    if [ -f "$p" ] && cmp -s "$f" "$p"; then
      [ "$dry" = "--dry" ] || rm -f "$f" "$b"
      printf 'removed\t%s\n' "$rel"
    elif [ ! -f "$p" ]; then
      printf 'unpushed\t%s\n' "$rel"
    else
      if [ ! -f "$b" ] && [ "$dry" != "--dry" ]; then
        mkdir -p "$(dirname "$b")" 2>/dev/null && cp "$p" "$b" 2>/dev/null
      fi
      if [ -f "$b" ] && ! cmp -s "$b" "$p"; then printf 'shadow\t%s\n' "$rel"; else printf 'unpushed\t%s\n' "$rel"; fi
    fi
  done < <(shiploop_overrides_list "$ws")
  if [ "$dry" != "--dry" ]; then
    find "$ov" -mindepth 1 -type d -empty -delete 2>/dev/null || true
  fi
  return 0
}

# shiploop_overrides_report <workspace>: the SessionStart lines for a workspace's overrides, empty
# when it has none. Runs the lifecycle (identical overrides are removed) against the plugin.
shiploop_overrides_report() {
  local ws="$1" plugin line state rel n=0 out=""
  [ -d "$ws/.shiploop/overrides" ] || [ -d "$ws/.shiploop/override-base" ] || return 0
  plugin="$(shiploop_plugin_root)"
  [ -n "$plugin" ] || return 0
  while IFS=$'\t' read -r state rel; do
    [ -n "$state" ] || continue
    n=$((n + 1))
    [ "$n" -le 8 ] || continue
    case "$state" in
      removed)  line="override removed, identical to the plugin file now: $rel" ;;
      shadow)   line="override shadows a newer upstream version: $rel (merge the upstream change into it, then delete .shiploop/override-base/$rel; or delete the override)" ;;
      unpushed) line="unpushed override: $rel (/shiploop:push sends it upstream)" ;;
    esac
    out="$out$line"$'\n'
  done < <(shiploop_overrides_reconcile "$ws" "$plugin")
  [ -z "$out" ] || printf '%s' "$out"
  [ "$n" -le 8 ] || printf '... and %s more overrides\n' "$((n - 8))"
  return 0
}

# shiploop_find_workspace [dir]: the shiploop workspace a directory sits in: the nearest ancestor
# holding scripts/lib/workspace.sh, mapped from a git worktree of the workspace to its main
# checkout (hooks act on the main checkout, as they did when its settings.json registered them by
# absolute path). Prints nothing outside a workspace. Pure bash: it runs on every matching event
# of every session on the machine, so it forks nothing.
shiploop_find_workspace() {
  local d="${1:-$PWD}" line gd main
  while [ ! -f "$d/scripts/lib/workspace.sh" ]; do
    [ -n "$d" ] && [ "$d" != "/" ] || return 0
    d="${d%/*}"
  done
  if [ -f "$d/.git" ]; then
    line=""; IFS= read -r line < "$d/.git" || true
    gd="${line#gitdir: }"
    case "$gd" in /*) ;; ?*) gd="$d/$gd" ;; esac
    case "$gd" in
      */.git/worktrees/*)
        main="${gd%/.git/worktrees/*}"
        [ -f "$main/scripts/lib/workspace.sh" ] && d="$main" ;;
    esac
  fi
  printf '%s\n' "$d"
}

# shiploop_linked_workspace [dir]: for a directory inside a repo installed beside its workspace
# (templates/lib/wrap.sh --beside), the workspace that repo belongs to: the path the repo's
# .git/shiploop-workspace names, when that path still holds scripts/lib/workspace.sh. The walk up
# stops at the first .git it meets; a .git file (a linked worktree of the repo) is followed to
# the repo's own .git. Prints nothing otherwise. Pure bash, like shiploop_find_workspace.
shiploop_linked_workspace() {
  local d="${1:-$PWD}" line gd ws
  while [ ! -e "$d/.git" ]; do
    [ -n "$d" ] && [ "$d" != "/" ] || return 0
    d="${d%/*}"
  done
  gd="$d/.git"
  if [ -f "$gd" ]; then
    line=""; IFS= read -r line < "$gd" || true
    gd="${line#gitdir: }"
    case "$gd" in /*) ;; ?*) gd="$d/$gd" ;; *) return 0 ;; esac
    case "$gd" in */.git/worktrees/*) gd="${gd%/worktrees/*}" ;; esac
  fi
  [ -f "$gd/shiploop-workspace" ] || return 0
  ws=""; IFS= read -r ws < "$gd/shiploop-workspace" || true
  [ -n "$ws" ] && [ -f "$ws/scripts/lib/workspace.sh" ] && printf '%s\n' "$ws"
  return 0
}

# shiploop_hook_registered <workspace> <path>: 0 when a settings file Claude Code loads for this
# workspace still registers a command for this hook's workspace copy (a workspace the migration off
# copied hooks has not reached yet), so the plugin's hook stays silent and nothing fires twice.
# Only hook commands count, so a permission rule naming the file does not. Without jq, or on a
# file that is not valid JSON, any mention of the path counts.
shiploop_hook_registered() {
  local inst f c cmds
  inst="$(shiploop_installed_path "$2")"
  for f in "$1/.claude/settings.json" "$1/.claude/settings.local.json" \
           ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.json"} \
           ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.local.json"}; do
    [ -f "$f" ] || continue
    c=""; IFS= read -r -d '' c < "$f" || true
    # Most files never mention the path: decide those without starting jq.
    case "$c" in *"$inst"*) ;; *) continue ;; esac
    command -v jq >/dev/null 2>&1 || return 0
    cmds="$(jq -r '.hooks[]?[]?.hooks[]?.command? // empty' "$f" 2>/dev/null)" || return 0
    case "$cmds" in *"$inst"*) return 0 ;; esac
  done
  return 1
}

# _hub_log_hook_error <workspace> <hook> <code> <stderr-file>: one line in the workspace's
# governor/hook-errors.log, which keeps the newest 200.
_hub_log_hook_error() {
  local log="$1/governor/hook-errors.log" last="" n
  mkdir -p "$1/governor" 2>/dev/null || return 0
  [ -z "$4" ] || last="$(LC_ALL=C awk 'NF { l = $0 } END { gsub(/\t/, " ", l); print substr(l, 1, 300) }' "$4" 2>/dev/null)"
  printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3" "$last" >> "$log" 2>/dev/null || return 0
  n="$(wc -l < "$log" 2>/dev/null)"
  if [ "${n:-0}" -gt 200 ]; then
    if tail -n 200 "$log" > "$log.$$" 2>/dev/null; then mv "$log.$$" "$log"; else rm -f "$log.$$"; fi
  fi
  return 0
}

# _hub_run_hook <workspace> <hook> <script> [args]: run a hook as a child, with this process's
# stdin and stdout, pass its stderr on once it ends, and exit with its code, logging a crash.
_hub_run_hook() {
  local ws="$1" hook="$2" script="$3" errf rc sig=0
  shift 3
  errf="$(mktemp "${TMPDIR:-/tmp}/shiploop-hookerr.XXXXXX" 2>/dev/null)" || errf=""
  # bash runs a trap once the foreground child returns, so the child's output is complete by then.
  trap 'sig=1' HUP
  trap 'sig=2' INT
  trap 'sig=15' TERM
  if [ -n "$errf" ]; then
    bash "$script" "$@" 2>"$errf"; rc=$?
    [ ! -s "$errf" ] || cat "$errf" >&2
  else
    bash "$script" "$@"; rc=$?
  fi
  if [ "$sig" != 0 ] && [ "$rc" = 0 ]; then rc=$((128 + sig)); fi
  if [ "$rc" != 0 ] && [ "$rc" != 2 ]; then _hub_log_hook_error "$ws" "$hook" "$rc" "$errf"; fi
  [ -z "$errf" ] || rm -f "$errf"
  exit "$rc"
}

# The runner. Only when executed, never when sourced.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  _mode="${1:-}"; _rel="${2:-}"
  case "$_mode" in
    --hook|--run) [ -n "$_rel" ] || { echo "usage: hub-resolve.sh --hook|--run <path> [args]" >&2; exit 2; } ;;
    *) echo "usage: hub-resolve.sh --hook|--run <path> [args]" >&2; exit 2 ;;
  esac
  shift 2

  if [ "$_mode" = "--hook" ]; then
    # The preamble every plugin hook begins with: silent outside a shiploop workspace, silent while
    # the workspace's own settings still register this hook's copy. One exception: a session
    # opened inside a repo installed beside its workspace gets one SessionStart line naming the
    # workspace to open Claude in, from the learnings digest's slot (one line per session start).
    _ws="$(shiploop_find_workspace "$PWD")"
    if [ -z "$_ws" ]; then
      if [ "$_rel" = "hooks/learnings-digest.sh" ]; then
        _linked="$(shiploop_linked_workspace "$PWD")"
        [ -z "$_linked" ] || printf 'shiploop: this repo is run from its workspace at %s. Open Claude there (cd %s && claude) for worktrees, workers and the shiploop hooks; in this folder they stay off.\n' "$_linked" "$_linked"
      fi
      exit 0
    fi
    shiploop_hook_registered "$_ws" "$_rel" && exit 0
  else
    _ws="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
    [ -f "$_ws/scripts/lib/workspace.sh" ] || _ws="$(shiploop_find_workspace "$PWD")"
    [ -n "$_ws" ] || { echo "hub-resolve: not inside a shiploop workspace (no scripts/lib/workspace.sh above $PWD)" >&2; exit 1; }
  fi

  if [ -n "${SHIPLOOP_PLUGIN_ROOT:-}" ] && [ ! -f "$SHIPLOOP_PLUGIN_ROOT/templates/lib/hub-resolve.sh" ]; then
    echo "hub-resolve: SHIPLOOP_PLUGIN_ROOT=$SHIPLOOP_PLUGIN_ROOT is not a shiploop plugin checkout (no templates/lib/hub-resolve.sh)" >&2
    [ "$_mode" = "--hook" ] && exit 0
    exit 1
  fi

  _plugin="$(shiploop_plugin_root)"

  # The install profile (lib/profile.sh): resolve the workspace's profile and component switches
  # into the environment the served script inherits, and leave before a hook whose component is
  # off starts at all.
  # The served tree is worked out once and used for both files the runner serves.
  _troot=""
  [ -n "$_plugin" ] && _troot="$(shiploop_templates_root "$_ws" "$_plugin")"
  _profile_lib=""
  [ -n "$_plugin" ] && _hub_served "$_ws" "$_plugin" lib/profile.sh && _profile_lib="$_troot/lib/profile.sh"
  if [ -n "$_profile_lib" ] && [ -f "$_profile_lib" ]; then
    # shellcheck source=/dev/null
    . "$_profile_lib"
    shiploop_profile_env "$_ws"
    if [ "$_mode" = "--hook" ]; then
      shiploop_hook_on "$_rel" || exit 0
    fi
  fi

  # A workspace's own hook, scripts/hooks/<name>.sh: scaffold.sh's settings-merge registers it from
  # its header, the gate above switches it by its declared component, and it runs from the
  # workspace, since the plugin never serves it. Same contract as a plugin hook: the payload on
  # stdin, GOVERN_WS_ROOT and SHIPLOOP_PLUGIN_ROOT exported. A missing file is silent (its entry
  # leaves settings on the next settings-merge).
  if [ "$_mode" = "--hook" ]; then
    case "$_rel" in
      scripts/hooks/*..*) exit 0 ;;
      scripts/hooks/*)
        [ -f "$_ws/$_rel" ] || exit 0
        export GOVERN_WS_ROOT="$_ws" SHIPLOOP_WS_HOOK=1
        [ -n "$_plugin" ] && export SHIPLOOP_PLUGIN_ROOT="$_plugin"
        _hub_run_hook "$_ws" "$_rel" "$_ws/$_rel" "$@"
        ;;
    esac
  fi

  _target=""
  [ -n "$_plugin" ] && _hub_served "$_ws" "$_plugin" "$_rel" && _target="$_troot/$_rel"
  if [ -z "$_target" ]; then
    # No plugin resolves (CI, a bare clone): the workspace's installed copy, while it still has one.
    _copy="$_ws/$(shiploop_installed_path "$_rel")"
    if [ "$_mode" = "--run" ] && [ -f "$_copy" ]; then
      _target="$_copy"
    else
      echo "hub-resolve: cannot serve '$_rel': no shiploop plugin found (set SHIPLOOP_PLUGIN_ROOT to a hub checkout)" >&2
      [ "$_mode" = "--hook" ] && exit 0
      exit 1
    fi
  fi
  export GOVERN_WS_ROOT="$_ws"
  [ -n "$_plugin" ] && export SHIPLOOP_PLUGIN_ROOT="$_plugin"
  [ "$_mode" != "--hook" ] || _hub_run_hook "$_ws" "$_rel" "$_target" "$@"
  exec bash "$_target" "$@"
fi
