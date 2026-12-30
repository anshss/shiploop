#!/usr/bin/env bash
# Shared by the hooks: per-session state, the payload, and the parser for what a Bash command runs.
# SOURCE this file (after lib/workspace.sh). Do NOT execute. Functions and one variable
# (SHIPLOOP_ACTIONS_PY): it sets no shell option, so a hook of any shape (a Stop guard included) can
# source it.

# session_state_dir <session_id> — print (and create) one session's private state
# directory: "$TMPDIR/shiploop-<safe_id>/". Every per-session hook marker lives
# INSIDE it (no more loose $TMPDIR/metarepo-* files accumulating forever), and the
# SessionEnd hook (worktree/session-end-cleanup.sh) removes the whole directory for
# its own session id. The id is sanitized to a safe filename component; callers that
# already hold a sanitized id (safe_id) pass it straight through.
session_state_dir() { # <session_id> -> dir
  local sid safe d
  sid="${1:-nosession}"
  safe="$(printf '%s' "$sid" | tr -c 'A-Za-z0-9._-' '_')"
  [ -n "$safe" ] || safe="nosession"
  d="${TMPDIR:-/tmp}/shiploop-$safe"
  mkdir -p "$d" 2>/dev/null || d="${TMPDIR:-/tmp}"
  printf '%s\n' "$d"
}

# govern::hook_agent_id <agent_id> <transcript_path>: who made a tool call, as a file name part, from
# the two payload fields that tell. Subagents share their session's id, so state that belongs to one
# agent's context (what it has been told) is keyed on this as well. The payload's agent_id when there
# is one, else the id in the agent's own transcript name (agent-<id>.jsonl), else `main`, the session
# itself. Always returns 0.
govern::hook_agent_id() {
  local id="${1:-}" base="${2:-}"
  base="${base##*/}"
  if [ -z "$id" ]; then
    case "$base" in agent-*.jsonl) id="${base#agent-}"; id="${id%.jsonl}" ;; esac
  fi
  printf '%s\n' "$(printf '%s' "${id:-main}" | tr -c 'A-Za-z0-9._-' '_')"
  return 0
}

# govern::hook_payload_once: read a hook's JSON payload from stdin, once, and export the fields Stop
# guards branch on: session_id, transcript_path, stop_hook_active ("true" or "false"), and
# hook_payload, the whole payload, for any other field. jq when present, else a plain text match.
# An empty or unreadable payload leaves them empty, stop_hook_active "false".
govern::hook_payload_once() {
  local f
  hook_payload="$(cat 2>/dev/null || true)"
  session_id=""; transcript_path=""; stop_hook_active="false"
  if [ -n "$hook_payload" ]; then
    if command -v jq >/dev/null 2>&1; then
      IFS=$'\x1f' read -r session_id transcript_path stop_hook_active < <(jq -r \
        '[(.session_id // "" | tostring), (.transcript_path // "" | tostring),
          (if .stop_hook_active == true then "true" else "false" end)] | join("\u001f")' \
        <<< "$hook_payload" 2>/dev/null || true) || true
    else
      for f in session_id transcript_path; do
        printf -v "$f" '%s' "$(printf '%s' "$hook_payload" | sed -n "s/.*\"$f\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" | sed -n '1p')"
      done
      case "$hook_payload" in *'"stop_hook_active":true'*|*'"stop_hook_active": true'*) stop_hook_active="true" ;; esac
    fi
  fi
  [ "$stop_hook_active" = "true" ] || stop_hook_active="false"
  export hook_payload session_id transcript_path stop_hook_active
  return 0
}

# govern::session_marker <dir> <session_id> [<hours>] [--touch]: prints `seen` when the marker
# <dir>/<session_id> exists and was written within <hours> (default 12), else `new`. Marker files
# are written by whatever tooling marks a session (a workspace's drivers, an opt-out); with
# --touch, a `new` writes the marker itself, so the next call in the same session prints `seen`
# (once per session). An empty dir or session id, or an id that is not a plain file name (a slash,
# a leading dot), is always `new` and never written. Always returns 0: branch on the word.
govern::session_marker() {
  local dir="${1:-}" sid="${2:-}" hours="${3:-12}" touch=0 f mt
  [ "${3:-}" = "--touch" ] && { touch=1; hours=12; }
  [ "${4:-}" = "--touch" ] && touch=1
  case "$hours" in ''|*[!0-9]*) hours=12 ;; esac
  if [ -z "$dir" ] || [ -z "$sid" ]; then echo new; return 0; fi
  case "$sid" in */*|.*) echo new; return 0 ;; esac
  f="${dir%/}/$sid"
  if [ -f "$f" ]; then
    # GNU stat first, then BSD; on GNU, `stat -f` prints file-system noise, hence the digit strip.
    mt="$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)"
    mt="${mt//[!0-9]/}"; [ -n "$mt" ] || mt=0
    if [ $(( $(date +%s) - mt )) -le $(( hours * 3600 )) ]; then echo seen; return 0; fi
  fi
  if [ "$touch" = 1 ]; then
    mkdir -p "$dir" 2>/dev/null && : > "$f" 2>/dev/null
  fi
  echo new
  return 0
}

# SHIPLOOP_ACTIONS_PY: Python source that defines action_segments(cmd) -> [(text, masked), ...], one
# pair per command a Bash tool call runs. Prepend it to a hook's own code:
#   python3 -c "$SHIPLOOP_ACTIONS_PY"'
#   for text, masked in action_segments(cmd): ...'
# text is the command with leading `cd <dir>`, VAR=value and shell keywords dropped and whitespace
# collapsed; masked is the same with quoted text, escapes and $(...) blanked to underscores, so a
# word that is only mentioned in a string is not in it. A command inside $(...), also within double
# quotes, is a pair of its own. Left out: comments, here-document bodies, loop and case headers, and
# programs that only search, print or test (SEARCHERS), which mention an action without doing it.
# `cat` with a redirect writes a file, so it stays. What follows `<<WORD` in the same command is
# dropped too; the commands after it, on that line or after the body, are read as usual.
# `read -d ""` returns 1 at the end of the text, hence `|| true`.
IFS= read -r -d '' SHIPLOOP_ACTIONS_PY <<'ACTIONS_PY' || true
import re
SEARCHERS = {"grep", "rg", "egrep", "fgrep", "echo", "printf", "cat", "sed", "awk", "wc", "head",
             "tail", "ls", "find", "comm", "diff", "sort", "uniq", "jq", "command", "test", "[", "[["}
KEYWORDS = {"do", "then", "else", "elif", "if", "while", "until", "time", "{", "}", "!", "command"}
HEADERS = {"for", "done", "fi", "esac", "case", "select", "function"}


class _Commands:
    """One left-to-right pass over a command line. A level is the command line itself or the inside
    of one $(...); each level cuts its own commands and appends them to the shared list."""

    def __init__(self, src):
        self.s, self.i, self.out, self.bodies = src, 0, [], []

    def raw(self, start):  # the text from start to here, with here-document bodies blanked
        t = self.s[start:self.i]
        for a, b in self.bodies:
            if a >= start:
                t = t[:a - start] + " " * (b - a) + t[b - start:]
        return t

    def single(self, ansi=False):  # at the opening quote; ansi: $'...', where \' does not close
        s, n = self.s, len(self.s)
        self.i += 1
        while self.i < n and s[self.i] != "'":
            self.i += 2 if ansi and s[self.i] == "\\" else 1
        self.i = min(self.i + 1, n)

    def double(self):  # at the opening quote
        s, n = self.s, len(self.s)
        self.i += 1
        while self.i < n and s[self.i] != '"':
            if s[self.i] == "\\":
                self.i += 2
            elif s.startswith("$(", self.i):
                self.subst()
            else:
                self.i += 1
        self.i = min(self.i + 1, n)

    def balanced(self):  # at an opening parenthesis whose contents are not commands
        s, n, depth = self.s, len(self.s), 0
        while self.i < n:
            c = s[self.i]
            if c == "'":
                self.single()
                continue
            if c == '"':
                self.double()
                continue
            if s.startswith("$(", self.i) and not s.startswith("$((", self.i):
                self.subst()
                continue
            self.i += 2 if c == "\\" else 1
            depth += (c == "(") - (c == ")")
            if depth == 0:
                break
        self.i = min(self.i, n)

    def subst(self):  # at $(
        if self.s.startswith("$((", self.i):
            self.i += 1
            self.balanced()
        else:
            self.i += 2
            self.level(True)

    def heredoc_word(self):  # past the <<: the delimiter with its quotes removed
        s, n = self.s, len(self.s)
        while self.i < n and s[self.i] in " \t":
            self.i += 1
        word = ""
        while self.i < n and s[self.i] not in " \t\n;&|<>()":
            c = s[self.i]
            if c in "'\"":
                end = s.find(c, self.i + 1)
                end = n if end < 0 else end
                word += s[self.i + 1:end]
                self.i = end + 1
            else:
                if c != "\\":
                    word += c
                self.i += 1
        self.i = min(self.i, n)
        return word

    def heredoc_body(self, word, tabs, nested):  # at the start of the body's first line
        s, n = self.s, len(self.s)
        while self.i < n:
            end = s.find("\n", self.i)
            end = n if end < 0 else end
            line = s[self.i:end]
            bare = line.lstrip("\t") if tabs else line
            if bare == word:
                self.i = min(end + 1, n)
                return
            if nested and bare.startswith(word + ")"):  # `EOF)`: the closing ) ends the body too
                self.i += len(line) - len(bare) + len(word)
                return
            self.i = min(end + 1, n)

    def level(self, nested):
        s, n = self.s, len(self.s)
        text, mask, bodies = [], [], []
        dropping, parens = False, 0

        def put(t, m):
            if not dropping:
                text.append(t)
                mask.append(m)

        def cut(keep=True):
            if keep:
                self.emit("".join(text), "".join(mask))
            del text[:], mask[:]

        while self.i < n:
            start, c = self.i, s[self.i]
            prev = s[start - 1] if start else "\n"
            if c == "\\":
                self.i = min(start + 2, n)
                if s[start:self.i] == "\\\n":  # a continued line is one command
                    put(" ", " ")
                else:
                    put(self.raw(start), "_" * (self.i - start))
            elif c in "'\"" or s.startswith("$'", start):
                if c == "$":
                    self.i += 1
                if c == '"':
                    self.double()
                else:
                    self.single(c == "$")
                put(self.raw(start), "_" * (self.i - start))
            elif s.startswith("$(", start):
                self.subst()
                put(self.raw(start), "_" * (self.i - start))
            elif c == "#" and prev in " \t\n;&|()":
                end = s.find("\n", start)
                self.i = n if end < 0 else end
            elif s.startswith("<<<", start):
                self.i += 3
                put("<<<", "<<<")
            elif s.startswith("<<", start):
                self.i += 2
                tabs = s.startswith("-", self.i)
                self.i += tabs
                word = self.heredoc_word()
                if word:
                    bodies.append((word, tabs))
                    dropping = True
            elif c == "(" and (prev == "=" or s.startswith("((", start)):  # an array, or arithmetic
                self.balanced()
                put(self.raw(start), "_" * (self.i - start))
            elif c == ")" and parens == 0:
                self.i += 1
                cut(nested)  # closes this $(...); elsewhere it ends a case pattern, not a command
                dropping = False
                if nested:
                    return
            elif c in ";|\n()" or (c == "&" and prev not in "<>" and not s.startswith("&>", start)):
                self.i += 1
                parens += (c == "(") - (c == ")")
                cut()
                dropping = False
                if c == "\n":
                    for word, tabs in bodies:
                        at = self.i
                        self.heredoc_body(word, tabs, nested)
                        self.bodies.append((at, self.i))
                    bodies = []
            else:
                self.i += 1
                put(c, c)
        cut()

    def emit(self, text, mask):
        words = list(re.finditer(r"\S+", mask))
        while words:
            w = words[0].group(0)
            if w == "cd":
                return
            if w in KEYWORDS or re.match(r"[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=", w):
                words.pop(0)
            else:
                break
        if not words or words[0].group(0) in HEADERS:
            return
        at = words[0].start()
        text, mask = text[at:], mask[at:]
        prog = text[:len(words[0].group(0))].strip("'\"\\").rsplit("/", 1)[-1]
        if prog in SEARCHERS and not (prog == "cat" and re.search(r">\s*[^&\s>]", mask)):
            return
        self.out.append((" ".join(text.split()), " ".join(mask.split())))


def action_segments(cmd):
    p = _Commands(cmd)
    p.level(False)
    return p.out
ACTIONS_PY
