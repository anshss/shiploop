#!/usr/bin/env bash
# ── Install profile: which shiploop components run in a workspace ──
# Source, don't execute. (The model profile, SHIPLOOP_MODEL_PROFILE, is a different thing: it picks
# models. This file picks components.)
#
# SHIPLOOP_PROFILE=thin|full in scripts/lib/workspace.sh sets every component's default, and each
# component's own switch overrides it. A workspace with no profile line is full: it was scaffolded
# before profiles existed, and full is every component on, the way it ran then. A new install writes
# thin.
#
# shiploop_profile_env <workspace> resolves the profile and every switch in the table below and
# exports them, so a hook or script reads one plain variable. Each switch resolves, in order: a
# non-empty value in the environment (settings.json env, the shell), then a literal assignment in
# workspace.sh, then the profile's default. The `KNOB="${KNOB:-default}"` lines workspace.sh ships
# for the GOVERN_* knobs are the template's defaults, not a choice, so they never beat the profile;
# a literal `export GOVERN_RULES_ON_TOUCH=1` does. Both the hook runner (lib/hub-resolve.sh) and
# lib/workspace-lib.sh call it, so it runs before workspace.sh's own `${KNOB:-default}` lines.
#
# Pure bash on purpose: the hook runner calls it on every hook event of every session in a
# workspace, so it forks nothing.

# The table: <switch> <thin default> <full default>. "-" leaves the knob unset under that profile,
# so the code's own default applies (the value every workspace ran with before profiles existed).
# The GOVERN_* rows are knobs that predate profiles; their names and code defaults stay as they were.
_SHIPLOOP_COMPONENTS='
SHIPLOOP_WORKTREES 1 1
SHIPLOOP_LEARNINGS 1 1
SHIPLOOP_ABILITY_HABIT 1 1
SHIPLOOP_WORKERS 1 1
SHIPLOOP_ROUTER_POSTURE 0 1
SHIPLOOP_STOP_BOOKKEEPING 0 1
SHIPLOOP_STEER_REPORT 0 1
SHIPLOOP_LESSONS 0 1
SHIPLOOP_SPEND_AWARENESS 1 1
SHIPLOOP_MAIN_CHECK 0 1
GOVERN_RULES_ON_TOUCH 0 -
GOVERN_SESSION_RECONCILE 0 -
GOVERN_POST_MERGE_GATE 0 -
GOVERN_EXTERNALIZE_LANE 0 -
GOVERN_CHILD_USAGE_LINE - -
GOVERN_BG_LEDGER - -
GOVERN_BG_WAIT_GUARD - -
SHIPLOOP_PACK_INCIDENT_RESPONSE 0 0
SHIPLOOP_PACK_WHY_FAILED 0 0
SHIPLOOP_PACK_DEPLOY_DRIFT 0 0
'

# shiploop_components: the table, one "<switch> <thin> <full>" row per line.
shiploop_components() {
  local line
  while IFS= read -r line; do
    [ -n "$line" ] && printf '%s\n' "$line"
  done <<EOF
$_SHIPLOOP_COMPONENTS
EOF
  return 0
}

# _shiploop_ws_literal <file>: set _slp_ws_<NAME> for every switch in the table that workspace.sh
# assigns a choice to (the last assignment wins, as when the file is sourced), and _slp_ws_profile.
# Commented lines are skipped. A `"${NAME:-v}"` value counts as a choice for SHIPLOOP_* names (no
# template line ships one) and as the template default, so no choice, for GOVERN_* names.
_shiploop_ws_literal() {
  local f="$1" line name val names=" "
  local row_n row_t row_f
  while read -r row_n row_t row_f; do
    [ -n "$row_n" ] || continue
    names="$names$row_n "
    unset "_slp_ws_$row_n"
  done <<EOF
$_SHIPLOOP_COMPONENTS
EOF
  _slp_ws_profile=""
  [ -f "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      *SHIPLOOP_*=*|*GOVERN_*=*) ;;
      *) continue ;;
    esac
    [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
    name="${BASH_REMATCH[2]}"; val="${BASH_REMATCH[3]}"
    case "$name" in
      SHIPLOOP_PROFILE) ;;
      *) case "$names" in *" $name "*) ;; *) continue ;; esac ;;
    esac
    case "$val" in
      \"*) val="${val#\"}"; val="${val%%\"*}" ;;
      \'*) val="${val#\'}"; val="${val%%\'*}" ;;
      *)   val="${val%%[[:space:]]*}" ;;
    esac
    if [[ "$val" =~ ^\$\{[A-Z][A-Z0-9_]*:-(.*)\}$ ]]; then
      case "$name" in
        GOVERN_*) continue ;;
        *) val="${BASH_REMATCH[1]}" ;;
      esac
    fi
    case "$val" in *'$'*|*'`'*) continue ;; esac
    if [ "$name" = "SHIPLOOP_PROFILE" ]; then
      _slp_ws_profile="$val"
    else
      printf -v "_slp_ws_$name" '%s' "$val"
    fi
  done < "$f"
  return 0
}

# shiploop_profile_env <workspace>: resolve and export SHIPLOOP_PROFILE and every switch in the
# table (see the header). Once per workspace per process tree: SHIPLOOP_PROFILE_RESOLVED records the
# workspace, and SHIPLOOP_PROFILE_SET the names this function exported, so a later call for another
# workspace (a scratch workspace a test or a port builds) first drops them instead of reading them
# back as the operator's environment.
shiploop_profile_env() {
  local ws="${1:-}" n row_n row_t row_f profile v set_names="" lit
  [ -n "$ws" ] || return 0
  [ "${SHIPLOOP_PROFILE_RESOLVED:-}" = "$ws" ] && return 0
  if [ -n "${SHIPLOOP_PROFILE_RESOLVED:-}" ]; then
    for n in ${SHIPLOOP_PROFILE_SET:-}; do unset "$n"; done
  fi
  _shiploop_ws_literal "$ws/scripts/lib/workspace.sh"
  if [ -n "${SHIPLOOP_PROFILE:-}" ]; then
    profile="$SHIPLOOP_PROFILE"
  else
    profile="${_slp_ws_profile:-full}"
    set_names="SHIPLOOP_PROFILE"
  fi
  case "$profile" in thin|full) ;; *) profile=full ;; esac
  export SHIPLOOP_PROFILE="$profile"
  while read -r row_n row_t row_f; do
    [ -n "$row_n" ] || continue
    eval "v=\"\${$row_n:-}\""
    [ -n "$v" ] && continue
    lit="_slp_ws_$row_n"
    if [ -n "${!lit+x}" ] && [ -n "${!lit}" ]; then
      v="${!lit}"
    elif [ "$profile" = "thin" ]; then
      v="$row_t"
    else
      v="$row_f"
    fi
    [ "$v" = "-" ] && continue
    export "$row_n=$v"
    set_names="$set_names $row_n"
  done <<EOF
$_SHIPLOOP_COMPONENTS
EOF
  export SHIPLOOP_PROFILE_RESOLVED="$ws" SHIPLOOP_PROFILE_SET="${set_names# }"
  return 0
}

# shiploop_switch_on <switch>: rc 0 when the switch is on. An unset switch is on: a knob absent from
# the environment means no profile turned it off (a script run outside the runner, or a full
# workspace's GOVERN_* knob left to its code default).
shiploop_switch_on() {
  local v
  eval "v=\"\${$1:-1}\""
  [ "$v" != "0" ]
}

# shiploop_hook_on <mechanism-path>: rc 0 when the component a plugin hook belongs to is on, so the
# runner execs it; rc 1 sends the runner out before the hook starts. A hook not listed here belongs
# to no switchable component and always runs (its own knobs, when it has any, are read inside it).
shiploop_hook_on() {
  case "$1" in
    hooks/learnings-digest.sh)       shiploop_switch_on SHIPLOOP_LEARNINGS ;;
    hooks/ability-habit.sh)          shiploop_switch_on SHIPLOOP_ABILITY_HABIT ;;
    hooks/check-main-on-main.sh)     shiploop_switch_on SHIPLOOP_MAIN_CHECK ;;
    hooks/session-reconcile.sh)      shiploop_switch_on GOVERN_SESSION_RECONCILE ;;
    hooks/router-posture-reminder.sh) shiploop_switch_on SHIPLOOP_ROUTER_POSTURE ;;
    hooks/router-posture-guard.sh)   shiploop_switch_on SHIPLOOP_WORKERS || shiploop_switch_on SHIPLOOP_ROUTER_POSTURE ;;
    hooks/rules-on-touch.sh)         shiploop_switch_on GOVERN_RULES_ON_TOUCH ;;
    hooks/advisor-steer-guard.sh)    shiploop_switch_on SHIPLOOP_STEER_REPORT ;;
    hooks/ticket-sweep-reminder.sh)  shiploop_switch_on SHIPLOOP_STOP_BOOKKEEPING ;;
    hooks/session-spend.sh)          shiploop_switch_on SHIPLOOP_SPEND_AWARENESS ;;
    hooks/worker-report-capture.sh)  shiploop_switch_on SHIPLOOP_WORKERS ;;
    hooks/bg-task-ledger.sh)         shiploop_switch_on GOVERN_BG_LEDGER ;;
    hooks/agent-progress-guard.sh)   shiploop_switch_on GOVERN_BG_WAIT_GUARD ;;
    hooks/child-usage-line.sh)       shiploop_switch_on GOVERN_CHILD_USAGE_LINE ;;
    worktree/session-end-cleanup.sh) shiploop_switch_on SHIPLOOP_WORKTREES ;;
    scripts/hooks/*)                 shiploop_ws_hook_on "$1" ;;
    *) return 0 ;;
  esac
}

# The events a workspace hook may declare: the ones Claude Code reads under "hooks" in a settings
# file. A name outside this list is never registered, since an unknown key can make Claude Code
# reject the whole settings file.
SHIPLOOP_HOOK_EVENTS='PreToolUse PostToolUse UserPromptSubmit Stop SubagentStop SessionStart SessionEnd PreCompact Notification TeammateIdle'

# The command scaffold.sh's settings-merge registers for scripts/hooks/<name>.sh, up to the name: the
# workspace's own resolver copy, found through CLAUDE_PROJECT_DIR (set in every hook's environment)
# so the one entry serves the main checkout and every worktree. doctor.sh reads it to tell the
# registry's entries from hand-written ones.
# shellcheck disable=SC2016
SHIPLOOP_WS_HOOK_CMD_PREFIX='bash "${CLAUDE_PROJECT_DIR}/scripts/lib/hub-resolve.sh" --hook scripts/hooks/'

# shiploop_hook_header <file>: read a workspace hook's declaration, the comment lines at the top of
# scripts/hooks/<name>.sh:
#   # event: <one of SHIPLOOP_HOOK_EVENTS>
#   # matcher: <regex or *>        (optional)
#   # timeout: <seconds>           (optional)
#   # component: <SWITCH>          (optional)
#   # what: <one line>
# Sets _slp_hk_event, _slp_hk_matcher, _slp_hk_timeout, _slp_hk_component and _slp_hk_what, each
# empty when its line is absent; the first line of a key wins. Reading stops at the first line that
# is neither a comment nor blank, so nothing in the code below the header counts. rc 1 when the file
# cannot be read. Pure bash: the hook runner calls it on every event of a workspace hook.
shiploop_hook_header() {
  local line key val cur
  _slp_hk_event=""; _slp_hk_matcher=""; _slp_hk_timeout=""; _slp_hk_component=""; _slp_hk_what=""
  [ -f "$1" ] && [ -r "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      '') continue ;;
      '#'*) ;;
      *) break ;;
    esac
    [[ "$line" =~ ^#[[:space:]]*(event|matcher|timeout|component|what):[[:space:]]*(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
    val="${val%"${val##*[![:space:]]}"}"
    cur="_slp_hk_$key"
    [ -n "${!cur}" ] || printf -v "$cur" '%s' "$val"
  done < "$1"
  return 0
}

# shiploop_hook_event_ok <event>: rc 0 when the event is one a workspace hook may declare.
shiploop_hook_event_ok() {
  case " $SHIPLOOP_HOOK_EVENTS " in *" $1 "*) [ -n "$1" ] ;; *) return 1 ;; esac
}

# shiploop_ws_hook_on <scripts/hooks/<name>.sh>: rc 0 when a workspace hook's declared component is
# on, so the runner execs it. The workspace is the one shiploop_profile_env resolved. A hook with no
# `# component:` line belongs to no switch and always runs. A switch in the table above resolves the
# way it does for the plugin's own hooks; any other name is read from the environment, then from its
# last literal assignment in workspace.sh, and is on when neither sets it.
shiploop_ws_hook_on() {
  local ws="${SHIPLOOP_PROFILE_RESOLVED:-}" sw v
  [ -n "$ws" ] || return 0
  shiploop_hook_header "$ws/$1" || return 0
  sw="$_slp_hk_component"
  [[ "$sw" =~ ^[A-Z][A-Z0-9_]*$ ]] || return 0
  case "$_SHIPLOOP_COMPONENTS" in
    *"
$sw "*) shiploop_switch_on "$sw"; return ;;
  esac
  eval "v=\"\${$sw:-}\""
  if [ -z "$v" ]; then
    _shiploop_ws_value "$ws/scripts/lib/workspace.sh" "$sw"
    v="$_slp_ws_val"
  fi
  [ "${v:-1}" != "0" ]
}

# _shiploop_ws_value <file> <name>: set _slp_ws_val to the value of the last literal assignment of
# <name> in the file (quotes stripped; a "${NAME:-v}" default counts as v), empty when there is none
# or the value is computed. Comment lines never match.
_shiploop_ws_value() {
  local line val
  _slp_ws_val=""
  [ -f "$1" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?$2=(.*)$ ]] || continue
    val="${BASH_REMATCH[2]}"
    case "$val" in
      \"*) val="${val#\"}"; val="${val%%\"*}" ;;
      \'*) val="${val#\'}"; val="${val%%\'*}" ;;
      *)   val="${val%%[[:space:]]*}" ;;
    esac
    [[ "$val" =~ ^\$\{[A-Z][A-Z0-9_]*:-(.*)\}$ ]] && val="${BASH_REMATCH[1]}"
    case "$val" in *'$'*|*'`'*) continue ;; esac
    _slp_ws_val="$val"
  done < "$1"
  return 0
}
