#!/usr/bin/env bash
# SessionStart + PostToolUse(Bash|Edit|Write|MultiEdit) hook: the ability habit's mechanism.
#
# The habit (seeded into CLAUDE.md): a need met twice becomes a script, a skill or a scoped rule,
# and a recurring mistake becomes a rule. This hook notices a repeat while a session works and adds
# ONE suggestion to the session's context, so the session can offer the user that ability. It never
# blocks, never writes anything into the workspace, and says at most one thing per session.
#
# What counts as a repeat, read from the tool call's own structured input (the payload's
# tool_input), never from conversation text:
#   * the same Bash command, whitespace-normalized, run SHIPLOOP_ABILITY_REPEAT times (default 3).
#     A command that already is a one-word entry point (`npm run x`, `make x`, `bash scripts/x.sh`,
#     `./x`), a plain git porcelain call, or anything under three words is not counted: it is either
#     already an ability or too small to be one. A leading `cd <dir> &&` is set aside for that test.
#   * the same file edited SHIPLOOP_ABILITY_EDITS times (default 6). Markdown and the workspace's
#     own knowledge files (CLAUDE.md, learnings.md, queue/, .claude/) are not counted: editing those
#     is the habit at work, not a sign of a missing rule.
# The counts live in the session's private state dir (lib/session-state.sh), which the SessionEnd
# hook removes.
#
# At SessionStart it says one line, once per install: the first session after setup is asked to
# offer the user one repeated action turned into a script or skill. scaffold.sh leaves a marker for
# that in the workspace's git dir (.git/shiploop-first-session); this hook removes it when it speaks,
# so a workspace scaffolded before the marker existed never hears it.
#
# Silent inside a subagent or a worker (an `agent_id` in the payload, a transcript under
# .../subagents/, or GOVERN_RUN set): the advisor session decides what becomes an ability.
# Component switch: SHIPLOOP_ABILITY_HABIT=0 (lib/profile.sh), on in both profiles.
#
# Output contract: SessionStart prints plain text (added to context); PostToolUse prints
# {"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"..."}}. Always exit 0.
set -uo pipefail

[ "${SHIPLOOP_ABILITY_HABIT:-1}" = "0" ] && exit 0
[ -n "${GOVERN_RUN:-}" ] && exit 0
command -v python3 >/dev/null 2>&1 || exit 0

payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0

{
  IFS= read -r event
  IFS= read -r session_id
  IFS= read -r agent_id
  IFS= read -r transcript_path
  IFS= read -r tool_name
  IFS= read -r command
  IFS= read -r file_path
} < <(printf '%s' "$payload" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = d.get("tool_input") or {}
def s(v):
    return "" if v is None else " ".join(str(v).split())
for v in (d.get("hook_event_name"), d.get("session_id"), d.get("agent_id"), d.get("transcript_path"),
          d.get("tool_name"), ti.get("command"), ti.get("file_path") or ti.get("notebook_path")):
    print(s(v))
' 2>/dev/null)
event="${event:-}"; session_id="${session_id:-}"; agent_id="${agent_id:-}"
transcript_path="${transcript_path:-}"; tool_name="${tool_name:-}"
command="${command:-}"; file_path="${file_path:-}"

[ -n "$agent_id" ] && exit 0
case "$transcript_path" in */subagents/*) exit 0 ;; esac

# The workspace: GOVERN_WS_ROOT, which the hook runner (lib/hub-resolve.sh) exports.
WS="${GOVERN_WS_ROOT:-}"

if [ "$event" = "SessionStart" ]; then
  marker="$WS/.git/shiploop-first-session"
  [ -n "$WS" ] && [ -f "$marker" ] || exit 0
  rm -f "$marker" 2>/dev/null || exit 0
  printf '%s\n' "[ABILITY] First session with shiploop in this workspace. Once the user's first request is handled, ask which action they repeat most by hand and offer to turn one into a script or a skill. Offer it once."
  exit 0
fi

[ "$event" = "PostToolUse" ] || exit 0

# shellcheck source=../lib/session-state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/session-state.sh" 2>/dev/null \
  || source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/scripts/lib/session-state.sh" 2>/dev/null \
  || session_state_dir() { local d; d="${TMPDIR:-/tmp}/shiploop-$(printf '%s' "${1:-nosession}" | tr -c 'A-Za-z0-9._-' '_')"; mkdir -p "$d" 2>/dev/null; printf '%s\n' "$d"; }
state="$(session_state_dir "${session_id:-nosession}")"
[ -n "$state" ] || exit 0
[ -f "$state/ability-habit-said" ] && exit 0

emit() { # <text>
  : > "$state/ability-habit-said" 2>/dev/null || true
  python3 -c '
import json, sys
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": sys.argv[1]}}))
' "$1" 2>/dev/null || true
}

count_of() { # <ledger> <key> -> how many times <key> is recorded
  local n
  n="$(grep -cxF -- "$2" "$1" 2>/dev/null)" || n=0
  printf '%s' "${n:-0}"
}

case "$tool_name" in
  Bash)
    cmd="$command"
    [ -n "$cmd" ] || exit 0
    # Already an entry point, too small, or plain git porcelain: not counted. Where the command runs
    # does not change what it is, so a leading `cd <dir> &&` is left out of the test.
    core="$cmd"
    cd_re='^cd [^&;|]+&& *(.*)$'
    while [[ "$core" =~ $cd_re ]]; do core="${BASH_REMATCH[1]}"; done
    set -f; set -- $core; set +f
    [ "$#" -ge 3 ] || exit 0
    case "$1" in
      npm|pnpm|yarn|bun)
        case "${2:-}" in run|test|start|exec|x|dlx) exit 0 ;; esac ;;
      make|just|task|bash|sh|zsh|node|python|python3|deno|ruby|tsx|ts-node|npx)
        case "$1:${2:-}" in
          bash:-c|sh:-c|zsh:-c|python:-c|python3:-c|node:-e) ;;
          *) exit 0 ;;
        esac ;;
      ./*|scripts/*|*/scripts/*|bin/*|./bin/*) exit 0 ;;
      git)
        case "$core" in *'|'*|*'&&'*|*';'*) ;; *) exit 0 ;; esac ;;
    esac
    case "$cmd" in *hub-resolve.sh*) exit 0 ;; esac
    ledger="$state/ability-habit-commands"
    printf '%s\n' "$cmd" >> "$ledger" 2>/dev/null || exit 0
    n="$(count_of "$ledger" "$cmd")"
    limit="${SHIPLOOP_ABILITY_REPEAT:-3}"
    case "$limit" in (''|*[!0-9]*) limit=3 ;; esac
    [ "$n" -ge "$limit" ] || exit 0
    shown="$cmd"
    [ "${#shown}" -le 160 ] || shown="${shown:0:157}..."
    emit "[ABILITY] This command has run $n times this session: \`$shown\`. If it meets a need that will come back, offer the user to make it an ability: a script (scripts/<name>.sh with an npm script), a skill (.claude/skills/<name>/SKILL.md), or a scoped rule (.claude/rules/<topic>.md with paths:). Offer once; if it is a one-off, say nothing."
    ;;
  Edit|Write|MultiEdit|NotebookEdit)
    f="$file_path"
    [ -n "$f" ] || exit 0
    case "$f" in
      *.md|*.mdx|*/CLAUDE.md|*/learnings.md|*/queue/*|*/.claude/*|*/.shiploop/*) exit 0 ;;
    esac
    ledger="$state/ability-habit-edits"
    printf '%s\n' "$f" >> "$ledger" 2>/dev/null || exit 0
    n="$(count_of "$ledger" "$f")"
    limit="${SHIPLOOP_ABILITY_EDITS:-6}"
    case "$limit" in (''|*[!0-9]*) limit=6 ;; esac
    [ "$n" -ge "$limit" ] || exit 0
    emit "[ABILITY] $(basename "$f") has been edited $n times this session. If those edits keep correcting the same kind of mistake, offer the user a scoped rule (.claude/rules/<topic>.md whose paths: match this file) or a CLAUDE.md line, so it stops recurring. If it is ordinary iteration, say nothing."
    ;;
esac
exit 0
