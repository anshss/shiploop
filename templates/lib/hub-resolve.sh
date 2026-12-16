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
#                                              then the resolved script
#   bash hub-resolve.sh --run  <path> [args]   a workspace npm script (package.json): the resolved
#                                              script, run for the workspace this copy sits in
#                                              (<workspace>/scripts/lib/hub-resolve.sh)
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

# hub_resolve_dir [probe] — print the first candidate directory containing <probe> (default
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

# shiploop_plugin_root — the plugin root mechanism files are served from: the first candidate
# holding templates/lib/hub-resolve.sh. Prints nothing when none resolves.
shiploop_plugin_root() { hub_resolve_dir templates/lib/hub-resolve.sh; }

# shiploop_installed_path <path> — where scaffold installs the workspace copy of a mechanism path
# (hooks/<x>.sh -> scripts/<x>.sh, everything else -> scripts/<path>).
shiploop_installed_path() {
  case "$1" in
    hooks/*) printf 'scripts/%s\n' "${1#hooks/}" ;;
    *)       printf 'scripts/%s\n' "$1" ;;
  esac
}

# _hub_link_children <src-dir> <dst-dir> — symlink every entry of src into dst.
_hub_link_children() {
  local f
  for f in "$1"/* "$1"/.[!.]*; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    ln -s "$f" "$2/${f##*/}" 2>/dev/null || true
  done
  return 0
}

# shiploop_templates_root <workspace> <plugin> — the templates tree to serve <workspace> from.
# Without overrides that is <plugin>/templates. With any file under <workspace>/.shiploop/overrides/,
# it is an overlay: a tree of links to <plugin>/templates with every override linked in place of
# the plugin file it shadows, so a script's sibling lookups (`$DIR/lib/x.sh`) see the overrides too
# and an overridden script finds the plugin's other files beside it. The overlay is built once per
# (plugin, set of override paths) under TMPDIR; override contents are linked, so edits take effect
# without a rebuild.
shiploop_templates_root() {
  local ws="$1" plugin="$2" ov="$1/.shiploop/overrides" list key dir tmp full rel src base part
  if [ ! -d "$ov" ]; then printf '%s\n' "$plugin/templates"; return 0; fi
  list="$(cd "$ov" && find . \( -type f -o -type l \) ! -name '.*' 2>/dev/null | LC_ALL=C sort)"
  if [ -z "$list" ]; then printf '%s\n' "$plugin/templates"; return 0; fi
  key="$(printf '%s\n%s\n%s\n' "$plugin" "$ov" "$list" | cksum | awk '{print $1}')"
  dir="${TMPDIR:-/tmp}"; dir="${dir%/}/shiploop-overlay-$(id -u 2>/dev/null || echo 0)-$key"
  if [ ! -d "$dir" ]; then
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
    ln -s "$tmp" "$dir" 2>/dev/null || rm -rf "$tmp"
  fi
  printf '%s\n' "$dir"
}

# shiploop_resolve <workspace> <path> — the file to run for a mechanism path: the workspace's
# override when present, else the plugin's template. Prints nothing when neither exists.
shiploop_resolve() {
  local ws="$1" rel="$2" plugin
  if [ -f "$ws/.shiploop/overrides/$rel" ]; then
    plugin="$(shiploop_plugin_root)"
    if [ -n "$plugin" ]; then printf '%s/%s\n' "$(shiploop_templates_root "$ws" "$plugin")" "$rel"
    else printf '%s\n' "$ws/.shiploop/overrides/$rel"; fi
    return 0
  fi
  plugin="$(shiploop_plugin_root)"
  [ -n "$plugin" ] && [ -f "$plugin/templates/$rel" ] && printf '%s/%s\n' "$(shiploop_templates_root "$ws" "$plugin")" "$rel"
  return 0
}

# shiploop_find_workspace [dir] — the shiploop workspace a directory sits in: the nearest ancestor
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

# shiploop_hook_registered <workspace> <path> — 0 when a settings file Claude Code loads for this
# workspace still registers a command for this hook's workspace copy (a workspace the migration off
# copied hooks has not reached yet), so the plugin's hook stays silent and nothing fires twice.
shiploop_hook_registered() {
  local inst f c
  inst="$(shiploop_installed_path "$2")"
  for f in "$1/.claude/settings.json" "$1/.claude/settings.local.json" \
           ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.json"} \
           ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.local.json"}; do
    [ -f "$f" ] || continue
    c=""; IFS= read -r -d '' c < "$f" || true
    case "$c" in *"$inst"*) return 0 ;; esac
  done
  return 1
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
    # the workspace's own settings still register this hook's copy.
    _ws="$(shiploop_find_workspace "$PWD")"
    [ -n "$_ws" ] || exit 0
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
  _target="$(shiploop_resolve "$_ws" "$_rel")"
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
  exec bash "$_target" "$@"
fi
