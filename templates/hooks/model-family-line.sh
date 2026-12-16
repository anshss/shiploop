#!/usr/bin/env bash
# SessionStart hook: under an active model profile, tell the advisor which model family it runs on.
#
# Everything an advisor reads about models names Claude tiers, and the Agent tool's `model`
# parameter takes only Claude's aliases, so a session on another family would reach for a Claude
# name by habit. This prints the family's own models once per session, so the advisor spawns by
# type and, when the work needs a different model, names one of them (a `Model: <id>` first prompt
# line, or `govern:dispatch -- <N> --model <id>`). When the profile lists prices, one line gives
# each priced model's cost relative to the top model and the date the prices were read: a single
# ratio per model when its input, cached-input and output ratios agree within 10%, all three
# otherwise; a model with no price prints no ratio. The last line is for the operator: how a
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
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
common="$SELF_ROOT/scripts/govern/lib/common.sh"
[ -f "$common" ] || common="$SELF_ROOT/govern/lib/common.sh"
[ -f "$common" ] || exit 0

(
  export GOVERN_WS_ROOT="$HOOK_WS"
  # shellcheck source=/dev/null
  source "$common" 2>/dev/null || exit 0
  set +e
  family="$(govern::model_profile_get FAMILY)"
  models="$(govern::model_profile_picker | paste -sd ',' - | sed 's/,/, /g')"
  [ -n "$family" ] && [ -n "$models" ] || exit 0
  echo "Model family: $family. Models, highest first: $models. Spawn by type; never pass \`model\`; to choose a model, name one of these."
  top="$(govern::model_profile_picker | sed -n '1p')"
  top_price="$(govern::model_profile_price "$top")"
  if [ -n "$top_price" ]; then
    parts=""
    while IFS= read -r m; do
      [ -n "$m" ] || continue
      p="$(govern::model_profile_price "$m")"
      [ -n "$p" ] || continue
      r="$(awk -v p="$p" -v t="$top_price" 'BEGIN {
        split(p, a, "/"); split(t, b, "/")
        if (b[1] + 0 <= 0 || b[2] + 0 <= 0 || b[3] + 0 <= 0) exit
        r1 = a[1] / b[1]; r2 = a[2] / b[2]; r3 = a[3] / b[3]
        lo = r1; hi = r1
        if (r2 < lo) lo = r2; if (r2 > hi) hi = r2; if (r3 < lo) lo = r3; if (r3 > hi) hi = r3
        if (lo > 0 && hi <= lo * 1.1) printf "%.2gx", (r1 + r2 + r3) / 3
        else printf "in %.2gx, cached %.2gx, out %.2gx", r1, r2, r3
      }')"
      [ -n "$r" ] || continue
      parts="${parts:+$parts · }${m%%\[*} $r"
    done <<< "$(govern::model_profile_picker)"
    read_on="$(govern::model_profile_get PRICES_READ)"
    [ -n "$parts" ] && echo "Cost relative to ${top%%\[*} (vendor list prices${read_on:+ read $read_on}): $parts."
  fi
  echo "Switch models with \`/model\` and press \`s\` (this session only). \`Enter\` saves the id into the user settings your plain \`claude\` launches also read."
) 2>/dev/null
exit 0
