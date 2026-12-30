#!/usr/bin/env bash
# PreToolUse(Read|Edit|Write|MultiEdit|NotebookEdit) hook: deliver the CLAUDE.md files of a worktree
# that Claude Code does not load itself.
#
# Claude Code loads a directory's CLAUDE.md when a file in that directory is read or edited, but only
# for directories under the launch directory. A worktree base inside the workspace root is covered.
# A base outside it is not: no sub-repo or directory CLAUDE.md loads for a file under it, so every
# edit made there, by the driver or by a worker, would run without the rules of the code it changes.
# This hook closes that gap: for a file under the worktree base it walks from the file's directory
# up to the worktree's meta root and emits, top-down, each CLAUDE.md on that path that this agent
# (the session itself, or one subagent in it: each has its own context) has not had yet.
#
# What it does not do
#   * A file under $CLAUDE_PROJECT_DIR is never served: Claude Code loads those itself, and a session
#     launched inside a worktree would otherwise be served twice.
#   * The meta root's own CLAUDE.md (<base>/<name>/CLAUDE.md) is never emitted: it duplicates the
#     root file the session already loaded.
#   * A file read only through Bash inside a worktree (cat, sed, grep) is not seen: this hook runs on
#     the file tools, not on shell commands.
#
# Delivery
#   Each CLAUDE.md is emitted as additionalContext headed `Contents of <path> (worktree copy; Claude
#   Code does not load this path itself):`. It is stamped per session id, agent id,
#   repo-relative path and content hash, so a branch that changed the file emits it again and an
#   unchanged one never twice. After a compaction rules-rearm.sh removes the session's own stamps,
#   since the text went with the old context. Stamps live in the session's state dir
#   (lib/session-state.sh), which SessionEnd removes.
#   A file over 9,500 chars is emitted as its path plus an instruction to read it, and the total text
#   of one call stays under 10,000 chars (the limit above which a hook string reaches the model only
#   as a file path and a short preview): once a file would not fit, it and the rest of the chain
#   become path lines.
#
# Never blocks; always exits 0; silent when nothing applies.
#   GOVERN_CMD_STATE_DIR=     where the stamps go instead of the session's state dir
#   GOVERN_RULES_STATE_DIR=   the same for this hook and rules-on-touch.sh together (tests); the
#                             name above wins here
set -u

payload="$(cat 2>/dev/null || true)"
[ -n "$payload" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# lib/session-state.sh sits beside hooks/ in the plugin, in the lib/ next to this file in a
# workspace's scripts/.
_cot_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_cot_lib="$_cot_dir/../lib/session-state.sh"
[ -f "$_cot_lib" ] || _cot_lib="$_cot_dir/lib/session-state.sh"

out="$(printf '%s' "$payload" | GOVERN_CMD_STATE_DIR="${GOVERN_CMD_STATE_DIR:-${GOVERN_RULES_STATE_DIR:-}}" \
  SHIPLOOP_STATE_LIB="$_cot_lib" python3 -c '
import sys, os, json, hashlib, subprocess

try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
ti = d.get("tool_input") or {}
fp = ti.get("file_path") or ti.get("notebook_path") or ""
if not isinstance(fp, str) or not os.path.isabs(fp):
    sys.exit(0)
fp = os.path.normpath(fp)

def under(p, base):
    base = base.rstrip("/")
    return p == base or p.startswith(base + "/")

def variants(p):
    r = os.path.realpath(p)
    return [p] if p == r else [p, r]

proj = os.environ.get("CLAUDE_PROJECT_DIR", "")
if proj:
    pv = variants(proj)
    if any(under(f, q) for f in variants(fp) for q in pv):
        sys.exit(0)

ws = os.environ.get("GOVERN_WS_ROOT") or proj
if not ws:
    sys.exit(0)
wsh = os.path.join(ws, "scripts", "lib", "workspace.sh")
wtb = ""
if os.path.isfile(wsh):
    try:
        wtb = subprocess.run(
            ["bash", "-c", ". \"$1\" >/dev/null 2>&1; printf %s \"${WORKTREE_BASE:-}\"", "_", wsh],
            capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        wtb = ""
if not wtb or "__" in wtb:
    wtb = os.environ.get("WORKTREE_BASE", "")
if not wtb:
    sys.exit(0)
wtb = os.path.normpath(wtb)

# The file may be named through a symlinked spelling of the base; use whichever spelling matches.
base = None
for f in variants(fp):
    for b in variants(wtb):
        if under(f, b):
            fp, base = f, b
            break
    if base:
        break
if not base:
    sys.exit(0)

rest = fp[len(base.rstrip("/")) + 1:]
name, _, inner = rest.partition("/")
if not name or not inner:
    sys.exit(0)
meta = os.path.join(base, name)

# CLAUDE.md files on the path, top-down, the meta root excluded.
chain = []
dirs = []
cur = os.path.dirname(fp)
while cur != meta and under(cur, meta):
    dirs.append(cur)
    cur = os.path.dirname(cur)
for dd in reversed(dirs):
    c = os.path.join(dd, "CLAUDE.md")
    if os.path.isfile(c):
        chain.append((dd, c))
if not chain:
    sys.exit(0)

sid = "".join(ch if ch.isalnum() or ch in "._-" else "_" for ch in (d.get("session_id") or "")) or "nosession"
# The two shared helpers say who is calling and where the session keeps its state; one shell, and
# only for a call that has something to deliver.
agent = state = ""
try:
    agent, state = subprocess.run(
        ["bash", "-c", ". \"$1\" && govern::hook_agent_id \"$2\" \"$3\" && session_state_dir \"$4\"",
         "_", os.environ.get("SHIPLOOP_STATE_LIB", ""), str(d.get("agent_id") or ""),
         str(d.get("transcript_path") or ""), sid],
        capture_output=True, text=True, timeout=5).stdout.split("\n")[:2]
except Exception:
    pass
agent = agent or "main"
state = os.environ.get("GOVERN_CMD_STATE_DIR") or state or os.environ.get("TMPDIR") or "/tmp"
try:
    os.makedirs(state, exist_ok=True)
except OSError:
    pass

LIMIT, PER_FILE = 9900, 9500
parts, used = [], 0
for dd, c in chain:
    try:
        text = open(c, encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    if not text.strip():
        continue
    rel = os.path.relpath(c, meta)
    stamp = os.path.join(state, "shiploop-claudemd-on-touch-%s@%s@%s-%s" % (
        sid, agent, hashlib.sha1(rel.encode()).hexdigest()[:16], hashlib.sha1(text.encode("utf-8", "replace")).hexdigest()[:16]))
    if os.path.exists(stamp):
        continue
    full = "Contents of %s (worktree copy; Claude Code does not load this path itself):\n\n%s" % (c, text.rstrip("\n"))
    if len(text) <= PER_FILE and used + len(full) + 2 <= LIMIT:
        piece = full
    else:
        piece = "%s (worktree copy, %d chars; Claude Code does not load this path itself). Read this file before editing under %s: it holds that directory'"'"'s rules." % (c, len(text), dd)
    try:
        open(stamp, "w").close()
    except OSError:
        pass
    parts.append(piece)
    used += len(piece) + 2
if not parts:
    sys.exit(0)
print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": "\n\n".join(parts)}}))
' 2>/dev/null || true)"

[ -n "$out" ] && printf '%s\n' "$out"
exit 0
