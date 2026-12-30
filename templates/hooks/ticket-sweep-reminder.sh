#!/usr/bin/env bash
# Stop hook: block a session's stop ONCE per fact, and only for facts attributed to THIS session by
# its own transcript (`transcript_path` in the Stop payload). Otherwise it exits 0 with no output.
# Generic: repo list from scripts/lib/workspace.sh, paths resolved relative to this script.
#
# THE FACTS (read from the transcript's tool calls, never from the shared workspace state, so
# another session's commit or a `git pull` can never trip it):
#   * a Write/Edit/MultiEdit to queue/tickets.md
#   * a Bash call running file-ticket.sh, govern:resolve (resolve-ticket.sh), govern:ship or
#     `gh pr create`. Only what the call runs counts (action_segments): reading, searching, printing
#     or quoting a script or a command is not running it
#   * a `governor/reports/<N>.json` with status `resolved` for a ticket N that this session spawned a
#     worker for and that is still headed `## #N` in queue/tickets.md, with no `**Landed:**` line
#     saying its remaining clauses stay open on purpose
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
# The plain facts are recorded before the optional checks run, so a run cut off by the hook's time
# limit does not report them again at every later Stop.
#
# COST. queue/tickets.md is parsed a fixed number of times, never once per ticket, and nothing here
# goes to the network: the base for "removed this session" is the origin/main already on disk.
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

# The payload, read once (lib/session-state.sh): session_id, transcript_path, stop_hook_active.
declare -F govern::hook_payload_once >/dev/null 2>&1 || exit 0
govern::hook_payload_once
[ "$stop_hook_active" = "true" ] && exit 0
[ -n "$session_id" ] || session_id="nosession"

# --- session opt-out (GOVERN_SESSION_OPTOUT_DIR; unset = off) ---
# A workspace whose own tooling drives some sessions marks them by touching
# $GOVERN_SESSION_OPTOUT_DIR/<session_id>; a marker younger than GOVERN_SESSION_OPTOUT_HOURS
# (default 6) makes this hook exit silently. The check never writes a marker. Set it in
# .claude/settings.json `env`; settings `env` is inherited by every subprocess, so a test that
# spawns a reader of this folder sets it itself.
if [ -n "${GOVERN_SESSION_OPTOUT_DIR:-}" ] && [ "$session_id" != "nosession" ]; then
  _hours="${GOVERN_SESSION_OPTOUT_HOURS:-6}"
  case "$_hours" in (""|*[!0-9]*) _hours=6 ;; esac
  [ "$(govern::session_marker "$GOVERN_SESSION_OPTOUT_DIR" "$session_id" "$_hours")" = "seen" ] && exit 0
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
# The program sits in a function, not in a here-document inside $(...): bash 3.2 reads the quotes of
# the latter as shell quotes.
scan_transcript() {
  SHIPLOOP_ACTIONS_PY="${SHIPLOOP_ACTIONS_PY:-}" python3 - "$transcript_path" "$MAIN" "$keyfile" "$tickets_lib" <<'PY' 2>/dev/null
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

# action_segments: the commands a Bash call runs (lib/session-state.sh).
exec(os.environ.get("SHIPLOOP_ACTIONS_PY") or "def action_segments(cmd): return []")

facts = {}      # key -> text
touched = set()
spawned = set()
feedback_lines = []
tool_names = {}  # tool_use_id -> command text (Bash)
resolve_calls = {}   # tool_use_id -> ticket numbers that call resolves
pending_resolve = set()  # numbers whose resolve call this transcript shows with no result yet
# A command counts when the program it runs is the action, not when a path or a name is one of its
# arguments: wrappers, a shell and the hub runner may stand in front of a script, a package manager
# and its flags in front of an npm script.
WRAP = r"^(?:(?:nohup|exec|sudo|timeout(?:\s+-\S+)*\s+\d\S*|env(?:\s+-u\s+\S+|\s+-i|\s+\w+=\S*)*)\s+)*"
SHELL = r"(?:(?:bash|sh|zsh|source|\.)\s+(?:-o\s+\S+\s+|-(?!n\b)[A-Za-z]+\s+)*)?"
HUB = r"(?:(?:\S*/)?hub-resolve\.sh\s+--run\s+)?"
PKG = r"(?:npm|pnpm|yarn|bun)\s+(?:(?:--(?:prefix|dir|cwd)(?:=|\s+)\S+|-C\s+\S+|-\S+|run|run-script)\s+)*"
def script(name):
    return WRAP + SHELL + HUB + r"(?:\S*/)?(?:%s)(?![\w.-])" % name
def npm(name):
    return WRAP + PKG + r"(?:%s)(?![\w-])" % name
CMD_FACTS = [
    (script(r"file-ticket\.sh"), "filed", "filed a ticket with file-ticket.sh"),
    (npm("govern:resolve") + "|" + script(r"resolve-ticket\.sh"), "resolve", "ran govern:resolve"),
    (npm("govern:ship") + "|" + script(r"govern-ship(?:\.sh)?"), "ship", "ran govern:ship"),
    (WRAP + r"gh\s+pr\s+create\b", "pr", "opened a PR with gh pr create"),
]
TICKET_ARGS = r"(?:govern:(?:resolve|ship|dispatch|pre-dispatch)|resolve-ticket\.sh)\s+(?:--\s+)?((?:\d+[, ]*)+)"
def plain(text):  # a quoted word (a path, a number) reads as itself; a quoted string stays blank
    text = re.sub(r""""([^"\s]*)"|'([^'\s]*)'""", lambda m: m.group(1) or m.group(2) or "", text)
    return re.sub(r""""(?:\\.|[^"\\])*"|'[^']*'""", '''""''', text)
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
                cmd = str(inp.get("command") or "")
                # Parsing is per character: skip a command that names none of the actions.
                if not re.search(r"file-ticket|govern|resolve-ticket|\bgh\b", cmd):
                    continue
                ns = []
                for seg, _ in action_segments(cmd):
                    run = plain(seg)
                    hits = [(key, text) for rx, key, text in CMD_FACTS if re.search(rx, run)]
                    facts.update(hits)
                    nums = []
                    for m in re.finditer(TICKET_ARGS, run):
                        nums += re.findall(r"\d+", m.group(1))
                    touched.update(nums)
                    if any(key == "resolve" for key, _ in hits):
                        ns += nums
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
done_reports = []
for n in sorted(spawned, key=int):
    rep = os.path.join(main, "governor", "reports", n + ".json")
    try:
        status = json.load(open(rep)).get("status")
    except Exception:
        continue
    # A resolve for N that is still running makes the nudge a lie (`govern:resolve` waits on CI for
    # minutes): skip the fact while one does, whether the transcript shows it unresolved or a live
    # resolve-ticket.sh process holds it (the bash side filters those too, background starts included).
    if status == "resolved" and n not in pending_resolve:
        done_reports.append(n)
if done_reports:
    headed, kept = set(), set()   # kept: landed, with the unmet clauses left open on purpose
    out, _ = module("govern::tickets_scan", tickets_file)
    for row in out.split("\n"):
        f = row.split("\t")
        if len(f) < 4:
            continue
        if f[1] == "H":
            headed.add(f[0])
        elif f[1] == "F" and f[2] == "Landed" and f[3].rstrip().endswith("the clauses above remain"):
            kept.add(f[0])
    for n in done_reports:
        if n in headed and n not in kept:
            facts["worker:" + n] = "#%s: worker reported resolved (governor/reports/%s.json) but #%s is still headed in queue/tickets.md; `npm run govern:resolve -- %s` lands it" % (n, n, n, n)

reported = set(l.strip() for l in open(keyfile, errors="ignore")) if os.path.exists(keyfile) else set()
for key, text in facts.items():
    if key in reported or any(text in l for l in feedback_lines):
        continue
    print("FACT\t%s\t%s" % (key, text))
for n in sorted(touched, key=int):
    print("TOUCHED\t%s" % n)
PY
}
scan="$(scan_transcript)"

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
# The plain facts are recorded here, before the optional checks: a run cut off below stays quiet
# about them next time. A worker fact is recorded only when shown, at the end.
printf '%s\n' "$fact_lines" | awk -F'\t' '$2 !~ /^worker:/ {print $2}' >> "$keyfile" 2>/dev/null || true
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
# Compares the working tree against the origin/main on disk (HEAD with no remote), so it names only
# a block that is gone from the working copy. Structured fields only (the heading marker): a phrase
# in Observed/Done-when text never counts. GOVERN_VALIDATION_GATE=0 drops the line.
if [ "${GOVERN_VALIDATION_GATE:-1}" != "0" ] && [ -f "$MAIN/queue/tickets.md" ]; then
  gate_out="$(
    GOVERN_WS_ROOT="$MAIN"
    export GOVERN_WS_ROOT GOVERN_TICKETS_FILE
    source "$SELF_ROOT/scripts/govern/lib/common.sh" 2>/dev/null \
      || source "$SELF_ROOT/govern/lib/common.sh" 2>/dev/null || exit 0
    command -v govern::tickets_scan >/dev/null 2>&1 || exit 0
    base_ref="HEAD"
    git -C "$MAIN" rev-parse -q --verify origin/main >/dev/null 2>&1 && base_ref="origin/main"
    base_tmp="$(mktemp)"
    trap 'rm -f "$base_tmp"' EXIT
    git -C "$MAIN" show "${base_ref}:queue/tickets.md" > "$base_tmp" 2>/dev/null || exit 0
    marked="$(govern::tickets_scan "$base_tmp" \
      | awk -F'\t' '$2 == "H" && !seen[$1]++ && $3 ~ /VALIDATION|SPIKE/ { print $1 }')"
    [ -n "$marked" ] || exit 0
    open_ids=" $(govern::ticket_numbers "$MAIN/queue/tickets.md" | tr '\n' ' ')"
    for n in $marked; do
      case "$open_ids" in (*" $n "*) continue ;; esac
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
    command -v govern::tickets_scan >/dev/null 2>&1 || exit 0
    # The checks read only the touched blocks, cut out of the queue first.
    touched_file="$(mktemp)"
    trap 'rm -f "$touched_file"' EXIT
    govern::tickets_scan "$MAIN/queue/tickets.md" \
      | awk -F'\t' -v t=",$touched_csv" "$_GOVERN_TICKET_RAW_AWK"'$1 != "" && index(t, "," $1 ",") { print raw() }' \
      > "$touched_file"
    [ -s "$touched_file" ] || exit 0
    join_ids() { sed 's/^/#/' | paste -sd, - | sed 's/,/, /g'; }
    if command -v govern::out_of_scope_tickets >/dev/null 2>&1; then
      o="$(govern::out_of_scope_tickets "$touched_file" 2>/dev/null | cut -f1 | join_ids)"
      [ -z "$o" ] || printf 'Out of scope: %s target neither a sub-repo nor the harness.\n' "$o"
    fi
    if [ "${GOVERN_VALIDATION_NUDGE:-1}" != "0" ] && command -v govern::tickets_missing_validation_doc >/dev/null 2>&1; then
      v="$(govern::tickets_missing_validation_doc "$touched_file" "$MAIN" 2>/dev/null | join_ids)"
      [ -z "$v" ] || printf 'Validation record: %s look validation-shaped and open with no .claude/shiploop/validation/ticket-<N>-*.md; /shiploop:validated <N> records a live test.\n' "$v"
    fi
  )"
  [ -z "${extra:-}" ] || reason="${reason:+$reason
}${extra}"
fi

# Every fact either was already reported or is withheld (its resolve still running): nothing new to
# say, and an empty reason must never block.
[ -n "$reason" ] || exit 0

# Record the shown worker keys, so the next Stop in this session stays silent. A worker fact
# withheld above (its resolve still running) is not recorded: it must fire on a later Stop.
[ -z "$worker_rendered" ] || printf '%s\n' "$worker_rendered" | cut -f1 >> "$keyfile" 2>/dev/null || true

python3 -c '
import json, sys
print(json.dumps({"decision": "block", "reason": sys.argv[1]}))
' "$reason" 2>/dev/null || true
exit 0
