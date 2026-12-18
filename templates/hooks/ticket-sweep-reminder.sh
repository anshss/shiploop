#!/usr/bin/env bash
# Stop hook: block a session's stop ONCE per fact, and only for facts attributed to THIS session by
# its own transcript (`transcript_path` in the Stop payload). Otherwise it exits 0 with no output.
# Generic: repo list from scripts/lib/workspace.sh, paths resolved relative to this script.
#
# THE FACTS (read from the transcript's tool calls, never from the shared workspace state, so
# another session's commit or a `git pull` can never trip it):
#   * a Write/Edit/MultiEdit to queue/tickets.md
#   * a Bash call running file-ticket.sh, govern:resolve (resolve-ticket.sh), govern:ship or
#     `gh pr create`
#   * a `governor/reports/<N>.json` with status `resolved` for a ticket N that this session spawned a
#     worker for and that is still headed `## #N` in queue/tickets.md
#
# The block text is those facts, one line each. When a block fires, three more lines ride in it
# only if present: tickets.md lint faults (duplicate heading, second Severity, number above the seq
# file), a validation-shaped ticket removed this session with no record under
# .claude/shiploop/validation/, and a ticket this session touched that is out of scope or lacks its
# validation record. They never block alone.
#
# ONCE PER FACT. A fact already reported is not reported again, judged two ways: a key file in the
# session's state dir, and the transcript itself (an earlier "Stop hook feedback" message carrying
# the fact's text). The key file alone is not enough: the SessionEnd hook removes the session's
# state dir, and a session resumed later reuses its session id with a clean slate, so its marker is
# gone. The transcript survives a resume. stop_hook_active (the hook's own loop) exits silently.
set -uo pipefail

# A governor-spawned headless session is not resolving a
# ticket and has no business touching tickets.md.
[ -n "${GOVERN_RUN:-}" ] && exit 0

SELF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# The workspace: SELF_ROOT for a workspace copy (<root>/scripts/<hook>.sh), else GOVERN_WS_ROOT,
# which the runner exports beside SHIPLOOP_PLUGIN_ROOT when the plugin serves this hook.
HOOK_WS="$SELF_ROOT"
[ -f "$HOOK_WS/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || HOOK_WS="${GOVERN_WS_ROOT:-$HOOK_WS}"
# shellcheck source=../lib/workspace-lib.sh
# Workspace config plus its helpers (workspace-lib.sh, beside the mechanism files); a hub checkout
# with no workspace around it reads the template config.
if [ -f "$HOOK_WS/scripts/lib/workspace.sh" ]; then
  source "$SELF_ROOT/scripts/lib/workspace-lib.sh" "$HOOK_WS" 2>/dev/null \
    || source "$SELF_ROOT/lib/workspace-lib.sh" "$HOOK_WS" 2>/dev/null \
    || source "$HOOK_WS/scripts/lib/workspace.sh" 2>/dev/null || true
else
  source "$SELF_ROOT/lib/workspace.sh" 2>/dev/null || true
fi
# shellcheck source=../lib/session-state.sh
source "$SELF_ROOT/scripts/lib/session-state.sh" 2>/dev/null || source "$SELF_ROOT/lib/session-state.sh" 2>/dev/null || true
# shellcheck source=../lib/run-probe.sh
source "$SELF_ROOT/scripts/lib/run-probe.sh" 2>/dev/null || source "$SELF_ROOT/lib/run-probe.sh" 2>/dev/null || true
MAIN="$META_ROOT"

# Catch a checkout up from a held post-merge sync at the end of every turn. Stderr only: stdout is
# this hook's JSON decision.
if declare -F wsp_pending_sync_drain >/dev/null 2>&1; then wsp_pending_sync_drain >&2 || true; fi

payload="$(cat 2>/dev/null || true)"
get() { printf '%s' "$payload" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p'; }
session_id="$(get session_id)"
transcript_path="$(get transcript_path)"
case "$payload" in *'"stop_hook_active":true'*|*'"stop_hook_active": true'*) exit 0 ;; esac
[ -n "$session_id" ] || session_id="nosession"

# --- session opt-out (GOVERN_SESSION_OPTOUT_DIR; unset = off) ---
# A workspace whose own tooling drives some sessions marks them by touching
# $GOVERN_SESSION_OPTOUT_DIR/<session_id>; a marker younger than GOVERN_SESSION_OPTOUT_HOURS
# (default 6) makes this hook exit silently. Set it in .claude/settings.json `env`; settings `env`
# is inherited by every subprocess, so a test that spawns a reader of this folder sets it itself.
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

[ -n "$transcript_path" ] && [ -f "$transcript_path" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

_sstate="$(session_state_dir "$session_id" 2>/dev/null || printf '%s' "${TMPDIR:-/tmp}")"
keyfile="$_sstate/ticket-sweep-reported"
[ -f "$keyfile" ] || : > "$keyfile" 2>/dev/null || true

# One python3 pass over the transcript. Prints `FACT<TAB>key<TAB>text` for each fact not yet
# reported, then `TOUCHED<TAB>N` for each ticket this session touched. Ticket numbers come from the
# ticket format's own module (lib/tickets.sh): the numbers a worker spawn names (its packet's
# `## Ticket #N` headings, else its prompt line), the headings an edit wrote, whether a ticket is
# still headed.
tickets_lib="$SELF_ROOT/scripts/govern/lib/tickets.sh"
[ -f "$tickets_lib" ] || tickets_lib="$SELF_ROOT/govern/lib/tickets.sh"
scan="$(python3 - "$transcript_path" "$MAIN" "$keyfile" "$tickets_lib" <<'PY' 2>/dev/null
import json, os, re, subprocess, sys
transcript, main, keyfile, tickets_lib = sys.argv[1:5]

def module(fn, *args, stdin=None):
    """Run one lib/tickets.sh function; (stdout, rc). ("", 1) when the module is unavailable."""
    if not os.path.isfile(tickets_lib):
        return "", 1
    try:
        r = subprocess.run(["bash", "-c", 'source "$0" && "$@"', tickets_lib, fn] + list(args),
                           input=stdin, capture_output=True, text=True, timeout=20)
        return r.stdout, r.returncode
    except Exception:
        return "", 1

def strip_noise(cmd):
    out, tag = [], None
    for ln in cmd.split("\n"):
        if tag is not None:
            if ln.strip() == tag:
                tag = None
            continue
        out.append(ln)
        m = re.search(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1", ln)
        if m:
            tag = m.group(2)
    s = "\n".join(out)
    s = re.sub(r"'[^']*'", "''", s)
    s = re.sub(r'"(?:\\.|[^"\\])*"', '""', s)
    return s

facts = {}      # key -> text
touched = set()
spawned = set()
feedback_lines = []
tool_names = {}  # tool_use_id -> command text (Bash)
resolve_calls = {}   # tool_use_id -> ticket numbers that call resolves
pending_resolve = set()  # numbers whose resolve call this transcript shows with no result yet
CMD_FACTS = [
    (r"file-ticket\.sh", "filed", "filed a ticket with file-ticket.sh"),
    (r"govern:resolve|resolve-ticket\.sh", "resolve", "ran govern:resolve"),
    (r"govern:ship|govern-ship", "ship", "ran govern:ship"),
    (r"\bgh\s+pr\s+create\b", "pr", "opened a PR with gh pr create"),
]
with open(transcript, errors="ignore") as fh:
    for raw in fh:
        if "Stop hook feedback" in raw:
            feedback_lines.append(raw)
        try:
            d = json.loads(raw)
        except Exception:
            continue
        msg = d.get("message") or {}
        content = msg.get("content")
        if not isinstance(content, list):
            continue
        for c in content:
            if not isinstance(c, dict):
                continue
            if c.get("type") == "tool_result":
                body = c.get("content")
                if isinstance(body, list):
                    body = " ".join(str(x.get("text", "")) for x in body if isinstance(x, dict))
                for m in re.finditer(r"file-ticket: filed #(\d+)", str(body)):
                    touched.add(m.group(1))
                tid = c.get("tool_use_id")
                if tid in resolve_calls:
                    # The resolve ended (the result arrives, a background start included).
                    pending_resolve.difference_update(resolve_calls[tid])
                continue
            if c.get("type") != "tool_use":
                continue
            name, inp = c.get("name"), c.get("input") or {}
            if name in ("Write", "Edit", "MultiEdit"):
                fp = str(inp.get("file_path") or "")
                if fp.endswith("queue/tickets.md"):
                    facts["edited"] = "edited queue/tickets.md"
                    texts = [str(inp.get(k) or "") for k in ("content", "new_string", "old_string")]
                    for e in inp.get("edits") or []:
                        if isinstance(e, dict):
                            texts += [str(e.get("new_string") or ""), str(e.get("old_string") or "")]
                    out, _ = module("govern::ticket_numbers", "-", stdin="\n".join(texts) + "\n")
                    touched.update(out.split())
            elif name == "Bash":
                cmd = strip_noise(str(inp.get("command") or ""))
                for rx, key, text in CMD_FACTS:
                    if re.search(rx, cmd):
                        facts[key] = text
                for m in re.finditer(r"(?:govern:(?:resolve|ship|dispatch|pre-dispatch)|resolve-ticket\.sh)\s+(?:--\s+)?((?:\d+[, ]*)+)", cmd):
                    touched.update(re.findall(r"\d+", m.group(1)))
                if re.search(r"govern:resolve|resolve-ticket\.sh", cmd):
                    ns = []
                    for m in re.finditer(r"(?:govern:resolve|resolve-ticket\.sh)\s+(?:--\s+)?((?:\d+[, ]*)+)", cmd):
                        ns += re.findall(r"\d+", m.group(1))
                    if ns:
                        resolve_calls[str(c.get("id"))] = ns
                        pending_resolve.update(ns)
            elif name == "Agent" and str(inp.get("subagent_type")) in ("worker", "worker-retry", "shiploop:worker", "shiploop:worker-retry"):
                out, _ = module("govern::spawn_tickets", str(inp.get("prompt") or ""))
                spawned.update(out.split())
                mm = re.match(r"^worker-(\d+)", str(inp.get("name") or ""))
                if mm:
                    spawned.add(mm.group(1))
touched |= spawned

tickets_file = os.path.join(main, "queue", "tickets.md")
for n in sorted(spawned, key=int):
    rep = os.path.join(main, "governor", "reports", n + ".json")
    try:
        status = json.load(open(rep)).get("status")
    except Exception:
        continue
    # A resolve for N that is still running makes the nudge a lie (`govern:resolve` waits on CI for
    # minutes): skip the fact while one does, whether the transcript shows it unresolved or a live
    # resolve-ticket.sh process holds it (the bash side filters those too, background starts included).
    if n in pending_resolve:
        continue
    if status == "resolved" and module("govern::ticket_exists", n, tickets_file)[1] == 0:
        facts["worker:" + n] = "#%s: worker reported resolved (governor/reports/%s.json) but #%s is still headed in queue/tickets.md; `npm run govern:resolve -- %s` lands it" % (n, n, n, n)

reported = set(l.strip() for l in open(keyfile, errors="ignore")) if os.path.exists(keyfile) else set()
for key, text in facts.items():
    if key in reported or any(text in l for l in feedback_lines):
        continue
    print("FACT\t%s\t%s" % (key, text))
for n in sorted(touched, key=int):
    print("TOUCHED\t%s" % n)
PY
)"

fact_lines="$(printf '%s\n' "$scan" | awk -F'\t' '$1=="FACT"')"
[ -n "$fact_lines" ] || exit 0
touched_ids="$(printf '%s\n' "$scan" | awk -F'\t' '$1=="TOUCHED"{print $2}' | tr '\n' ' ')"

# A resolve-ticket.sh process naming N as its ticket argument is still running (a background
# `govern:resolve` included): its N's resolved-report fact is withheld until the process ends.
# pid-only pgrep, then the command line per pid: `pgrep -fl` prints the full command line on BSD
# but only the (15-char-truncated) comm name on Linux procps, which never matches the script name.
resolve_running_for() { # <N>
  command -v pgrep >/dev/null 2>&1 || return 1
  local p line args first
  for p in $(pgrep -f 'resolve-ticket\.sh' 2>/dev/null || true); do
    line="$(ps -p "$p" -o command= 2>/dev/null)" || continue
    [ -n "$line" ] || continue
    case "$line" in *resolve-ticket.sh*) ;; *) continue ;; esac
    args="${line#*resolve-ticket.sh}"
    first="$(printf '%s' "$args" | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+$/) {print $i; exit}}')"
    [ "$first" = "$1" ] && return 0
  done
  return 1
}

# --- the facts, one line each ---
plain_facts="$(printf '%s\n' "$fact_lines" | awk -F'\t' '$2 !~ /^worker:/ {print $3}' | paste -sd';' - | sed 's/;/; /g')"
# A withheld worker fact (its resolve still running) keeps its key OUT of the reported set, so the
# next Stop reports it once the resolve has ended without landing the ticket.
worker_rendered="$(printf '%s\n' "$fact_lines" | awk -F'\t' '$2 ~ /^worker:/ {print $2 "\t" $3}' \
  | while IFS="$(printf '\t')" read -r wkey wtext; do
      n="${wkey#worker:}"
      resolve_running_for "$n" && continue
      printf '%s\t%s\n' "$wkey" "$wtext."
    done)"
worker_lines="$(printf '%s\n' "$worker_rendered" | cut -f2)"
reason=""
[ -z "$plain_facts" ] || reason="Ticket facts this session: ${plain_facts}. Check queue/tickets.md matches."
[ -z "$worker_lines" ] || reason="${reason:+$reason
}${worker_lines}"

# --- lint faults: duplicate heading, second Severity, number above the seq ---
lint="$SELF_ROOT/scripts/govern/lint-tickets.sh"
[ -x "$lint" ] || lint="$SELF_ROOT/govern/lint-tickets.sh"
if [ -x "$lint" ] && dups="$("$lint" "$MAIN/queue/tickets.md" 2>/dev/null)" ; then :; elif [ -n "${dups:-}" ]; then
  reason="${reason:+$reason
}tickets.md lint: $(printf '%s\n' "$dups" | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
fi

# --- a validation-shaped ticket removed from tickets.md this session with no record ---
# Compares the working tree against origin/main (HEAD with no remote), so it names only a block that
# is gone from the working copy. Structured fields only (the heading marker): a phrase in
# Observed/Done-when text never counts. GOVERN_VALIDATION_GATE=0 drops the line.
if [ "${GOVERN_VALIDATION_GATE:-1}" != "0" ] && [ -f "$MAIN/queue/tickets.md" ]; then
  gate_out="$(
    GOVERN_WS_ROOT="$MAIN"
    export GOVERN_WS_ROOT GOVERN_TICKETS_FILE
    source "$SELF_ROOT/scripts/govern/lib/common.sh" 2>/dev/null \
      || source "$SELF_ROOT/govern/lib/common.sh" 2>/dev/null || exit 0
    command -v govern::is_validation_ticket_strict >/dev/null 2>&1 || exit 0
    command -v govern::ticket_block >/dev/null 2>&1 || exit 0
    base_ref="HEAD"
    if git -C "$MAIN" remote get-url origin >/dev/null 2>&1 \
       && git -C "$MAIN" fetch -q origin main 2>/dev/null; then
      base_ref="origin/main"
    fi
    base_content="$(git -C "$MAIN" show "${base_ref}:queue/tickets.md" 2>/dev/null || true)"
    [ -n "$base_content" ] || exit 0
    base_tmp="$(mktemp)"
    printf '%s\n' "$base_content" > "$base_tmp"
    trap 'rm -f "$base_tmp"' EXIT
    base_ns="$(govern::ticket_numbers "$base_tmp" || true)"
    for n in $base_ns; do
      govern::ticket_exists "$n" "$MAIN/queue/tickets.md" && continue
      block="$(govern::ticket_block "$n" "$base_tmp" 2>/dev/null || true)"
      govern::is_validation_ticket_strict "$block" || continue
      compgen -G "$MAIN/.claude/shiploop/validation/ticket-$n-"'*.md' >/dev/null 2>&1 && continue
      printf '%s\n' "$n"
    done
  )"
  if [ -n "${gate_out:-}" ]; then
    gate_ids="$(printf '%s' "$gate_out" | tr '\n' ' ' | sed -E 's/ +$//')"
    reason="${reason:+$reason
}Validation record missing: #$(printf '%s' "$gate_ids" | sed 's/ /, #/g') (validation-shaped, no longer in tickets.md, no .claude/shiploop/validation/ticket-<N>-*.md). /shiploop:validated <N> records it; GOVERN_VALIDATION_GATE=0 if it was dropped for another reason."
  fi
fi

# --- tickets this session touched that sit outside the queue's scope or lack a validation record ---
if [ -n "${touched_ids// /}" ] && [ -f "$MAIN/queue/tickets.md" ]; then
  touched_csv="$(printf '%s' "$touched_ids" | tr ' ' ',')"
  extra="$(
    GOVERN_WS_ROOT="$MAIN"
    export GOVERN_WS_ROOT GOVERN_TICKETS_FILE
    source "$SELF_ROOT/scripts/govern/lib/common.sh" 2>/dev/null \
      || source "$SELF_ROOT/govern/lib/common.sh" 2>/dev/null || exit 0
    touched=",${touched_csv},"
    pick() { # filter stdin ids to the touched ones
      local id out=""
      while read -r id _; do
        id="${id#\#}"
        case "$touched" in *",$id,"*) out="${out:+$out, }#$id" ;; esac
      done
      printf '%s' "$out"
    }
    if command -v govern::out_of_scope_tickets >/dev/null 2>&1; then
      o="$(govern::out_of_scope_tickets "$MAIN/queue/tickets.md" 2>/dev/null | cut -f1 | pick)"
      [ -z "$o" ] || printf 'Out of scope: %s target neither a sub-repo nor the harness.\n' "$o"
    fi
    if [ "${GOVERN_VALIDATION_NUDGE:-1}" != "0" ] && command -v govern::tickets_missing_validation_doc >/dev/null 2>&1; then
      v="$(govern::tickets_missing_validation_doc "$MAIN/queue/tickets.md" "$MAIN" 2>/dev/null | pick)"
      [ -z "$v" ] || printf 'Validation record: %s look validation-shaped and open with no .claude/shiploop/validation/ticket-<N>-*.md; /shiploop:validated <N> records a live test.\n' "$v"
    fi
  )"
  [ -z "${extra:-}" ] || reason="${reason:+$reason
}${extra}"
fi

# Every fact either was already reported or is withheld (its resolve still running): nothing new to
# say, and an empty reason must never block.
[ -n "$reason" ] || exit 0

# Record the keys before blocking, so the next Stop in this session stays silent. A worker fact
# withheld above (its resolve still running) is not recorded: it must fire on a later Stop.
printf '%s\n' "$fact_lines" | awk -F'\t' '$2 !~ /^worker:/ {print $2}' >> "$keyfile" 2>/dev/null || true
[ -z "$worker_rendered" ] || printf '%s\n' "$worker_rendered" | cut -f1 >> "$keyfile" 2>/dev/null || true

python3 -c '
import json, sys
print(json.dumps({"decision": "block", "reason": sys.argv[1]}))
' "$reason" 2>/dev/null || true
exit 0
