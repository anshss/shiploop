#!/usr/bin/env bash
# PreToolUse(Read|Bash|Agent) hook. It reports facts to the driver session and blocks exactly one
# thing: a worker spawning another worker.
#
# The one deny: an `Agent` call whose subagent_type is a worker type AND whose CALLER is itself a
# worker (the payload's `agent_type`). A worker may spawn a `lookup`/`investigator` for its own
# reconnaissance, but a nested worker has no packet, no fan-out accounting and no advisor above it.
# This is the one check that also fires for a worker caller; everything else below stays silent
# inside a worker or any subagent (`agent_id` in the payload, or a transcript under .../subagents/),
# because those sessions are the delegation target. GOVERN_RUN set (a governor-spawned headless
# session) is silent too.
#
# Two install components share this hook (lib/profile.sh). The deny and the worker-spawn preparer
# belong to Workers (SHIPLOOP_WORKERS=0 turns both off). Every nudge below (the fan-out count, the
# ticket-route line, the verify-filter and inline-work advisories) belongs to Router posture
# (SHIPLOOP_ROUTER_POSTURE=0 silences them all; a thin install runs with it off).
#
# Everything else adds `additionalContext` and never changes the tool call:
#   • Worker spawn (Agent, subagent_type worker/worker-retry): resolves the ticket numbers from the
#     contract prompt ("Resolve #12, #14. ...") and reports the dispatch state. A fresh
#     `.dispatch-packet.md` named in the prompt is reused. With none, the hook runs the pre-dispatch
#     gates read-only (GOVERN_PDC_NO_RECORD=1, so recomputing a verdict never bumps a counter or
#     files an escalation) and cuts a packet with dispatch-packet.sh regardless of the verdict.
#     The context carries the verdict lines and the packet path, never the ticket blocks; when no
#     packet could be cut it says so, and when another worker is live on a ticket it names it.
#     Cutting a packet may create a worktree, so hooks.json gives Agent calls a longer timeout.
#     GOVERN_DISPATCH_GATE=0 turns the preparer off. More than MAX_WORKERS_PER_SESSION worker
#     spawns in one session adds the count (GOVERN_WORKER_FANOUT_NUDGE=0 silences it).
#   • Other Agent children (not worker, not a read-only `lookup`/`investigator`): when the call is
#     ticket-shaped (a ticket reference plus a dispatch verb, or an item-shaped name such as t1004)
#     and the referenced `## #N` block exists in queue/tickets.md, one line names the ticket and the
#     worker call. A read-only or authoring framing with no surviving write marker (a write verb
#     under a negation does not count) is exempt. GOVERN_TICKET_ROUTE_GUARD=0 silences it (the deny
#     above has its own switch, SHIPLOOP_WORKERS).
#   • Bash: a test/build runner not wrapped in verify-filter (`npm run vf`, verify-filter.sh), and
#     a verbose build/dev/install run. The runner must be the command word of a pipeline stage
#     (quoted text, heredoc bodies and echo/printf payloads never match), and a stage whose output
#     is already bounded (piped into tail/head/grep/wc, or redirected to a file) is silent.
#     GOVERN_VF_NUDGE=0 silences the verify-filter half.
#   • Read: a Read spanning READ_LINE_THRESHOLD lines or more, counted from its offset and limit.
#   The Read and Bash advisories share a per-session cap (MAX_WARNS_PER_SESSION), then go quiet.
#
# Output contract: {"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"..."}}
# on stdout injects text without blocking; the script always exits 0.
set -uo pipefail

# What a subagent's size is called in the advice below. With no profile it is the Claude aliases the
# agent definitions carry; under SHIPLOOP_MODEL_PROFILE it is the profile's own models for the two
# shipped read-only types, each capped at the session's model. Called only where a text that names
# the table is about to print, never on a pass-through call.
size_delegation='haiku=mechanical, sonnet=search/edits, inherit=judgment-heavy'
resolve_size_text() {
  [ -n "${SHIPLOOP_MODEL_PROFILE:-}" ] || return 0
  local root ws common models lk inv
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  ws="$root"
  [ -f "$ws/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ws="${GOVERN_WS_ROOT:-$ws}"
  common="$root/scripts/govern/lib/common.sh"
  [ -f "$common" ] || common="$root/govern/lib/common.sh"
  models="$( (
    export GOVERN_WS_ROOT="$ws"
    # shellcheck source=/dev/null
    source "$common" 2>/dev/null || exit 0
    set +e
    govern::model_profile_size_models
  ) 2>/dev/null )"
  [ -n "$models" ] || return 0
  lk="${models%% *}"; inv="${models##* }"
  size_delegation="lookup=$lk mechanical, investigator=$inv search/edits, each capped at your model; any other type runs on your own model, and a \`Model: <id>\` first prompt line picks any family model, up or down"
  return 0
}

# --- tuning knobs -----------------------------------------------------------
READ_LINE_THRESHOLD=1000   # a Read spanning >= this many lines counts as "large"
MAX_WARNS_PER_SESSION=3    # after this many warns in a session, stay quiet
MAX_WORKERS_PER_SESSION=5  # worker spawns past this count get a count line

emit_context() { # <text> -> additionalContext JSON on stdout
  python3 -c '
import json, sys
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": sys.argv[1],
  }
}))
' "$1" 2>/dev/null || true
}

# --- read the PreToolUse stdin payload --------------------------------------
# Read unconditionally, BEFORE the "delegation target" exits below: the worker-spawns-worker check
# must still fire for a worker caller, and there is no way to know that without parsing first.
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

# One python3 pass parses the payload and classifies a Bash command. Emits ONE FIELD PER LINE
# (newlines within values flattened to spaces) so empty fields survive and we can read them
# portably (macOS system bash is 3.2, no `mapfile`).
{
  IFS= read -r tool_name
  IFS= read -r transcript_path
  IFS= read -r session_id
  IFS= read -r file_path
  IFS= read -r limit
  IFS= read -r offset
  IFS= read -r command
  IFS= read -r subagent_type
  IFS= read -r agent_prompt
  IFS= read -r agent_desc
  IFS= read -r agent_name
  IFS= read -r agent_type
  IFS= read -r agent_id
  IFS= read -r agent_model
  IFS= read -r vf_command_hit
  IFS= read -r inline_command_hit
} < <(printf '%s' "$payload" | python3 -c '
import sys, json, re, os
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = d.get("tool_input") or {}
def g(k):
    v = ti.get(k)
    return "" if v is None else str(v)

def strip_noise(cmd):
    out, tag = [], None
    for ln in cmd.split("\n"):
        if tag is not None:
            if ln.strip() == tag:
                tag = None
            continue
        out.append(ln)
        m = re.search(r"<<-?\s*([\x27\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", ln)
        if m:
            tag = m.group(2)
    s = "\n".join(out)
    s = re.sub(r"\x27[^\x27]*\x27", "\x27\x27", s)
    s = re.sub(r"\"(?:\\\\.|[^\"\\\\])*\"", "\"\"", s)
    return s

PREFIX = {"command", "env", "time", "exec", "nohup", "builtin", "sudo", "do", "then", "else",
          "elif", "if", "while", "until", "!"}
BOUNDERS = {"tail", "head", "grep", "egrep", "rg", "wc"}

def words_of(stage):
    w = stage.split()
    i = 0
    while i < len(w):
        t = w[i]
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t) or t in PREFIX:
            i += 1
        elif t == "timeout":
            i += 2
        else:
            break
    return w[i:]

def classify_stage(w):
    """-> "wrapped" | "vf" | "inline" | ""."""
    if not w:
        return ""
    prog = os.path.basename(w[0])
    args = w[1:]
    if prog in ("npx", "pnpx", "bunx"):
        while args and args[0].startswith("-"):
            args = args[1:]
        if not args:
            return ""
        prog, args = os.path.basename(args[0]), args[1:]
    if "verify-filter" in prog or (prog in ("bash", "sh", "zsh") and any("verify-filter" in a for a in args)):
        return "wrapped"
    if prog in ("npm", "pnpm", "yarn", "bun"):
        rest, i = [], 0
        while i < len(args):
            a = args[i]
            if a in ("--prefix", "-C", "-w", "--workspace", "--filter"):
                i += 2
            elif a.startswith("-"):
                i += 1
            else:
                rest.append(a)
                i += 1
        if not rest:
            return ""
        script = rest[1] if rest[0] in ("run", "run-script") and len(rest) > 1 else rest[0]
        if script == "vf":
            return "wrapped"
        if script in ("test", "t", "build", "check"):
            return "vf"
        if script in ("dev", "start", "install", "i", "ci"):
            return "inline"
        return ""
    if prog in ("pytest", "vitest", "jest", "tsc"):
        return "vf"
    if prog in ("python", "python3") and args[:2] == ["-m", "pytest"]:
        return "vf"
    if prog == "node" and "--test" in args:
        return "vf"
    if prog in ("go", "cargo") and args[:1] == ["test"]:
        return "vf"
    if prog in ("go", "cargo", "docker") and args[:1] == ["build"]:
        return "inline"
    if prog == "next" and args[:1] in (["dev"], ["build"]):
        return "inline"
    if prog == "vite" and args[:1] == ["build"]:
        return "inline"
    if prog == "turbo" and args[:1] == ["run"] and args[1:2] in (["dev"], ["build"]):
        return "inline"
    if prog == "webpack":
        return "inline"
    return ""

def classify(cmd):
    s = strip_noise(cmd)
    s = re.sub(r"\$\(|`|[(){}]", ";", s)
    vf = inline = 0
    for pipeline in re.split(r"&&|\|\||;|\n", s):
        stages = re.split(r"\|&?", pipeline)
        for i, st in enumerate(stages):
            w = words_of(st)
            kind = classify_stage(w)
            if kind in ("", "wrapped"):
                continue
            later = [os.path.basename(x[0]) for x in (words_of(y) for y in stages[i + 1:]) if x]
            if any(b in BOUNDERS for b in later):
                continue
            if re.search(r"(?:^|\s)(?:1|&)?>>?\s*[^\s&>]", st):
                continue
            if kind == "vf":
                vf = 1
            else:
                inline = 1
    return vf, inline

cmd = g("command")
vf, inline = classify(cmd) if d.get("tool_name") == "Bash" else (0, 0)
fields = [
    d.get("tool_name") or "",
    d.get("transcript_path") or "",
    d.get("session_id") or "",
    g("file_path"),
    g("limit"),
    g("offset"),
    cmd,
    g("subagent_type"),
    g("prompt"),
    g("description"),
    g("name"),
    d.get("agent_type") or "",
    d.get("agent_id") or "",
    g("model"),
    str(vf),
    str(inline),
]
for f in fields:
    print(f.replace("\t", " ").replace("\n", " "))
' 2>/dev/null)
tool_name="${tool_name:-}"; transcript_path="${transcript_path:-}"
session_id="${session_id:-}"; file_path="${file_path:-}"
limit="${limit:-}"; offset="${offset:-}"; command="${command:-}"
subagent_type="${subagent_type:-}"; agent_prompt="${agent_prompt:-}"
agent_desc="${agent_desc:-}"; agent_name="${agent_name:-}"
agent_type="${agent_type:-}"; agent_id="${agent_id:-}"
agent_model="${agent_model:-}"
vf_command_hit="${vf_command_hit:-0}"; inline_command_hit="${inline_command_hit:-0}"
[ -n "$tool_name" ] || exit 0

# The advisor may open a spawn prompt with a `Model: <id>` line naming a family model (the
# model-router mod reads it). The fields above arrive with newlines flattened to spaces, so the line
# is split off here once: every reader below sees the ticket contract ("Resolve #12.") at the start
# of the prompt, and the packet cut reads the named model from dp_prompt_model.
dp_prompt_model=""
if [[ "$agent_prompt" =~ ^[[:space:]]*Model:[[:space:]]*([^[:space:]]+)[[:space:]]+(.*)$ ]]; then
  dp_prompt_model="${BASH_REMATCH[1]}"
  agent_prompt="${BASH_REMATCH[2]}"
fi

# A worker is any of the worker types: `worker` for a first attempt, `worker-retry` for the one
# retry on the family's top model. Every "is this a worker" question below asks this. The plugin
# serves the agents as shiploop:<name>; a workspace's own copies keep the bare name.
is_worker_type() { case "$1" in worker|worker-retry|shiploop:worker|shiploop:worker-retry) return 0 ;; *) return 1 ;; esac; }

# --- the one deny: a worker spawning a worker --------------------------------
if [ "$tool_name" = "Agent" ] && is_worker_type "$subagent_type" && is_worker_type "$agent_type" \
   && [ "${SHIPLOOP_WORKERS:-1}" != "0" ]; then
  python3 -c '
import json
print(json.dumps({
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "You are the worker: a worker never spawns another worker. Spawn a shiploop:lookup or shiploop:investigator for your own reconnaissance.",
  }
}))
' 2>/dev/null || true
  exit 0
fi

# The two components this hook serves (see the header): a nudge needs Router posture, the spawn
# preparer needs Workers.
posture_on=1; [ "${SHIPLOOP_ROUTER_POSTURE:-1}" = "0" ] && posture_on=0
workers_on=1; [ "${SHIPLOOP_WORKERS:-1}" = "0" ] && workers_on=0

# --- never advise the delegation target (a governor session or any subagent) -----------------
[ -n "${GOVERN_RUN:-}" ] && exit 0
[ -n "$agent_id" ] && exit 0
case "$transcript_path" in
  */subagents/*) exit 0 ;;
esac

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"

if [ "$tool_name" = "Agent" ]; then
  # Read-only data-collection children are never routed.
  case "$subagent_type" in
    lookup|investigator|investigator-retry) exit 0 ;;
    shiploop:lookup|shiploop:investigator|shiploop:investigator-retry) exit 0 ;;
  esac
  if [ -n "$subagent_type" ] && [ -n "${GOVERN_HARNESS_AGENT_TYPES:-}" ]; then
    case ",${GOVERN_HARNESS_AGENT_TYPES// /}," in
      *",$subagent_type,"*) exit 0 ;;
    esac
  fi
  probe="$agent_prompt $agent_desc"
  # A bare `#NNN` marked in prose as a PULL REQUEST ("PR #166") is a PR reference, not a ticket.
  pr_ref_re='(^|[^[:alnum:]])(pr|pull[[:space:]]+request)[[:space:]]*#[0-9]+'
  probe_lc="$(tr '[:upper:]' '[:lower:]' <<< "$probe")"
  probe_lc_noPR="$(sed -E "s/$pr_ref_re/ /g" <<< "$probe_lc")"
  # Item-shaped NAME/DESCRIPTION: a short slug carrying its own ticket reference (t1004,
  # ticket-955, w973, t920-fix). Anchored to the WHOLE field; `{2,}` floors t/w names at two digits.
  item_shape_re='^(t[0-9]{2,}|w[0-9]{2,}|ticket-?[0-9]+)(-[a-zA-Z0-9-]+)?$'
  # The ticket format's module owns the dispatch prompt line ("Resolve #12, #14. Read your packet
  # at ..."): this spawn hook is the one reader of it, through govern::prompt_tickets.
  tickets_lib="$SELF_ROOT/scripts/govern/lib/tickets.sh"
  [ -f "$tickets_lib" ] || tickets_lib="$SELF_ROOT/govern/lib/tickets.sh"
  # shellcheck source=/dev/null
  [ -f "$tickets_lib" ] && source "$tickets_lib" 2>/dev/null
  resolve_tnum() { # -> ticket number(s) this Agent call is about, one per line, "" if none
    local t=""
    if declare -F govern::prompt_tickets >/dev/null 2>&1; then
      t="$(govern::prompt_tickets "$probe" 2>/dev/null || true)"
    fi
    if [ -z "$t" ]; then
      t="$(grep -oEi '^(t|w|ticket-?)[0-9]+' <<< "$agent_name"$'\n'"$agent_desc" 2>/dev/null \
             | grep -oE '[0-9]+' | sed -n '1p' || true)"
    fi
    printf '%s' "$t"
  }

  if is_worker_type "$subagent_type"; then
    dp_ctx=""
    if [ "$workers_on" = 1 ] && [ "${GOVERN_DISPATCH_GATE:-1}" != "0" ]; then
      dp_nums="$(resolve_tnum | tr '\n' ' ' | sed -E 's/ +$//')"
      dp_csv="$(printf '%s' "$dp_nums" | tr ' ' ',')"
      dp_gdir="$SELF_ROOT/scripts/govern"
      [ -f "$dp_gdir/dispatch-packet.sh" ] || dp_gdir="$SELF_ROOT/govern"
      if [ -n "$dp_csv" ] && [ -f "$dp_gdir/dispatch-packet.sh" ] && [ -f "$dp_gdir/pre-dispatch-check.sh" ]; then
        # No `model` on the call: the spawned type runs the model its own definition names, so the
        # packet records that one (sonnet only when the definition or its model line is absent). A
        # bare type is the workspace's own agent file; shiploop:<name> is the plugin's, read through
        # the resolver (lib/hub-resolve.sh).
        dp_call_model="$agent_model"
        dp_type_bare="${subagent_type#shiploop:}"
        dp_agent_file=""
        if [ -z "$dp_call_model" ] && [[ "$dp_type_bare" =~ ^[A-Za-z0-9_.-]+$ ]]; then
          if [ "$dp_type_bare" = "$subagent_type" ]; then
            dp_agent_file="$HOOK_WS/.claude/agents/$dp_type_bare.md"
          else
            dp_hr="$SELF_ROOT/scripts/lib/hub-resolve.sh"
            [ -f "$dp_hr" ] || dp_hr="$SELF_ROOT/lib/hub-resolve.sh"
            dp_agent_file="$( source "$dp_hr" 2>/dev/null && shiploop_resolve "$HOOK_WS" ".claude/agents/$dp_type_bare.md" 2>/dev/null || true)"
            [ -n "$dp_agent_file" ] || dp_agent_file="$SELF_ROOT/.claude/agents/$dp_type_bare.md"
          fi
        fi
        if [ -n "$dp_agent_file" ] && [ -f "$dp_agent_file" ]; then
          dp_call_model="$(awk '/^---[[:space:]]*$/ { if (++fm == 2) exit; next } fm == 1 && /^model:/ { sub(/^model:[[:space:]]*/, ""); print; exit }' "$dp_agent_file" 2>/dev/null || true)"
        fi
        dp_call_lc="$(printf '%s' "${dp_call_model:-sonnet}" | tr '[:upper:]' '[:lower:]')"
        case "$dp_call_lc" in
          *haiku*) dp_alias="haiku" ;;
          *opus*) dp_alias="opus" ;;
          *) dp_alias="sonnet" ;;
        esac
        # The profile that decides the worker's model, or "" when none is active.
        dp_profile="${SHIPLOOP_MODEL_PROFILE:-}"
        [[ "$dp_profile" =~ ^[A-Za-z0-9_.-]+$ ]] || dp_profile=""
        dp_role="$dp_type_bare"
        # The family model the prompt names, as the profile spells it: only a PICKER entry counts.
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
        # A worker already at work on one of these tickets, asked before a fresh packet skips the
        # gates below: that is the usual shape of a second dispatch. Reported, never blocked.
        dp_live="$(
          export GOVERN_WS_ROOT="$HOOK_WS"
          # shellcheck source=/dev/null
          source "$dp_gdir/lib/common.sh" >/dev/null 2>&1 || exit 0
          set +e
          declare -F govern::ticket_worker_live >/dev/null 2>&1 || exit 0
          for dp_n in $dp_nums; do
            dp_row="$(govern::ticket_worker_live "$dp_n" 2>/dev/null)" && [ -n "$dp_row" ] || continue
            printf '[DISPATCH] A worker on #%s is already live: active %s min ago in %s. This spawn proceeds; two workers on one ticket overwrite each other.\n' "$dp_n" "${dp_row%% *}" "${dp_row#* }"
          done
        )"
        dp_packet="$(govern::prompt_packet "$agent_prompt" 2>/dev/null || true)"
        dp_fresh=0
        if [ -n "$dp_packet" ] && [ -f "$dp_packet" ]; then
          dp_fresh=1
          dp_pnums=" $(govern::packet_tickets "$dp_packet" 2>/dev/null | tr '\n' ' ')"
          for dp_n in $dp_nums; do
            case "$dp_pnums" in *" ${dp_n} "*) ;; *) dp_fresh=0 ;; esac
          done
          dp_created="$(sed -n -E '1s/^<!-- GOVERN:PACKET-CREATED ([0-9]+) -->$/\1/p' "$dp_packet")"
          [ -n "$dp_created" ] || dp_created="$(stat -c %Y "$dp_packet" 2>/dev/null || stat -f %m "$dp_packet" 2>/dev/null || echo 0)"
          dp_hours="${GOVERN_DISPATCH_FRESH_HOURS:-6}"
          case "$dp_hours" in (''|*[!0-9]*) dp_hours=6 ;; esac
          [ $(( $(date +%s) - dp_created )) -gt $(( dp_hours * 3600 )) ] && dp_fresh=0
        fi
        dp_verdict=""
        if [ "$dp_fresh" != "1" ]; then
          # Read-only: the run that cut an earlier packet already recorded its verdict.
          dp_verdict="$(GOVERN_PDC_NO_RECORD=1 bash "$dp_gdir/pre-dispatch-check.sh" "$dp_csv" 2>&1 || true)"
          dp_verdict="${dp_verdict:0:1200}"
          if [ -n "$dp_profile" ]; then
            dp_out="$(bash "$dp_gdir/dispatch-packet.sh" "$dp_csv" --role "$dp_role" ${dp_model_entry:+--model "$dp_model_entry"} 2>/dev/null || true)"
          else
            dp_out="$(bash "$dp_gdir/dispatch-packet.sh" "$dp_csv" --model "$dp_alias" 2>/dev/null || true)"
          fi
          dp_packet="$(printf '%s\n' "$dp_out" | sed -n '1p')"
        fi
        if [ -n "$dp_packet" ] && [ -f "$dp_packet" ]; then
          dp_ctx="[DISPATCH] Packet for #${dp_csv//,/, #}: ${dp_packet}"
        else
          dp_ctx="[DISPATCH] No packet was cut for #${dp_csv//,/, #}, so this worker starts without one. \`npm run govern:dispatch -- ${dp_csv}\` cuts it and shows why it failed."
        fi
        [ -z "$dp_live" ] || dp_ctx="${dp_live}
${dp_ctx}"
        if [ -n "$dp_verdict" ] && [ "$dp_verdict" != "proceed" ]; then
          dp_ctx="${dp_ctx:+${dp_ctx}
}[DISPATCH] Pre-dispatch gates (the spawn proceeds):
${dp_verdict}"
        fi
      fi
    fi
    if [ "$posture_on" = 1 ] && [ "${GOVERN_WORKER_FANOUT_NUDGE:-1}" != "0" ]; then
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
        dp_ctx="${dp_ctx:+${dp_ctx}
}[ROUTER POSTURE] ${fanout_count} workers dispatched this session."
      fi
    fi
    [ -z "$dp_ctx" ] || emit_context "$dp_ctx"
    exit 0
  fi

  # Any other Agent child: advise only when it is ticket-shaped and the ticket is real.
  [ "$posture_on" = 1 ] || exit 0
  [ "${GOVERN_TICKET_ROUTE_GUARD:-1}" = "0" ] && exit 0
  tickets_root="${GOVERN_WS_ROOT:-${META_ROOT:-}}"
  [ -n "$tickets_root" ] || { source "$SELF_ROOT/scripts/lib/workspace.sh" 2>/dev/null \
    || source "$SELF_ROOT/lib/workspace.sh" 2>/dev/null || true; tickets_root="${GOVERN_WS_ROOT:-${META_ROOT:-}}"; }
  tickets_file="$tickets_root/queue/tickets.md"
  ticket_block_exists() { # <N> -> rc 0 if "## #<N>" heads a block in tickets_file
    local n="$1"
    [ -n "$n" ] && [ -f "$tickets_file" ] || return 1
    declare -F govern::ticket_exists >/dev/null 2>&1 || return 1
    govern::ticket_exists "$n" "$tickets_file"
  }
  # Word boundaries exclude `/` `.` `-` `_` on purpose: `queue/tickets.md`, `ticket-<N>` and
  # `GOVERN_MAX_TICKET_FAILS` are identifiers being cited, not tickets being dispatched.
  ticket_word_re='(^|[^[:alnum:]_/.#-])tickets?([^[:alnum:]_/.-]|$)'
  ticket_num_re='(^|[^[:alnum:]])#[0-9]+'
  dispatch_re='(^|[^[:alnum:]])(resolv(e|es|ing)|fix(es|ing)?|implement(s|ing)?|clos(e|es|ing)|land|ship|complet(e|es|ing)|handl(e|es|ing)|solv(e|es|ing)|address(es)?|work (on|the)|working on|works on|pick up|take on|do the|end[- ]to[- ]end)([^[:alnum:]]|$)'
  # Herestrings, never `printf | grep -q`: a consumer that exits early SIGPIPEs a long probe.
  ticket_shaped=0
  if { grep -Eq "$ticket_word_re" <<< "$probe_lc" || grep -Eq "$ticket_num_re" <<< "$probe_lc_noPR"; } \
     && grep -Eqi "$dispatch_re" <<< "$probe"; then
    ticket_shaped=1
  fi
  item_shaped=0
  if grep -Eqi "$item_shape_re" <<< "$agent_name" || grep -Eqi "$item_shape_re" <<< "$agent_desc"; then
    item_shaped=1
  fi
  [ "$ticket_shaped" = 1 ] || [ "$item_shaped" = 1 ] || exit 0

  readonly_re='(^|[^[:alnum:]])(audit(s|ing)?|review(s|ing)?|investigat(e|es|ing|ion)|analy[sz]|diagnos|read[- ]only|report back|explain|survey|inventor(y|ies)|summari[sz]|terminology|wording)'
  write_verbs_re='(open (a|the) pr|commit|worktree|branch|patch|edit|rewrite|apply the fix|merge)'
  write_re="(^|[^[:alnum:]])$write_verbs_re"
  # AUTHORING: drafting queue-entry prose quotes ticket vocabulary without dispatching anything.
  # Both an authoring verb and a content-artifact noun must be present.
  authoring_verb_re='(^|[^[:alnum:]])(draft(s|ing)?|author(s|ing)?)([^[:alnum:]]|$)'
  authoring_noun_re='(prose|scratchpad|write[- ]?up|entr(y|ies))'
  authoring=0
  if grep -Eqi "$authoring_verb_re" <<< "$probe" && grep -Eqi "$authoring_noun_re" <<< "$probe"; then
    authoring=1
  fi
  # A write marker under a NEGATION is the prompt forbidding the action. One negator governs a
  # whole comma/word-separated run of write verbs ("do not edit, commit, or create anything").
  neg_trigger_re='(do|does|did)[[:space:]]+not|will[[:space:]]+not|won.?t|cannot|can.?t|never|without'
  neg_filler_re='([a-z]+[[:space:]]+){0,3}'
  neg_write_re="(^|[^[:alnum:]])($neg_trigger_re)([[:space:]]+${neg_filler_re}${write_verbs_re})([,]?[[:space:]]+${neg_filler_re}${write_verbs_re})*"
  probe_write_lc="$(sed -E "s/$neg_write_re/ /g" <<< "$probe_lc")"
  if { grep -Eqi "$readonly_re" <<< "$probe" || [ "$authoring" = 1 ]; } \
     && ! grep -Eq "$write_re" <<< "$probe_write_lc"; then
    exit 0
  fi

  tnum="$(resolve_tnum | sed -n '1p')"
  if [ -z "$tnum" ] || ! ticket_block_exists "$tnum"; then
    tnum="$(resolve_tnum | sed -n '1p')"   # one retry: a transient fork failure can null the greps
    { [ -n "$tnum" ] && ticket_block_exists "$tnum"; } || exit 0
  fi
  emit_context "[ROUTER POSTURE] This child is not a worker but its prompt reads as work on ticket #${tnum}, which is open in queue/tickets.md. \`npm run govern:dispatch -- ${tnum}\` gates it, cuts the packet and prints the worker call."
  exit 0
fi

# --- Read / Bash: heavy inline work and unwrapped runners --------------------
[ "$posture_on" = 1 ] || exit 0
reason=""
case "$tool_name" in
  Read)
    if [ -n "$file_path" ] && [ -f "$file_path" ]; then
      total_lines="$(wc -l < "$file_path" 2>/dev/null | tr -d ' ')"
      [ -n "$total_lines" ] || total_lines=0
      span="$total_lines"
      # What the call can return: the lines from offset (1-based) to the end, at most limit of them.
      case "$offset" in (''|0|*[!0-9]*) ;; (*) span=$((total_lines - 10#$offset + 1)) ;; esac
      case "$limit" in (''|*[!0-9]*) ;; (*) [ "$limit" -ge "$span" ] 2>/dev/null || span="$limit" ;; esac
      if [ "$span" -ge "$READ_LINE_THRESHOLD" ] 2>/dev/null; then
        reason="a ${span}-line inline Read of $(basename "$file_path")"
      fi
    fi
    ;;
  Bash)
    [ "$inline_command_hit" = "1" ] && reason="a verbose build/dev/install run"
    ;;
esac

vf_reason=""
if [ "$vf_command_hit" = "1" ] && [ "${GOVERN_VF_NUDGE:-1}" != "0" ]; then
  vf_reason="a test/build run not wrapped in verify-filter"
fi

[ -n "$reason" ] || [ -n "$vf_reason" ] || exit 0

# --- rate-limit: cap warns per session --------------------------------------
session_id="$(printf '%s' "$session_id" | tr -c 'A-Za-z0-9._-' '_')"
[ -n "$session_id" ] || session_id="nosession"
counter="$(session_state_dir "$session_id")/router-posture-guard"
mkdir -p "${counter%/*}" 2>/dev/null || true
count=0
[ -f "$counter" ] && count="$(cat "$counter" 2>/dev/null || echo 0)"
case "$count" in (*[!0-9]*) count=0 ;; esac
[ "$count" -ge "$MAX_WARNS_PER_SESSION" ] 2>/dev/null && exit 0
printf '%s' "$((count + 1))" > "$counter" 2>/dev/null || true

warn=""
if [ -n "$reason" ]; then
  resolve_size_text
  warn="[ROUTER POSTURE] About to do ${reason} inline. A subagent keeps its output out of this context (${size_delegation}); proceed inline only for a quick one-off check."
fi
if [ -n "$vf_reason" ]; then
  vf_warn="[ROUTER POSTURE] ${vf_reason}: \`npm run vf -- <cmd>\` emits nothing on a pass and a bounded tail on a failure."
  if [ -n "$warn" ]; then warn="$warn $vf_warn"; else warn="$vf_warn"; fi
fi
emit_context "$warn"
exit 0
