#!/usr/bin/env bash
# SessionStart hook: under an active model profile, tell the advisor which model family it runs on.
#
# Everything an advisor reads about models names Claude tiers, and the Agent tool's `model`
# parameter takes only Claude's aliases, so a session on another family would reach for a Claude
# name by habit. This prints the family's own models once per session, so the advisor spawns by
# type and, when the work needs a different model, names one of them (a `Model: <id>` first prompt
# line, or `govern:dispatch -- <N> --model <id>`). The second line is for the operator: how a
# session's model is switched.
#
# With no profile active it prints nothing: silence is the correct output for a Claude session
# launched plain. The profile is read through the govern scripts' own reader, so this hook and the
# router can never disagree about which models the family holds.
#
# Output contract: a SessionStart hook's stdout (exit 0) is added to the session's context. Never
# block, always exit 0.
set -uo pipefail

[ -n "${SHIPLOOP_MODEL_PROFILE:-}" ] || exit 0
SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
common="$SELF_ROOT/scripts/govern/lib/common.sh"
[ -f "$common" ] || exit 0

(
  export GOVERN_WS_ROOT="$SELF_ROOT"
  # shellcheck source=/dev/null
  source "$common" 2>/dev/null || exit 0
  set +e
  family="$(govern::model_profile_get FAMILY)"
  models="$(govern::model_profile_picker | paste -sd ',' - | sed 's/,/, /g')"
  [ -n "$family" ] && [ -n "$models" ] || exit 0
  echo "Model family: $family. Models, highest first: $models. Spawn by type; never pass \`model\`; to choose a model, name one of these."
  echo "Switch models with \`/model\` and press \`s\` (this session only). \`Enter\` saves the id into the user settings your plain \`claude\` launches also read."
) 2>/dev/null
exit 0
