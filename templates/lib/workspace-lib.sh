#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# workspace-lib.sh: the helper functions every mechanism script uses to read a
# workspace's config. Served from the plugin, so a helper added here reaches every
# workspace the day it ships; the workspace's own scripts/lib/workspace.sh holds
# config only.
#
# Source, don't execute:  source "<lib>/workspace-lib.sh" <workspace-root>
#
# It sources <workspace-root>/scripts/lib/workspace.sh first, then defines each
# helper the config did not define itself. A workspace.sh written before the
# split still carries its own copies of the helpers; those stand, and any helper
# it lacks comes from here. wsp_repo_slug and wsp_repo_localdir are override
# points: a workspace defines them in its workspace.sh to map a repo to another
# owner or checkout dir.
# ─────────────────────────────────────────────────────────────────────────────
# The install profile and component switches resolve first (profile.sh, beside this file), so the
# `${KNOB:-default}` lines in workspace.sh keep a value the profile set.
# shellcheck source=/dev/null
if [ -f "$(dirname "${BASH_SOURCE[0]}")/profile.sh" ]; then
  . "$(dirname "${BASH_SOURCE[0]}")/profile.sh"
  shiploop_profile_env "${1:-${GOVERN_WS_ROOT:-${META_ROOT:-$PWD}}}"
fi
# shellcheck source=/dev/null
source "${1:-${GOVERN_WS_ROOT:-${META_ROOT:-$PWD}}}/scripts/lib/workspace.sh"

# ── Derived helpers (bash 3.2 safe: index lookups, no associative arrays) ───
# Index of <repo> in REPOS, or non-zero exit if absent.
declare -F wsp_repo_index >/dev/null || wsp_repo_index() {
  local r="$1" i
  for i in "${!REPOS[@]}"; do [ "${REPOS[$i]}" = "$r" ] && { echo "$i"; return 0; }; done
  return 1
}

# Port for <repo> at worktree <slot> (slot 0 = main checkout). Empty if the repo
# has no base port or isn't known.
declare -F wsp_repo_port >/dev/null || wsp_repo_port() {
  local i base
  i=$(wsp_repo_index "$1") || return 0
  base="${REPO_PORTS[$i]:-}"
  [ -n "$base" ] || return 0
  echo $(( base + ${2:-0} * SLOT_PORT_STEP ))
}

# Environment-variable NAME a repo's dev port is exported under before its dev command runs
# (e.g. `shiploop-site` -> `SHIPLOOP_SITE_PORT`). Uppercase, non-alphanumerics mapped to `_`,
# suffixed `_PORT`. Empty if the repo isn't known. scripts/dev.sh exports this variable (with the
# resolved port) into the environment of each repo's dev command; a dev_cmd template that
# interpolates `$<NAME>` gets the slot's real port, never an empty string.
declare -F wsp_repo_portvar >/dev/null || wsp_repo_portvar() {
  local i name
  i=$(wsp_repo_index "$1") || return 0
  name="${REPOS[$i]}"
  [ -n "$name" ] || return 0
  printf '%s_PORT\n' "$(printf '%s' "$name" | tr '[:lower:]-' '[:upper:]_')"
}

# Dev command for <repo> (empty if unknown).
declare -F wsp_repo_cmd >/dev/null || wsp_repo_cmd() {
  local i
  i=$(wsp_repo_index "$1") || return 0
  echo "${REPO_CMDS[$i]:-}"
}

# Comma-joined REPOS (handy for --only defaults and messages).
declare -F wsp_repos_csv >/dev/null || wsp_repos_csv() { local IFS=,; echo "${REPOS[*]}"; }

# Is <repo> in the auto-merge allowlist? (word-split over the space
# list; a blank GOVERN_MERGE_REPOS just iterates nothing, so it is empty-safe under set -u)
declare -F wsp_is_merge_repo >/dev/null || wsp_is_merge_repo() {
  local r="$1" a
  for a in ${GOVERN_MERGE_REPOS:-}; do [ "$r" = "$a" ] && return 0; done
  return 1
}

# Is <repo> local-first? (no deployed prod DB → additive migrations self-apply as code.) Empty list =
# feature off = always returns 1 (nothing is local-first).
declare -F wsp_is_local_first_repo >/dev/null || wsp_is_local_first_repo() {
  local r="$1" a
  for a in ${GOVERN_LOCAL_FIRST_REPOS:-}; do [ "$r" = "$a" ] && return 0; done
  return 1
}

# owner/repo slug for a short repo name, what `gh --repo` wants. Default "$GITHUB_ORG/<repo>";
# a workspace overrides it in workspace.sh for a repo under a different owner.
declare -F wsp_repo_slug >/dev/null || wsp_repo_slug() { # short-repo-name -> owner/repo
  printf '%s/%s' "$GITHUB_ORG" "$1"
}

# Local checkout dir for a short repo name. Default "$META_ROOT/<repo>" (a sub-folder of the main
# checkout); a workspace overrides it in workspace.sh for a repo whose working copy lives elsewhere.
# Used by merge-pr.sh to delete a lingering local ticket-<N> branch after a squash-merge.
declare -F wsp_repo_localdir >/dev/null || wsp_repo_localdir() { # short-repo-name -> abs path
  printf '%s/%s' "$META_ROOT" "$1"
}
