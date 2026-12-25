#!/usr/bin/env bash
# remember-model.sh: PostModelSwitch hook that keeps one remembered model per model family.
#
# /model saves its pick to the one user settings file every family shares, so a pick made in one
# family's session becomes the start model of the next session of another. This records the pick
# in ~/.shiploop/last-model/<family> instead, and that family's launcher starts from it. The family
# is SHIPLOOP_MODEL_PROFILE, or `claude` when no profile is active.
#
# Only a pick the operator saved is recorded:
#   - source must be `command` or `picker`; a fallback, a resume or an SDK host is not a pick
#   - the model the request named must be the one the user settings now hold; a pick made for this
#     session only leaves that file alone, so it is not remembered either
# The Default row names no model. The model it resolved to is recorded, because `default` is not a
# value ANTHROPIC_MODEL understands.
#
# tools/launcher-setup.sh installs a copy as ~/.shiploop/launchers/remember-model.sh. It prints
# nothing (a PostModelSwitch hook's stdout becomes model context) and always exits 0: failing to
# remember a model must never disturb the session.
set -u

command -v jq >/dev/null 2>&1 || exit 0
[ -n "${HOME:-}" ] || exit 0

family="${SHIPLOOP_MODEL_PROFILE:-claude}"
case "$family" in [!a-z]*|*[!a-z0-9_]*) exit 0 ;; esac

input="$(cat)"
field() { jq -r "$1 // empty" 2>/dev/null <<<"$input"; }

case "$(field .source)" in command|picker) ;; *) exit 0 ;; esac

requested="$(field .requested_model)"
saved="$(jq -r '.model // empty' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" 2>/dev/null)"
[ "$requested" = "$saved" ] || exit 0

model="${requested:-$(field .to_model)}"
[[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._:/@-]*(\[[A-Za-z0-9]+\])?$ ]] || exit 0

dir="$HOME/.shiploop/last-model"
mkdir -p "$dir" 2>/dev/null || exit 0
# Renamed into place, so a launcher starting at the same moment never reads half a name.
tmp="$(mktemp "$dir/.$family.XXXXXX" 2>/dev/null)" || exit 0
printf '%s\n' "$model" > "$tmp" && mv -f "$tmp" "$dir/$family" || rm -f "$tmp"
exit 0
