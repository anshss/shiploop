#!/usr/bin/env bash
# UserPromptSubmit hook: prime the ROUTER POSTURE once per session.
#
# Why this exists: the delegation rule in CLAUDE.md makes "delegate heavy work to a child Agent,
# keep the driver context thin" a HARD rule, but it's one item in a large file.
# Per-turn cost is proportional to THIS session's context size, which is re-sent
# in full every turn — so a driver that reads big files / runs verbose builds /
# investigates inline bloats the window and re-pays for it on every later turn.
# A live interactive transcript here measured 9.7 MB; a governor worker never
# gets near that because it's a throwaway sub-session. This hook surfaces the
# rule at the moment a task arrives so the session adopts the posture from the
# start.
#
# Fire-ONCE-per-session by design: the standing rule already lives in CLAUDE.md
# (loaded every turn at zero marginal cost), so re-injecting it on every prompt
# would just add tokens each turn, and the rule is already in context. We prime
# once (marker keyed on session_id, mirroring ticket-sweep-reminder.sh) to set
# the posture, then stay quiet.
#
# The ticket-shaped CLAUSE below is CONDITIONAL on whether the named ticket already
# carries a **Proposed solution:**, so the banner is a dispatch QUALIFIER rather than a
# dispatch ACCELERATOR. Ticket-shaped work naming a ticket with no proposal yet means the
# advisor's next move is to WRITE one, not to dispatch a worker; a ticket that already
# carries one routes to a worker exactly as before. Resolution is best-effort and degrades
# to the unconditional wording (never a hard fail) on ANY of: no python3, no resolvable
# ticket number in the prompt, or ticket-proposal.sh not present on this workspace's
# govern install.
#
# Output contract: a UserPromptSubmit hook's stdout (on exit 0) is added to the
# model's context as additional guidance. Never block — always exit 0.
set -uo pipefail

# --- read the UserPromptSubmit stdin payload (session_id, prompt, cwd) ---
payload="$(cat 2>/dev/null || true)"
get() { printf '%s' "$payload" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'; }
session_id="$(get session_id)"
[ -n "$session_id" ] || session_id="nosession"

# --- session opt-out (GOVERN_SESSION_OPTOUT_DIR; unset = off) ---
# A workspace whose own tooling drives some sessions (a loop that owns its Stop decision, say) marks
# them by touching $GOVERN_SESSION_OPTOUT_DIR/<session_id>; a marker younger than
# GOVERN_SESSION_OPTOUT_HOURS (default 6) makes this hook exit silently. Checked before the
# once-per-session marker, so a skipped session never spends it. Read from the hook's environment,
# before workspace.sh is sourced: set it in .claude/settings.json `env`.
# Settings `env` is inherited by every subprocess the session starts (tests, eval gates, the post-merge
# check), so a test that spawns a reader of this folder must set the variable itself; use a per-user
# absolute path, not a shared /tmp one.
if [ -n "${GOVERN_SESSION_OPTOUT_DIR:-}" ] && [ "$session_id" != "nosession" ]; then
  _optout="${GOVERN_SESSION_OPTOUT_DIR%/}/$session_id"
  if [ -f "$_optout" ]; then
    _hours="${GOVERN_SESSION_OPTOUT_HOURS:-6}"
    case "$_hours" in (""|*[!0-9]*) _hours=6 ;; esac
    # GNU stat first, then BSD; on GNU, `stat -f` prints file-system noise, hence the digit strip.
    _mt="$(stat -c %Y "$_optout" 2>/dev/null || stat -f %m "$_optout" 2>/dev/null || echo 0)"
    _mt="${_mt//[!0-9]/}"; [ -n "$_mt" ] || _mt=0
    [ $(( $(date +%s) - _mt )) -le $(( _hours * 3600 )) ] && exit 0
  fi
fi

# --- once-per-session marker (inside this session's own state dir; the SessionEnd
#     hook removes the whole dir, so the marker no longer outlives its session) ---
# shellcheck source=../lib/session-state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib/session-state.sh" 2>/dev/null \
  || source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/session-state.sh" 2>/dev/null \
  || true
declare -f session_state_dir >/dev/null 2>&1 \
  || session_state_dir() { printf '%s' "${TMPDIR:-/tmp}/shiploop-$1"; }
_sstate="$(session_state_dir "$session_id")"
mkdir -p "$_sstate" 2>/dev/null || true
marker="$_sstate/router-posture"
[ -e "$marker" ] && exit 0
: > "$marker" 2>/dev/null || true

# --- default clause: the unconditional wording, used whenever the proposal lookup
#     below can't run or finds nothing conclusive ---
ticket_clause='Ticket work the operator asked for (they name tickets or say go; a `## #N` block existing is not an ask) → a WORKER, one per ticket:'

# --- best-effort proposal lookup: extract the prompt via python3 (handles embedded
#     quotes and newlines the sed `get()` helper above can't -- same reason
#     router-posture-guard.sh parses its own payload with python3), find a ticket
#     number that ISN'T a "PR #NNN" reference (a PR number is never a ticket
#     reference), and check govern::ticket_proposal for it via the shared CLI wrapper. ---
if command -v python3 >/dev/null 2>&1; then
  prompt="$(printf '%s' "$payload" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
print(d.get("prompt") or "")
' 2>/dev/null)"
  if [ -n "$prompt" ]; then
    prompt_lc="$(printf '%s' "$prompt" | tr '[:upper:]' '[:lower:]')"
    pr_ref_re='(^|[^[:alnum:]])(pr|pull[[:space:]]+request)[[:space:]]*#[0-9]+'
    prompt_lc_noPR="$(printf '%s' "$prompt_lc" | sed -E "s/$pr_ref_re/ /g")"
    tnum="$(printf '%s' "$prompt_lc_noPR" | grep -oE '#[0-9]+' 2>/dev/null | sed -n '1p' | tr -d '#' || true)"
    if [ -n "$tnum" ]; then
      # Dual-layout resolve (same as ticket-sweep-reminder.sh beside this file):
      # scaffolded workspace has hooks at <root>/scripts/, govern at
      # <root>/scripts/govern/; the hub template repo has hooks at templates/hooks/,
      # govern at templates/govern/ (one level up, not under scripts/).
      SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
      prop_sh="$SELF_ROOT/scripts/govern/ticket-proposal.sh"
      [ -f "$prop_sh" ] || prop_sh="$SELF_ROOT/govern/ticket-proposal.sh"
      source "$SELF_ROOT/scripts/lib/workspace.sh" 2>/dev/null \
        || source "$SELF_ROOT/lib/workspace.sh" 2>/dev/null || true
      # Queue root: the GOVERN_WS_ROOT test seam wins when exported (mk_ws_stub always sets
      # it), so a test stub resolves its own queue instead of an inherited META_ROOT -- the
      # same pin lib/common.sh applies. Production sets no GOVERN_WS_ROOT and lands on META_ROOT.
      tickets_root="${GOVERN_WS_ROOT:-${META_ROOT:-}}"
      tickets_file="$tickets_root/queue/tickets.md"
      if [ -f "$prop_sh" ] && [ -n "$tickets_root" ] && [ -f "$tickets_file" ]; then
        prop_out="$(bash "$prop_sh" "$tnum" "$tickets_file" 2>/dev/null || true)"
        if [ -z "$prop_out" ]; then
          ticket_clause="Ticket work the operator asked for, #${tnum} has no \`**Proposed solution:**\` yet → write one first; with one → a WORKER, one per ticket:"
        fi
      fi
    fi
  fi
fi

# --- model labels: the banner names what each shipped read-only type runs on. With no profile
#     these are the agent definitions' Claude aliases; under SHIPLOOP_MODEL_PROFILE they are the
#     profile's own models, each capped at the session's model, plus where every other type runs
#     and how to pick a model by name. ---
lookup_label='haiku'; investigator_label='sonnet'; model_clause=''
if [ -n "${SHIPLOOP_MODEL_PROFILE:-}" ]; then
  _root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  _common="$_root/scripts/govern/lib/common.sh"
  [ -f "$_common" ] || _common="$_root/govern/lib/common.sh"
  _models="$( (
    export GOVERN_WS_ROOT="$_root"
    # shellcheck source=/dev/null
    source "$_common" 2>/dev/null || exit 0
    set +e
    govern::model_profile_size_models
  ) 2>/dev/null )"
  if [ -n "$_models" ]; then
    lookup_label="${_models%% *}, capped at your model"
    investigator_label="${_models##* }, capped at your model"
    model_clause=' Any other agent type runs on your own model, and a `Model: <id>` first prompt line picks any family model, up or down.'
  fi
fi

banner_template='[ROUTER POSTURE] Route by SHAPE before acting. __TICKET_CLAUSE__ `npm run govern:pre-dispatch -- <N>[,<N>...] [<N>[,<N>...] ...]` (comma = one worker, space = parallel), obey its verdict, then `npm run govern:dispatch-packet -- <N>[,<N>...]` per surviving batch and dispatch `Agent(subagent_type: "worker")` with the prompt it prints, steering it as needed; else adjacently, own worktree each. The worker ENDS at PR-open plus a structured report; landing it is `npm run govern:resolve -- <N>` fed that report, which awaits CI, merges under GOVERN_AUTONOMY=auto, and edits the queue file; the queue block is deleted only by that command (after the merge under auto, at once with the PR left open under pr-only or observe). A worker that fails reports it, honest `status` plus `escalation`, rather than retrying; you own the one retry. Heavy but NOT ticket-shaped (multi-file investigation, codebase sweep, diagnosis, build/test, multi-file change) → delegate to a subagent (run_in_background if long) and relay ONLY its verdict; don'"'"'t Read big files or run verbose builds here. Size subagents per CLAUDE.md'"'"'s delegation rule, reaching for the shipped `lookup` (single-fact, __LOOKUP__) or `investigator` (multi-file diagnosis, __INVESTIGATOR__) agent types when they fit.__MODEL_CLAUSE__ Multi-stage dependent steps → drive with a `Workflow` (final object only). Trivial (single answer/edit/command/known lookup) → inline. Wrap test/build commands as `npm run vf -- <cmd>` so a passing run stays silent.'

# Plain parameter substitution, NOT eval/sed -- $ticket_clause's own backticks and
# `$` stay literal text, never re-parsed as command/variable substitution.
banner="${banner_template/__TICKET_CLAUSE__/$ticket_clause}"
banner="${banner/__LOOKUP__/$lookup_label}"
banner="${banner/__INVESTIGATOR__/$investigator_label}"
banner="${banner/__MODEL_CLAUSE__/$model_clause}"
printf '%s\n' "$banner"
exit 0
