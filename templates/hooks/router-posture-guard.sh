#!/usr/bin/env bash
# PreToolUse(Read|Bash|Agent) hook: catch a ROUTER-POSTURE violation at the
# MOMENT it happens: the driver session itself about to do a large inline Read
# or a verbose build / `npm run dev` instead of delegating it, or about to spend
# a full-fat subagent on work that belongs to a worker.
#
# Why this exists (companion to router-posture-reminder.sh):
#   router-posture-reminder.sh primes the delegate-heavy-work posture ONCE per
#   session (UserPromptSubmit) and then stays quiet, so an *in-turn* violation
#   isn't caught when it occurs. Per-turn cost is proportional to THIS session's
#   context size, which is re-sent in full every turn, so a driver that reads a
#   1000+ line file inline or runs a verbose build bloats the window and re-pays
#   for it on every later turn. This hook fires a pointed, low-noise warn at the
#   exact tool call so the driver can redirect the work to a sub-agent.
#
# Design constraints, shared with the once-per-session reminder this hook extends:
#   • The Read/Bash heavy-inline-work advisory above NEVER blocks; it only
#     advises via additionalContext. Five deliberate exceptions elsewhere in
#     this file return permissionDecision "deny": the verify-filter lever (a
#     Bash call, only when it can't safely rewrite instead), the ticket-route
#     guard (an Agent call, and only once a referenced ticket number is
#     confirmed to exist), the proposed-solution gate and the dispatch preparer
#     (Agent calls, worker dispatches only; the preparer denies only a pre-dispatch skip/refuse), and the worker-spawns-worker guard (an Agent call
#     whose CALLER is itself a worker). Either way the script always exits 0.
#   • Low-noise / no per-turn token cost: a small per-session warn CAP (not a
#     per-turn re-inject). After the cap is hit the hook goes silent.
#   • DRIVER only: skip when the call originates from a sub-agent (its
#     transcript_path lives under a .../subagents/ dir) or a governor worker
#     (GOVERN_RUN set): those throwaway sub-sessions are the delegation *target*,
#     so nudging them to "delegate" is noise.
#
# Second advisory (same file, same cap, same driver-only guard): a test/build
# runner (npm test, npm run build/test/check, pytest, go test, cargo test,
# vitest, jest, tsc) invoked WITHOUT verify-filter.sh / `npm run vf` wrapping it
# bypasses the output filtering verify-filter exists for (see templates/govern/
# verify-filter.sh): a passing run's output still lands in the transcript and
# is re-sent every later turn. Kill switch: GOVERN_VF_NUDGE=0.
#
# The same lever REWRITES a matching unwrapped command instead of denying it, but only when BOTH
# hold: the session's own `permission_mode` is `bypassPermissions`, and the command is SIMPLE (no
# `;`, `&&`, `||`, `|`, newline, backtick, or `$(`). `permissionDecision: "allow"` skips whatever
# prompt or allow/deny rule the current mode would otherwise apply, so returning it outside
# `bypassPermissions` would auto-approve a command the operator never saw and no rule ever cleared;
# `bypassPermissions` already skips every prompt, so allow+rewrite changes nothing about what gets
# approved there, only how (no retry turn). A compound command is excluded because the rewrite
# splices the original text after `bash <verify-filter.sh> --`, and the OUTER shell -- not
# verify-filter.sh -- re-parses any `;`/`&&`/`||`/`|` in it: `cd x && npm test` would run `cd x`
# wrapped and `npm test` bare, unfiltered and in the wrong place. `updatedInput` carries every
# field of the original tool_input, not just `command`, so `timeout`/`run_in_background`/
# `description` survive the rewrite. Either condition failing takes the deny path below instead,
# same wrap-it-yourself message, without naming its own kill switch (an agent that cannot set an
# env var for itself has no use for the name). scripts/govern/verify-filter.sh must also be
# present at the resolved workspace root -- same dual-layout resolve the proposed-solution gate
# below uses -- or neither the rewrite nor the deny fires, falling through to the advisory instead,
# so a partially scaffolded or hand-built workspace can never be bricked by this. Kill switch:
# GOVERN_VF_DENY=0 skips this whole lever (both the rewrite and the deny), independent of
# GOVERN_VF_NUDGE so either can be turned off without losing the other.
#
# THIRD behavior, one of three BLOCKING behaviors in this file: the ticket-route guard.
# Vocabulary (one noun, one meaning): a **worker** is the trim, single-ticket
# session. The session dispatches one as `Agent(subagent_type: "worker")` and
# steers it. Any Agent-tool child that is NOT subagent_type "worker" is a
# **subagent** (the platform's own term). "Ticket-shaped" needs TWO signals, not
# one keyword: a real ticket REFERENCE (the word "ticket" on its own, or a bare
# `#<N>`) AND DISPATCH intent (a verb meaning "go make this ticket done") --
# OR an item-shaped `name`/`description` (`t1004`, `ticket-955`, `w973`,
# `t920-fix`), which carries both signals on its own even when the prompt body
# never says "ticket" or a dispatch verb (measured across 95 sessions,
# item-named children outnumbered `worker`-typed ones roughly 4 to 1, and the
# prompt-only scan saw none of them).
#
# A write marker under a NEGATION ("do not open a PR", "never commit",
# "without editing") is the prompt FORBIDDING that action, not evidence it
# will happen. The first cut of this fix only special-cased "do not
# (edit|commit)", then hit the identical defect again on "do not open a PR" /
# "not create a worktree", proving enumerate-the-pairs doesn't scale. The
# negation check is generic instead: ANY write marker preceded (within a
# short filler window) by a negator -- do/does/did not, will not, won't,
# cannot, can't, never, without -- is stripped before the write check ever
# sees it.
#
# A prompt that only QUOTES or DESCRIBES ticket text (drafting queue-entry
# prose for a *different* ticket, reviewing a draft ticket body) is not a
# prompt that DISPATCHES one, even though the quoted text is full of ticket
# references and section headers ("Fix:") that read as dispatch verbs out of
# context. Authoring gets its own two-signal exemption,
# same shape as ticket-shaped itself: an authoring verb (draft/author) PLUS a
# content-artifact noun (prose, write-up, queue entr(y|ies), scratchpad) --
# either alone is too weak ("draft" also reads "draft a fix", which IS
# dispatch) but the pair together isn't real dispatch language.
#
# A read-only OR authoring framing with no SURVIVING (non-negated) write
# marker overrides both ticket-shaped signals. A blind `/ticket/i` scan
# denied prompts that merely NAMED a ticket artifact (`queue/tickets.md`,
# `ticket-<N>`, `GOVERN_MAX_TICKETS`) or audited ticket vocabulary. An
# `Agent` call that IS ticket-shaped WITHOUT subagent_type "worker" is a
# full-fat subagent doing a worker's job: it inherits the driver's posture,
# skips the worker doctrine, and costs multiples of a worker for the same
# ticket. DENY is reserved for what the guard can actually VERIFY: a resolved
# `#N` whose `## #N` block genuinely exists in queue/tickets.md, alongside the
# surviving (non-exempt) write/dispatch marker above. A ticket-shaped or
# item-shaped call that fails that fact check (no resolvable number, or a
# number with no matching block -- a bare "ticket" word, a stale reference, a
# typo) is not something this guard can confirm is real dispatch, so it gets
# an ADVISORY line instead of a block: guessing a NUMBER'S EXISTENCE from
# prose is exactly the kind of judgment call this file otherwise leaves to the
# advisor. When it does deny, the reason is written out to paste, plus the
# govern alternative. Kill switch: GOVERN_TICKET_ROUTE_GUARD=0 (default ON,
# same polarity as GOVERN_VF_NUDGE above; it silences the advisory path too).
# It never fires inside a worker: the
# .../subagents/ exemption below is what actually identifies one. The GOVERN_RUN exemption below
# also happens to exempt it, but for an unrelated reason -- GOVERN_RUN=1 marks any governor-spawned
# headless session (today: the sync-porter, not a worker), not a worker-dispatch signal. Workers
# also hold the Agent tool for their own sub-delegation, and this never fires on a call that
# already carries subagent_type "worker".
#
# FOURTH behavior: a `lookup` or `investigator` Agent call is a read-only
# DATA-COLLECTION child, never routed here even when the prompt is ticket-shaped. It
# exits clean exactly where subagent_type "worker" already does, because it is
# provable rather than heuristic: both types ship with tools: Read, Grep, Glob, Bash
# and nothing that writes, so an advisor gathering what it needs to WRITE a proposed
# solution cannot be mistaken for a subagent doing the ticket's actual work. Without
# this exemption, the proposal gate and this guard's deny path would deadlock the
# advisor investigating its own ticket -- a read-only false positive by a second
# route. These children also do NOT count against the fan-out cap below (that cap
# targets unbounded WORKER spawning, not the advisor's own thinking).
#
# FIFTH behavior, the worker fan-out cap: nothing previously counted a genuine
# `subagent_type: "worker"` dispatch, so a session could spawn an unbounded number of
# them in one turn with zero friction (the "way too many workers" symptom). Reuses the exact per-session-counter-file MECHANISM the Read/Bash
# advisories below already use, keyed the same way (sanitised session_id), but with
# its OWN file and its OWN kill switch -- a worker dispatch is a materially
# different event from an inline-Read/verbose-build advisory and the two must not
# share a budget or a cap. Advisory only, exactly like those: it never blocks a
# dispatch, only flags one past MAX_WORKERS_PER_SESSION for the driver to notice,
# unlike the deny paths elsewhere in this file. Kill switch:
# GOVERN_WORKER_FANOUT_NUDGE=0.
#
# SIXTH behavior (the file's fourth BLOCKING path): a worker-spawns-worker deny. The hook payload
# carries the CALLING session's own `agent_type`, so an `Agent` call whose subagent_type is
# "worker" AND whose caller is itself agent_type "worker" is denied outright: a
# worker sub-delegating to a `lookup`/`investigator` is its own reconnaissance (never touched by
# this), but a worker spawning ANOTHER worker has no fan-out cap and no proposal-gate coverage of
# its own -- unbounded nesting by a different route than the fifth behavior's cap. This is the ONE
# check in the file that fires even for a worker caller: every OTHER lever below treats a worker's
# own tool calls (GOVERN_RUN=1 autonomous, or a transcript under .../subagents/ interactively) as
# the delegation TARGET and stays silent for it, which is exactly wrong here. Shares
# GOVERN_TICKET_ROUTE_GUARD (the same Agent-routing lever, gated on the caller instead of the
# prompt) rather than adding a fourth kill switch to remember.
#
# Output contract: a PreToolUse hook that prints
#   {"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"..."}}
# on stdout (exit 0) injects that text into the model's context WITHOUT blocking
# the tool (no permissionDecision => normal permission flow is untouched).
set -uo pipefail

# What a subagent's size is called in the advice below. With no profile it is the Claude aliases the
# agent definitions carry; under SHIPLOOP_MODEL_PROFILE it is the profile's own models for the two
# shipped read-only types, each capped at the session's model, plus where every other type runs and
# how a model is picked by name. Called only where a text that names the table is about to print,
# never on a pass-through call.
size_table='haiku/sonnet'
size_note=''
size_delegation='haiku=mechanical, sonnet=search/edits, inherit=judgment-heavy'
resolve_size_text() {
  [ -n "${SHIPLOOP_MODEL_PROFILE:-}" ] || return 0
  local root common models lk inv
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  common="$root/scripts/govern/lib/common.sh"
  [ -f "$common" ] || common="$root/govern/lib/common.sh"
  models="$( (
    export GOVERN_WS_ROOT="$root"
    # shellcheck source=/dev/null
    source "$common" 2>/dev/null || exit 0
    set +e
    govern::model_profile_size_models
  ) 2>/dev/null )"
  [ -n "$models" ] || return 0
  lk="${models%% *}"; inv="${models##* }"
  size_table="lookup=$lk / investigator=$inv"
  size_note=' (each capped at your model; any other agent type runs on your own model, and a `Model: <id>` first prompt line picks any family model, up or down)'
  size_delegation="lookup=$lk mechanical, investigator=$inv search/edits, each capped at your model; any other type runs on your own model, and a \`Model: <id>\` first prompt line picks any family model, up or down"
  return 0
}

# --- tuning knobs -----------------------------------------------------------
READ_LINE_THRESHOLD=1000   # a Read spanning >= this many lines counts as "large"
MAX_WARNS_PER_SESSION=3    # after this many warns in a session, stay quiet
# The fan-out cap: a starting point, not a derived constant. Chosen high enough that a
# legitimate multi-ticket dispatch (several tickets, dispatched adjacently, per the
# operator doctrine) doesn't nag on every dispatch, low enough that the measured "way too many
# workers" symptom (every ticket-shaped signal steered independently, with zero
# session-wide count) gets flagged before it compounds.
MAX_WORKERS_PER_SESSION=5

# --- read the PreToolUse stdin payload --------------------------------------
# Read unconditionally, BEFORE the "delegation target" exits below: the worker-spawns-worker
# check (header SIXTH behavior) must still fire for a worker caller, and there is no way to know
# whether a call is that case without parsing it first.
payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0   # parser needed; degrade silently

# Per-session state dirs (lib/session-state.sh): every counter below lives inside
# "$TMPDIR/shiploop-<safe_session_id>/", which the SessionEnd hook removes whole.
# shellcheck source=../lib/session-state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib/session-state.sh" 2>/dev/null \
  || source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/session-state.sh" 2>/dev/null \
  || true
declare -f session_state_dir >/dev/null 2>&1 \
  || session_state_dir() { printf '%s' "${TMPDIR:-/tmp}/shiploop-$1"; }

# Parse the fields we need with one python3 pass (robust vs. nested tool_input).
# Emits ONE FIELD PER LINE (newlines within values flattened to spaces) so empty
# fields survive and we can read them portably (macOS system bash is 3.2, no
# `mapfile`; a tab-delimited `read` would also collapse the empty middle fields).
{
  IFS= read -r tool_name
  IFS= read -r transcript_path
  IFS= read -r session_id
  IFS= read -r file_path
  IFS= read -r limit
  IFS= read -r command
  IFS= read -r subagent_type
  IFS= read -r agent_prompt
  IFS= read -r agent_desc
  IFS= read -r agent_name
  IFS= read -r agent_type
  IFS= read -r permission_mode
  IFS= read -r agent_model
} < <(printf '%s' "$payload" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = d.get("tool_input") or {}
def g(k):
    v = ti.get(k)
    return "" if v is None else str(v)
fields = [
    d.get("tool_name") or "",
    d.get("transcript_path") or "",
    d.get("session_id") or "",
    g("file_path"),
    g("limit"),
    g("command"),
    g("subagent_type"),
    g("prompt"),
    g("description"),
    g("name"),
    d.get("agent_type") or "",
    d.get("permission_mode") or "",
    g("model"),
]
for f in fields:
    print(f.replace("\t", " ").replace("\n", " "))
' 2>/dev/null)
tool_name="${tool_name:-}"; transcript_path="${transcript_path:-}"
session_id="${session_id:-}"; file_path="${file_path:-}"
limit="${limit:-}"; command="${command:-}"
subagent_type="${subagent_type:-}"; agent_prompt="${agent_prompt:-}"
agent_desc="${agent_desc:-}"
agent_name="${agent_name:-}"
agent_type="${agent_type:-}"
permission_mode="${permission_mode:-}"
agent_model="${agent_model:-}"
[ -n "$tool_name" ] || exit 0

# The advisor may open a spawn prompt with a `Model: <id>` line naming a family model (the
# model-router mod reads it). The fields above arrive with newlines flattened to spaces, so the line
# is split off here once: every reader below sees the ticket contract ("Resolve #12.") at the start
# of the prompt, and the preparer reads the named model from dp_prompt_model.
dp_prompt_model=""
if [[ "$agent_prompt" =~ ^[[:space:]]*Model:[[:space:]]*([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
  dp_prompt_model="${BASH_REMATCH[1]}"
  agent_prompt="${BASH_REMATCH[2]}"
fi

# A worker is any of the worker types: `worker` for a first attempt, `worker-retry` for the one
# retry on the family's top model. Same doctrine, same body, two names, so every "is this a
# worker" question below asks this and never the one literal.
is_worker_type() { case "$1" in worker|worker-retry) return 0 ;; *) return 1 ;; esac; }

# --- worker-spawns-worker: fires even for a worker caller (see header SIXTH behavior) -------
if [ "$tool_name" = "Agent" ] && is_worker_type "$subagent_type" && is_worker_type "$agent_type" \
   && [ "${GOVERN_TICKET_ROUTE_GUARD:-1}" != "0" ]; then
  python3 -c '
import json
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "you are the worker; spawn a lookup or investigator for your own reconnaissance, never another worker. A nested worker dispatch has no fan-out cap and no proposal-gate coverage of its own. Set GOVERN_TICKET_ROUTE_GUARD=0 to turn this off for the session.",
  }
}))
' 2>/dev/null || true
  exit 0
fi

# --- never nag the delegation target (sub-agent / governor worker) ----------
[ -n "${GOVERN_RUN:-}" ] && exit 0

# --- skip sub-agent calls (their transcript lives under .../subagents/) ------
case "$transcript_path" in
  */subagents/*) exit 0 ;;
esac

# --- ticket-route guard: ticket-shaped Agent work belongs to a worker --------
# One of three BLOCKING paths in this file (see the header). A worker is already exempt above via the
# .../subagents/ transcript-path check, which is what actually identifies one. GOVERN_RUN=1 marks
# a governor-spawned headless session (today: the sync-porter, not a worker) and is exempted above
# for that unrelated reason. Either way, a worker sub-delegating with the Agent tool is never
# touched by this.
if [ "$tool_name" = "Agent" ]; then
  [ "${GOVERN_TICKET_ROUTE_GUARD:-1}" = "0" ] && exit 0
  # Already the worker agent type, or a read-only data-collection child: nothing
  # to route. `lookup`/`investigator`/`investigator-retry` are read-only BY THEIR OWN `tools:` line (Read,
  # Grep, Glob, Bash -- no Write/Edit/Agent), so this is provable from the type alone,
  # never a prompt-shape heuristic, and neither counts against the fan-out cap below.
  # The built-in list is provably read-only; GOVERN_HARNESS_AGENT_TYPES (checked once workspace.sh is
  # sourced below) adds saved subagent types the workspace defines itself and vouches for.
  case "$subagent_type" in
    lookup|investigator|investigator-retry) exit 0 ;;
  esac

  # ── shared probe + ticket-number resolution ────────────────────────────────
  # Hoisted above the worker branch because BOTH the proposal gate (worker dispatch, below) and
  # the ticket-route deny path (further down) need the same ticket number off the same text. One
  # probe, one lowering, one PR-ref strip, one resolver: a second copy is how the two paths would
  # disagree about which ticket a call is for.
  probe="$agent_prompt $agent_desc"
  # A bare `#NNN` marked in prose as a PULL REQUEST ("PR #166", "pull request #166") is a PR
  # reference, not a ticket reference: a changelog-style sentence otherwise reads as
  # ticket-shaped dispatch. Stripped from a lowercased copy before any number is read out of it.
  pr_ref_re='(^|[^[:alnum:]])(pr|pull[[:space:]]+request)[[:space:]]*#[0-9]+'
  probe_lc="$(tr '[:upper:]' '[:lower:]' <<< "$probe")"
  probe_lc_noPR="$(sed -E "s/$pr_ref_re/ /g" <<< "$probe_lc")"
  # Item-shaped NAME/DESCRIPTION: a short slug that carries its own ticket reference + dispatch
  # intent, so a custom-named child that skips ticket vocabulary in its PROMPT (t1004, ticket-955,
  # w973, t920-fix) is still recognised. Anchored to the WHOLE field, never a substring, so
  # a prose description ("Fix ticket 930 ready_at") is untouched here -- it already matches the
  # ticket-reference + dispatch_re checks below. `{2,}` floors t/w names at two digits: a
  # single-digit `t1`/`t2` used as an ad-hoc step label ("task 1", "task 2") is not a ticket number.
  item_shape_re='^(t[0-9]{2,}|w[0-9]{2,}|ticket-?[0-9]+)(-[a-zA-Z0-9-]+)?$'
  # The dispatch-packet contract clause, verbatim at the START of the prompt: "Resolve #12, #14."
  # (or a single "Resolve #12."). Anchored to `^` so a prompt that merely MENTIONS "resolve #12"
  # mid-sentence doesn't widen this -- that shape is still read by the single-number path below.
  contract_re='^[Rr]esolve #[0-9]+(, #[0-9]+)*\.'
  resolve_tnum() { # -> ticket number(s) this Agent call is about, one per line, "" if none
    local t contract
    contract="$(grep -oE "$contract_re" <<< "$probe" 2>/dev/null | sed -n '1p' || true)"
    if [ -n "$contract" ]; then
      grep -oE '#[0-9]+' <<< "$contract" | tr -d '#'
      return
    fi
    t="$(grep -oE '#[0-9]+' <<< "$probe_lc_noPR" 2>/dev/null | sed -n '1p' | tr -d '#' || true)"
    if [ -z "$t" ]; then
      t="$(grep -oEi '^(t|w|ticket-?)[0-9]+' <<< "$agent_name"$'\n'"$agent_desc" 2>/dev/null \
             | grep -oE '[0-9]+' | sed -n '1p' || true)"
    fi
    printf '%s' "$t"
  }
  # Dual-layout resolve, same probe order router-posture-reminder.sh uses beside this file: a
  # scaffolded workspace has govern at <root>/scripts/govern/, the hub template tree has it at
  # templates/govern/ (one level up, not under scripts/). Shared by the PROPOSAL GATE below and
  # the ticket-route deny path further down -- one resolve, so the two can never disagree about
  # where queue/tickets.md lives.
  SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  prop_sh="$SELF_ROOT/scripts/govern/ticket-proposal.sh"
  [ -f "$prop_sh" ] || prop_sh="$SELF_ROOT/govern/ticket-proposal.sh"
  source "$SELF_ROOT/scripts/lib/workspace.sh" 2>/dev/null \
    || source "$SELF_ROOT/lib/workspace.sh" 2>/dev/null || true
  if [ -n "$subagent_type" ] && [ -n "${GOVERN_HARNESS_AGENT_TYPES:-}" ]; then
    case ",${GOVERN_HARNESS_AGENT_TYPES// /}," in
      *",$subagent_type,"*) exit 0 ;;
    esac
  fi
  # Queue root: the GOVERN_WS_ROOT test seam wins when exported (mk_ws_stub always sets
  # it), so a test stub resolves its own queue instead of an inherited META_ROOT -- the
  # same pin lib/common.sh applies. Production sets no GOVERN_WS_ROOT and lands on META_ROOT.
  tickets_root="${GOVERN_WS_ROOT:-${META_ROOT:-}}"
  tickets_file="$tickets_root/queue/tickets.md"
  # ticket_block_exists: the ONE fact the ticket-route deny path below needs that prose can't
  # supply -- is this a REAL ticket, not a stale reference, a typo, or a bare "ticket" mention?
  # Degrades to "no" (never a hard fail) when the file isn't resolvable, same posture as the
  # proposal gate: an unreadable queue must never be the reason something gets denied.
  ticket_block_exists() { # <N> -> rc 0 if "## #<N>" heads a block in tickets_file
    local n="$1"
    [ -n "$n" ] && [ -f "$tickets_file" ] || return 1
    grep -qE "^##[[:space:]]+#${n}([^0-9]|\$)" "$tickets_file" 2>/dev/null
  }
  if is_worker_type "$subagent_type"; then
    # ── SEVENTH behavior: the proposed-solution gate, on THIS lane ──────────────
    # pre-dispatch-check.sh already refuses a dispatch on a ticket with no
    # **Proposed solution:**, off the same GOVERN_PROPOSAL_GATE switch, ON by default. But
    # nothing RUNS that script for an advisor dispatching a worker in-session: it is a command
    # the advisor has to remember, and a gate that only fires when someone remembers it reads
    # as configured while controlling nothing. This is the same gate on the event that actually
    # starts the work, so ONE kill switch governs it, whether or not pre-dispatch-check.sh ran first.
    #
    # The advisor IS the driver, so the DRIVER-only guards at the top of this file (GOVERN_RUN,
    # .../subagents/) are exactly right here: a worker sub-delegating to another worker is
    # already exempt, and only the session that OWNS the proposal is gated on having written it.
    #
    # Resolution is best-effort and degrades to ALLOW (never a hard fail) on any of: no
    # resolvable ticket number in the call, no ticket-proposal.sh on this install, no
    # workspace config, no queue file. An unreadable ticket must never block a dispatch --
    # the gate refuses a ticket it can SEE has no proposal, never one it cannot read.
    #
    # A dispatch-packet contract prompt ("Resolve #12, #14. Read your packet at ... and follow
    # it.") names EVERY ticket the worker is about to touch, so every one of them is gated here,
    # not just the first -- a batch worker with one proposed and one bare ticket must still refuse.
    if [ "${GOVERN_PROPOSAL_GATE:-1}" != "0" ]; then
      gate_tnums="$(resolve_tnum)"
      if [ -n "$gate_tnums" ] && [ -f "$prop_sh" ] && [ -n "$tickets_root" ] && [ -f "$tickets_file" ]; then
        # ticket-proposal.sh is the thin CLI over govern::ticket_proposal -- the ONE
        # implementation that knows what a proposal is (placeholder text reads as absent);
        # this hook never re-parses the ticket file itself.
        gate_missing=""
        while IFS= read -r gtn; do
          [ -n "$gtn" ] || continue
          if [ -z "$(bash "$prop_sh" "$gtn" "$tickets_file" 2>/dev/null || true)" ]; then
            gate_missing="${gate_missing}${gate_missing:+, }#${gtn}"
          fi
        done <<< "$gate_tnums"
        if [ -n "$gate_missing" ]; then
          gate_deny="$(cat <<EOF
[PROPOSAL GATE] Denied: ticket(s) ${gate_missing} have no \`**Proposed solution:**\`, so there is nothing for a worker to implement. You are the advisor: deciding what the change is is YOUR half of the work, and a worker handed a problem statement instead of a solution re-derives it at the wrong tier, or quietly builds something else.

Write the proposal into each ticket block first:

  **Proposed solution:** <what to change, where, and why that shape -- concrete enough that a sonnet worker implements it without re-deciding anything>

Then dispatch again. If the answer genuinely is not knowable yet, that is investigation, not dispatch: send a \`lookup\` or \`investigator\` child to collect what you need, write the proposal from what it returns, and dispatch the worker after. Set GOVERN_PROPOSAL_GATE=0 to turn this gate off for the session (the same switch governs pre-dispatch-check.sh).
EOF
)"
          python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": sys.argv[1],
  }
}))
' "$gate_deny" 2>/dev/null || true
          exit 0
        fi
      fi
    fi
    # ── EIGHTH behavior: the dispatch preparer ──────────────────────────────────────────────────
    # pre-dispatch-check.sh (dependency, failure-streak and drift gates) and dispatch-packet.sh
    # (worktree, packet, model) only run when the advisor remembers to run them, so this hook runs
    # them. If no packet named in the prompt exists, lists every ticket in the call and is fresher
    # than GOVERN_DISPATCH_FRESH_HOURS (default 6), the hook cuts one the way govern:dispatch does:
    # the pre-dispatch gates first, then dispatch-packet.sh. A skip or refuse verdict is the one
    # deny left, and it carries the verdict line. The `model` the call passed (none means the model
    # the spawned type's own definition names, sonnet when it names none) is
    # written into the packet's `Model:` line, never denied. Under an active model profile
    # (SHIPLOOP_MODEL_PROFILE) the call's agent type is written into a `Role:` line instead and a
    # `model` the call passed is not recorded: the model-router mod sets the model from the role
    # at spawn, and a prompt that opens with `Model: <id>` naming one of the family's PICKER models has
# that id written beside Role as a `Model:` line. Every allowed spawn returns the
    # tickets' Proposed solution and Done when blocks plus the packet path as additionalContext, so
    # the advisor sees the ticket at spawn time. Anything the hook cannot prepare (no govern scripts
    # on this install, no ticket number in the call, a packet that fails to write) degrades to a
    # plain allow. GOVERN_DISPATCH_GATE=0 turns it off.
    dp_ctx=""
    if [ "${GOVERN_DISPATCH_GATE:-1}" != "0" ]; then
      dp_nums="$(resolve_tnum | tr '\n' ' ' | sed -E 's/ +$//')"
      dp_csv="$(printf '%s' "$dp_nums" | tr ' ' ',')"
      dp_gdir="$SELF_ROOT/scripts/govern"
      [ -f "$dp_gdir/dispatch-packet.sh" ] || dp_gdir="$SELF_ROOT/govern"
      if [ -n "$dp_csv" ] && [ -f "$dp_gdir/dispatch-packet.sh" ] && [ -f "$dp_gdir/pre-dispatch-check.sh" ]; then
        # No `model` on the call: the spawned type runs the model its own definition names, so the
        # packet records that one (sonnet only when the definition or its model line is absent).
        dp_call_model="$agent_model"
        if [ -z "$dp_call_model" ] && [[ "$subagent_type" =~ ^[A-Za-z0-9_.-]+$ ]] \
           && [ -f "$SELF_ROOT/.claude/agents/$subagent_type.md" ]; then
          dp_call_model="$(awk '/^---[[:space:]]*$/ { if (++fm == 2) exit; next } fm == 1 && /^model:/ { sub(/^model:[[:space:]]*/, ""); print; exit }' "$SELF_ROOT/.claude/agents/$subagent_type.md" 2>/dev/null || true)"
        fi
        dp_call_lc="$(printf '%s' "${dp_call_model:-sonnet}" | tr '[:upper:]' '[:lower:]')"
        case "$dp_call_lc" in
          *haiku*) dp_alias="haiku" ;;
          *opus*) dp_alias="opus" ;;
          *) dp_alias="sonnet" ;;
        esac
        # The profile that decides the worker's model, or "" when none is active (a name that is
        # not a plain name is no profile, the same reading dispatch-packet.sh and the router make).
        dp_profile="${SHIPLOOP_MODEL_PROFILE:-}"
        [[ "$dp_profile" =~ ^[A-Za-z0-9_.-]+$ ]] || dp_profile=""
        dp_role="$subagent_type"
        # The family model the prompt names, as the profile spells it: only a PICKER entry counts, so
        # an alias or a model of another family is never recorded.
        dp_model_entry=""
        if [ -n "$dp_profile" ] && [ -n "$dp_prompt_model" ]; then
          dp_pfile=""
          for dp_pdir in "${GOVERN_MODEL_PROFILE_DIR:-}" "$SELF_ROOT/scripts/lib/model-profiles" "$SELF_ROOT/lib/model-profiles"; do
            [ -n "$dp_pdir" ] && [ -f "$dp_pdir/$dp_profile.conf" ] && { dp_pfile="$dp_pdir/$dp_profile.conf"; break; }
          done
          if [ -n "$dp_pfile" ]; then
            dp_want="$(printf '%s' "${dp_prompt_model%%\[*}" | tr '[:upper:]' '[:lower:]')"
            dp_picker="$(sed -n -E 's/^[[:space:]]*PICKER[[:space:]]*=[[:space:]]*(.*)$/\1/p' "$dp_pfile" | sed -E 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^"(.*)"$/\1/' | sed -n '1p')"
            while IFS= read -r dp_pm; do
              [ -n "$dp_pm" ] || continue
              if [ "$(printf '%s' "${dp_pm%%\[*}" | tr '[:upper:]' '[:lower:]')" = "$dp_want" ]; then dp_model_entry="$dp_pm"; break; fi
            done <<< "$(printf '%s' "$dp_picker" | tr '|' '\n')"
          fi
        fi
        dp_packet="$(printf '%s' "$agent_prompt" | grep -oE '[^[:space:]]*\.dispatch-packet\.md' | sed -n '1p' || true)"
        dp_fresh=0
        if [ -n "$dp_packet" ] && [ -f "$dp_packet" ]; then
          dp_fresh=1
          dp_head="$(sed -n -E 's/^# Dispatch packet for (.*)$/\1/p' "$dp_packet" | sed -n '1p')"
          for dp_n in $dp_nums; do
            case ", ${dp_head}," in *", #${dp_n},"*) ;; *) dp_fresh=0 ;; esac
          done
          dp_created="$(sed -n -E '1s/^<!-- GOVERN:PACKET-CREATED ([0-9]+) -->$/\1/p' "$dp_packet")"
          [ -n "$dp_created" ] || dp_created="$(stat -c %Y "$dp_packet" 2>/dev/null || stat -f %m "$dp_packet" 2>/dev/null || echo 0)"
          dp_hours="${GOVERN_DISPATCH_FRESH_HOURS:-6}"
          case "$dp_hours" in (''|*[!0-9]*) dp_hours=6 ;; esac
          [ $(( $(date +%s) - dp_created )) -gt $(( dp_hours * 3600 )) ] && dp_fresh=0
        fi
        if [ "$dp_fresh" = "1" ]; then
          # A fresh packet is reused as is; only its Model (or, under a profile, Role) line follows
          # the call. A packet cut under the other mode has that line converted, never left stale.
          if [ -n "$dp_profile" ]; then
            if grep -q '^Role: ' "$dp_packet"; then
              dp_tmp="$(sed -E "s/^Role: .*/Role: ${dp_role}/" "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
            elif grep -q '^Model: ' "$dp_packet"; then
              dp_tmp="$(sed -E "s/^Model: .*/Role: ${dp_role}/" "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
            else
              dp_tmp="$(awk -v r="Role: ${dp_role}" '{print} /^Worktree: /&&!d{print r; d=1}' "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
            fi
            # The family model line follows the prompt too: it is rewritten beside Role, or dropped
            # when the prompt names none, and only the packet header is touched.
            dp_tmp="$(awk -v m="${dp_model_entry:+Model: ${dp_model_entry}}" 'BEGIN{h=1} h&&/^## /{h=0} h&&/^Model: /{next} {print} h&&/^Role: /&&m!=""{print m}' "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
          elif grep -q '^Model: ' "$dp_packet"; then
            dp_tmp="$(sed -E "s/^Model: .*/Model: ${dp_alias}/" "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
          elif grep -q '^Role: ' "$dp_packet"; then
            dp_tmp="$(sed -E "s/^Role: .*/Model: ${dp_alias}/" "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
          else
            dp_tmp="$(awk -v m="Model: ${dp_alias}" '{print} /^Worktree: /&&!d{print m; d=1}' "$dp_packet")" && printf '%s\n' "$dp_tmp" > "$dp_packet"
          fi
        else
          dp_verdict="$(bash "$dp_gdir/pre-dispatch-check.sh" "$dp_csv" 2>/dev/null || true)"
          dp_plan="$(printf '%s\n' "$dp_verdict" | grep -E '^plan: ' | tail -n 1 || true)"
          dp_ok=0
          if [ -n "$dp_plan" ]; then
            [ "${dp_plan#plan: }" = "$dp_csv" ] && dp_ok=1
          else
            [ "$dp_verdict" = "proceed" ] && dp_ok=1
          fi
          if [ -n "$dp_verdict" ] && [ "$dp_ok" = "0" ]; then
            python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "[DISPATCH GATE] Denied by the pre-dispatch gates for " + sys.argv[1] + ":\n" + sys.argv[2] + "\nResolve that (merge the dependency, clear the failure streak, port the hub diff) or pick another ticket. Set GOVERN_DISPATCH_GATE=0 to turn this off for the session.",
  }
}))
' "$dp_csv" "$dp_verdict" 2>/dev/null || true
            exit 0
          fi
          if [ -n "$dp_profile" ]; then
            dp_out="$(bash "$dp_gdir/dispatch-packet.sh" "$dp_csv" --role "$dp_role" ${dp_model_entry:+--model "$dp_model_entry"} 2>/dev/null || true)"
          else
            dp_out="$(bash "$dp_gdir/dispatch-packet.sh" "$dp_csv" --model "$dp_alias" 2>/dev/null || true)"
          fi
          dp_packet="$(printf '%s\n' "$dp_out" | sed -n '1p')"
        fi
        if [ -n "$dp_packet" ] && [ -f "$dp_packet" ]; then
          dp_blocks="$(bash "$dp_gdir/dispatch.sh" --print-blocks "$dp_csv" 2>/dev/null || true)"
          dp_on="Model: ${dp_alias}"
          [ -z "$dp_profile" ] || dp_on="Role: ${dp_role}${dp_model_entry:+, Model: ${dp_model_entry}}"
          dp_ctx="[DISPATCH] Worker spawn prepared. Packet: ${dp_packet} (${dp_on}). The tickets as the worker will implement them:
${dp_blocks}"
        fi
      fi
    fi
    # The fan-out cap (see header FIFTH behavior): count this dispatch, and once a
    # session crosses MAX_WORKERS_PER_SESSION, emit ONE advisory per subsequent
    # dispatch -- never a deny; the deny path above is reserved for ticket-shaped
    # work skipping the worker doctrine entirely, not for "too many of them".
    if [ "${GOVERN_WORKER_FANOUT_NUDGE:-1}" != "0" ]; then
      fanout_sid="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9._-' '_')"
      [ -n "$fanout_sid" ] || fanout_sid="nosession"
      fanout_counter="$(session_state_dir "$fanout_sid")/router-posture-worker-fanout"
      mkdir -p "${fanout_counter%/*}" 2>/dev/null || true
      fanout_count=0
      [ -f "$fanout_counter" ] && fanout_count="$(cat "$fanout_counter" 2>/dev/null || echo 0)"
      case "$fanout_count" in (*[!0-9]*) fanout_count=0 ;; esac
      fanout_count=$((fanout_count + 1))
      printf '%s' "$fanout_count" > "$fanout_counter" 2>/dev/null || true
      if [ "$fanout_count" -gt "$MAX_WORKERS_PER_SESSION" ] 2>/dev/null; then
        # Folded into the one additionalContext object below: two JSON objects on stdout would not parse.
        dp_ctx="${dp_ctx:+${dp_ctx}

}[ROUTER POSTURE] This session has now dispatched ${fanout_count} workers. Each is a separate PR needing its own review and merge -- if this is one investigation spawning parallel units rather than ${fanout_count} genuinely independent tickets, prefer an investigator/sweep instead; independent tickets can keep dispatching adjacently, own worktree each. Set GOVERN_WORKER_FANOUT_NUDGE=0 to silence this for the session."
      fi
    fi
    if [ -n "$dp_ctx" ]; then
      python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": sys.argv[1],
  }
}))
' "$dp_ctx" 2>/dev/null || true
    fi
    exit 0
  fi
  # Two signals, never one keyword (see the header). Word boundaries here exclude
  # `/` `.` `-` `_` on purpose: `queue/tickets.md`, `tickets.md`, `ticket-<N>` and
  # `GOVERN_MAX_TICKETS` are IDENTIFIERS being cited, not tickets being dispatched.
  # (The PR-ref strip that feeds the number half of this check is hoisted above, and is
  # the exclusion govern::ticket_deps's marker-line anchoring achieves for a real ticket
  # file: free text has no marker line to anchor TO. The "tickets?" word check is
  # untouched -- a PR description that also says "ticket" is still ticket-shaped on that
  # signal alone.)
  ticket_word_re='(^|[^[:alnum:]_/.#-])tickets?([^[:alnum:]_/.-]|$)'
  ticket_num_re='(^|[^[:alnum:]])#[0-9]+'
  pr_ref_re='(^|[^[:alnum:]])(pr|pull[[:space:]]+request)[[:space:]]*#[0-9]+'
  dispatch_re='(^|[^[:alnum:]])(resolv(e|es|ing)|fix(es|ing)?|implement(s|ing)?|clos(e|es|ing)|land|ship|complet(e|es|ing)|handl(e|es|ing)|solv(e|es|ing)|address(es)?|work (on|the)|working on|works on|pick up|take on|do the|end[- ]to[- ]end)([^[:alnum:]]|$)'

  # NOTE ON PIPE STYLE BELOW: every check here feeds a possibly-large $probe (the
  # full agent prompt) into a consumer via a herestring (`<<<`), never a live
  # `printf '%s' "$var" | grep -q ...` pipe -- a `-q`/`head`-style consumer that
  # stops reading early closes its end while the producer is still writing, and a
  # producer that gets SIGPIPE on a long-enough probe is a silent, hard-to-repro
  # failure. A herestring hands the shell a real fd (backed by a temp file), so
  # there is no live writer to kill.
  ticket_shaped=0
  if { grep -Eq "$ticket_word_re" <<< "$probe_lc" || grep -Eq "$ticket_num_re" <<< "$probe_lc_noPR"; } \
     && grep -Eqi "$dispatch_re" <<< "$probe"; then
    ticket_shaped=1
  fi
  item_shaped=0
  if grep -Eqi "$item_shape_re" <<< "$agent_name" || grep -Eqi "$item_shape_re" <<< "$agent_desc"; then
    item_shaped=1
  fi

  if [ "$ticket_shaped" = 1 ] || [ "$item_shaped" = 1 ]; then
    readonly_re='(^|[^[:alnum:]])(audit(s|ing)?|review(s|ing)?|investigat(e|es|ing|ion)|analy[sz]|diagnos|read[- ]only|report back|explain|survey|inventor(y|ies)|summari[sz]|terminology|wording)'
    write_verbs_re='(open (a|the) pr|commit|worktree|branch|patch|edit|rewrite|apply the fix|merge)'
    write_re="(^|[^[:alnum:]])$write_verbs_re"

    # AUTHORING is its own two-signal exemption, same shape as ticket-shaped itself:
    # drafting queue-entry PROSE quotes ticket vocabulary and "Fix:"-shaped section
    # headers without dispatching anything. Neither signal alone is
    # safe on its own -- "draft" also reads "draft a fix" (real dispatch), and
    # "prose"/"entries" show up in unrelated writing -- so both must be present.
    authoring_verb_re='(^|[^[:alnum:]])(draft(s|ing)?|author(s|ing)?)([^[:alnum:]]|$)'
    authoring_noun_re='(prose|scratchpad|write[- ]?up|entr(y|ies))'
    authoring=0
    if grep -Eqi "$authoring_verb_re" <<< "$probe" && grep -Eqi "$authoring_noun_re" <<< "$probe"; then
      authoring=1
    fi

    # A write marker under a NEGATION is the prompt FORBIDDING that action, not
    # evidence it will happen -- generic over every write_re marker rather than a
    # hand-picked "do not edit/commit" pair (the same defect hit twice: a
    # prohibition worded "do not open a PR" / "not create a worktree" slipped past a
    # fix scoped only to edit/commit). Strip a write_re marker preceded, within a
    # short filler window, by a negator: do/does/did not, will not, won't, cannot,
    # can't, never, without. Lowercase first (BSD sed has no case-insensitive flag);
    # this is boolean-only scratch text, never shown to the user. (probe_lc was
    # already lowered above, for the PR-ref strip -- reused here, not recomputed.)
    #
    # One negator governs a whole LIST in English -- "do not edit,
    # commit, or create anything" negates BOTH edit and commit -- but the first cut of
    # this pattern only consumed ONE write verb per trigger, so "commit" survived
    # un-negated and re-triggered write_re just past the very prohibition disclaiming
    # it (reproduced twice in-session, including auditing this guard itself). The
    # repeated group below consumes an arbitrary-length comma/word-separated RUN of
    # write verbs after a single negator, not just the first one.
    neg_trigger_re='(do|does|did)[[:space:]]+not|will[[:space:]]+not|won.?t|cannot|can.?t|never|without'
    neg_filler_re='([a-z]+[[:space:]]+){0,3}'
    neg_write_re="(^|[^[:alnum:]])($neg_trigger_re)([[:space:]]+${neg_filler_re}${write_verbs_re})([,]?[[:space:]]+${neg_filler_re}${write_verbs_re})*"
    probe_write_lc="$(sed -E "s/$neg_write_re/ /g" <<< "$probe_lc")"

    exempt=0
    if { grep -Eqi "$readonly_re" <<< "$probe" || [ "$authoring" = 1 ]; } \
       && ! grep -Eq "$write_re" <<< "$probe_write_lc"; then
      exempt=1
    fi
  else
    exempt=1  # neither signal fired; nothing to exempt FROM
  fi

  emit_deny_json() { # <text> -> deny JSON on stdout, "" when the python spawn failed
    python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": sys.argv[1],
  }
}))
' "$1" 2>/dev/null || true
  }
  if { [ "$ticket_shaped" = 1 ] || [ "$item_shaped" = 1 ]; } && [ "$exempt" != 1 ]; then
    tnum="$(resolve_tnum | sed -n '1p')"
    route_confirmed=0
    if [ -n "$tnum" ] && ticket_block_exists "$tnum"; then
      route_confirmed=1
    else
      # A transient fork/exec failure under load can null the resolution greps (each one
      # is 2>/dev/null-swallowed), which would land a REAL ticket dispatch in the advisory
      # branch below. Retry the resolution ONCE before the documented degrade-to-advisory
      # applies: a persistent failure still degrades exactly as designed.
      tnum="$(resolve_tnum | sed -n '1p')"
      if [ -n "$tnum" ] && ticket_block_exists "$tnum"; then
        route_confirmed=1
      fi
    fi
    if [ "$route_confirmed" = 1 ]; then
      resolve_size_text
      deny="$(cat <<EOF
[ROUTER POSTURE] Denied: this is ticket-shaped work, and ticket-shaped work goes to a WORKER, never to a stock subagent. A worker is the trim, ticket/group session: sonnet floor, trimmed tools, its own workspace worktree, ending at PR-open plus a structured report. A stock subagent doing the same ticket carries the driver's posture and none of the worker doctrine, and costs multiples of a worker for the same result.

Paste this instead, one ticket or group:

  npm run govern:pre-dispatch -- ${tnum}       # verdict: proceed / skip / refuse
  npm run govern:dispatch-packet -- ${tnum}    # creates the worktree + .dispatch-packet.md, prints the prompt below

  Agent(
    subagent_type: "worker",
    description: "ticket #${tnum}",
    prompt: "Resolve #${tnum}. Read your packet at <worktree path>/.dispatch-packet.md first and follow it."
  )

A worker STOPS at PR-open plus the report. Landing it is the same last step: pipe that report into \`npm run govern:resolve -- ${tnum}\`, which awaits CI, merges, and edits the queue file. Never delete the queue block before merge. A worker that fails reports it, honest \`status\` plus \`escalation\`, rather than retrying; you own the one retry.

Not ticket work after all (an investigation, a sweep, a diagnosis feeding an answer, or drafting/authoring prose about a ticket rather than resolving one)? Say so in the prompt -- a read-only framing ("audit", "investigate", "explain", "report back") or an authoring framing ("draft"/"author" plus what you're producing: "prose", "write-up", "entries") with no SURVIVING write marker is already exempt; a write verb inside a prohibition ("do not open a PR", "never commit") does not count against you. Otherwise drop the dispatch verb, the ticket reference, and any item-shaped name/description (t<N>, ticket-<N>, w<N>), and size the subagent per the ${size_table} table${size_note}, or set GOVERN_TICKET_ROUTE_GUARD=0 to turn this guard off for the session.
EOF
)"
      deny_json="$(emit_deny_json "$deny")"
      [ -n "$deny_json" ] || deny_json="$(emit_deny_json "$deny")"
      if [ -n "$deny_json" ]; then
        printf '%s\n' "$deny_json"
      else
        # The python emit failed twice: a transient fork/exec failure of the spawn, not a
        # judgment the guard made. A deny path never exits silently -- empty output would
        # let the ticket-shaped dispatch straight through -- so fall back to a compact
        # fail-closed deny built without python, with the spawn error on stderr.
        echo "router-posture-guard: ticket-route deny emit failed twice (python spawn); failing closed" >&2
        printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"[ROUTER POSTURE] Denied: ticket-shaped dispatch goes to a WORKER, never a stock subagent. Paste: npm run govern:dispatch-packet -- %s (ticket #%s). The deny emit itself failed twice, so this is the compact fail-closed fallback."}}\n' "$tnum" "$tnum"
      fi
    else
      # No fact to deny on: either no #N was in the call at all (a bare "ticket" word, an
      # item-shaped name with no digits), or the resolved #N has no matching `## #N` block in
      # queue/tickets.md (stale reference, typo, or queue/tickets.md isn't resolvable here).
      # Guessing that such a number IS real dispatch would be exactly the prose-guessing this
      # guard otherwise avoids, so this is advisory, never a block.
      what="a referenced ticket"
      [ -n "$tnum" ] && what="ticket #${tnum}"
      advisory="$(cat <<EOF
[ROUTER POSTURE] This reads as ticket-shaped dispatch language, but ${what} could not be confirmed against queue/tickets.md, so this is advisory only, not a block. If it IS real ticket work, paste this instead:

  npm run govern:pre-dispatch -- <N>           # verdict: proceed / skip / refuse
  npm run govern:dispatch-packet -- <N>        # creates the worktree + .dispatch-packet.md, prints the prompt below

  Agent(
    subagent_type: "worker",
    description: "ticket #<N>",
    prompt: "Resolve #<N>. Read your packet at <worktree path>/.dispatch-packet.md first and follow it."
  )

If it isn't (an investigation, a sweep, or prose merely naming ticket vocabulary), no action needed. Set GOVERN_TICKET_ROUTE_GUARD=0 to silence this for the session.
EOF
)"
      python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": sys.argv[1],
  }
}))
' "$advisory" 2>/dev/null || true
    fi
  fi
  exit 0
fi

# --- decide whether THIS call is heavy inline work --------------------------
reason=""
case "$tool_name" in
  Read)
    # Large inline Read: unbounded (or wide-limit) read of a big file.
    if [ -n "$file_path" ] && [ -f "$file_path" ]; then
      total_lines="$(wc -l < "$file_path" 2>/dev/null | tr -d ' ')"
      [ -n "$total_lines" ] || total_lines=0
      # effective span = limit if the driver set one, else the whole file
      span="$total_lines"
      if [ -n "$limit" ]; then
        case "$limit" in (*[!0-9]*) ;; (*) span="$limit" ;; esac
      fi
      if [ "$span" -ge "$READ_LINE_THRESHOLD" ] 2>/dev/null; then
        reason="a ${span}-line inline Read of $(basename "$file_path")"
      fi
    fi
    ;;
  Bash)
    # Verbose build / dev-server / install run.
    if grep -Eq \
      '(^|[[:space:];&|])((npm|pnpm|yarn|bun)[[:space:]]+(run[[:space:]]+)?(dev|build|start)|(npm|pnpm|bun)[[:space:]]+(ci|install|i)([[:space:]]|$)|yarn[[:space:]]+install|next[[:space:]]+(dev|build)|vite[[:space:]]+build|turbo[[:space:]]+run[[:space:]]+(dev|build)|(cargo|go|docker)[[:space:]]+build|webpack([[:space:]]|$)|tsc([[:space:]]|$))' <<< "$command"; then
      reason="a verbose build/dev/install run"
    fi
    ;;
esac

# --- separate advisory/denial: unwrapped test/build runner should use verify-filter --------
# Detection is unconditional (never gated on either switch below) so GOVERN_VF_NUDGE and
# GOVERN_VF_DENY can each turn their own half off without disturbing the other's evidence.
vf_command_hit=0
if [ "$tool_name" = "Bash" ]; then
  if grep -Eq \
      '(^|[[:space:];&|])(npm[[:space:]]+(run[[:space:]]+)?(test|build|check)([[:space:]]|$)|pytest([[:space:]]|$)|go[[:space:]]+test([[:space:]]|$)|cargo[[:space:]]+test([[:space:]]|$)|vitest([[:space:]]|$)|jest([[:space:]]|$)|tsc([[:space:]]|$)|node[[:space:]]+--test([[:space:]]|$))' <<< "$command" \
    && ! grep -Eq \
      '(verify-filter\.sh|npm[[:space:]]+run[[:space:]]+vf([[:space:]]|$))' <<< "$command"; then
    vf_command_hit=1
  fi
fi

vf_reason=""
if [ "$vf_command_hit" = 1 ] && [ "${GOVERN_VF_NUDGE:-1}" != "0" ]; then
  vf_reason="a test/build run not wrapped in verify-filter"
fi

# The rewrite/deny itself (see header): fires only when the wrapper is provably installed at the
# resolved workspace root, mirroring the proposed-solution gate's own dual-layout resolve above --
# a scaffolded workspace has it at <root>/scripts/govern/, the hub template tree has it at
# templates/govern/ (one level up, not under scripts/). No match on either path means neither the
# rewrite nor the deny fires: falls through to the advisory below (if GOVERN_VF_NUDGE left it on).
# Never rate limited -- this exits before the shared warn-cap counter is touched.
if [ "$vf_command_hit" = 1 ] && [ "${GOVERN_VF_DENY:-1}" != "0" ]; then
  VF_SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  vf_sh="$VF_SELF_ROOT/scripts/govern/verify-filter.sh"
  [ -f "$vf_sh" ] || vf_sh="$VF_SELF_ROOT/govern/verify-filter.sh"
  if [ -f "$vf_sh" ]; then
    # The whole payload (not the flattened $command var, which has already had every embedded
    # newline turned into a space for the field-per-line read above) goes to python3 so it can
    # read tool_input.command byte-for-byte, merge the rewritten command back into every OTHER
    # field of the original tool_input (timeout, run_in_background, description all survive),
    # and refuse the rewrite itself when either condition below doesn't hold, leaving the deny
    # path as the only thing that ran. Exit 0 with JSON on stdout means "rewrote it"; exit 1 with
    # nothing on stdout means "didn't" -- bash below acts on which one happened.
    vf_rewrite="$(printf '%s' "$payload" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
vf_sh = sys.argv[1]
ti = dict(d.get("tool_input") or {})
cmd = ti.get("command") or ""
# A shell metacharacter here means the OUTER shell, not verify-filter.sh, re-parses it once this
# is spliced after "bash <verify-filter.sh> --": "cd x && npm test" would run "cd x" wrapped and
# "npm test" bare and unfiltered, in the wrong place. Rewriting only a single simple command
# means the splice can never change which commands run or their order.
unsafe = any(tok in cmd for tok in (";", "&&", "||", "|", "\n", "`", "$("))
# permissionDecision "allow" skips whatever prompt or allow/deny rule the CURRENT mode would
# otherwise apply, so returning it outside bypassPermissions would auto-approve a command the
# operator never saw and no rule ever cleared. Under bypassPermissions every prompt is already
# skipped, so allow+rewrite changes nothing about what gets approved, only how.
if unsafe or d.get("permission_mode") != "bypassPermissions":
    sys.exit(1)
ti["command"] = "bash " + json.dumps(vf_sh) + " -- " + cmd
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "allow",
    "updatedInput": ti,
  }
}))
' "$vf_sh" 2>/dev/null)"
    if [ -n "$vf_rewrite" ]; then
      printf '%s\n' "$vf_rewrite"
      exit 0
    fi
    vf_deny="$(cat <<EOF
[VERIFY-FILTER] Denied: this command matches a test/build runner and is not wrapped in
verify-filter, which bypasses the output filtering the wrapper exists for -- a passing run's output
still lands in the transcript and is re-sent every later turn.

Run the wrapped form instead:

  npm run vf -- ${command}

(or \`bash scripts/govern/verify-filter.sh -- ${command}\` directly). A passing run then emits
nothing into context; a failing run still shows its bounded tail.
EOF
)"
    python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": sys.argv[1],
  }
}))
' "$vf_deny" 2>/dev/null || true
    exit 0
  fi
fi

[ -n "$reason" ] || [ -n "$vf_reason" ] || exit 0

# --- rate-limit: cap warns per session --------------------------------------
# sanitize session_id for use in a filename (it's a UUID in practice, but never
# trust it: keep only filename-safe chars so it can't path-traverse).
session_id="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$session_id" ] || session_id="nosession"
counter="$(session_state_dir "$session_id")/router-posture-guard"
mkdir -p "${counter%/*}" 2>/dev/null || true
count=0
[ -f "$counter" ] && count="$(cat "$counter" 2>/dev/null || echo 0)"
case "$count" in (*[!0-9]*) count=0 ;; esac
[ "$count" -ge "$MAX_WARNS_PER_SESSION" ] 2>/dev/null && exit 0
printf '%s' "$((count + 1))" > "$counter" 2>/dev/null || true

# --- emit the non-blocking warn ---------------------------------------------
warn=""
if [ -n "$reason" ]; then
  resolve_size_text
  warn="[ROUTER POSTURE] About to do ${reason} inline. Delegate it to a subagent (run_in_background if long); relay only its verdict. Size the subagent per CLAUDE.md's delegation table (${size_delegation}), reaching for the shipped \`lookup\` or \`investigator\` agent types when they fit. If this is ticket-shaped work it belongs to a worker instead: \`npm run govern:pre-dispatch -- <N>\` for the verdict, then \`Agent(subagent_type: \"worker\")\` for that one ticket. Proceed inline only for a quick one-off check."
fi
if [ -n "$vf_reason" ]; then
  vf_warn="[ROUTER POSTURE] ${vf_reason}: wrap it as \`npm run vf -- <cmd>\` (or \`bash scripts/govern/verify-filter.sh -- <cmd>\`) so a passing run emits nothing into context and a failing run still shows its bounded tail."
  if [ -n "$warn" ]; then warn="$warn $vf_warn"; else warn="$vf_warn"; fi
fi

python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": sys.argv[1],
  }
}))
' "$warn" 2>/dev/null || true
exit 0
