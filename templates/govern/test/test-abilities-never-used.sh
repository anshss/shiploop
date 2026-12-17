#!/usr/bin/env bash
# lib/abilities.sh (doctor's "abilities never used"): a workspace's own scripts, skills and commands
# that nothing calls and no session transcript shows in use.
#
# Contract:
#   1. Listed: a script nothing names, a script only its own file names, a script that a transcript
#      shows only in a directory listing (not run), a skill nothing names or calls, a command whose
#      only mention is a code path (`./flows`).
#   2. Not listed: a script an npm script, another script, CLAUDE.md or a git hook names; a module
#      imported by its name without the extension; a script a session ran (a Bash tool call); a skill
#      named in CLAUDE.md or called by the Skill tool; a command typed as a slash command.
#   3. Never considered: shiploop's config and bootstrap files, the files shiploop calls by convention,
#      tests and data, a copy of a plugin mechanism file, a plugin command's copy.
#   4. A workspace with no abilities of its own prints nothing.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
LIB="$DIR/../../lib/abilities.sh"
[ -f "$LIB" ] || { echo "SKIP: lib/abilities.sh not found beside this suite"; exit 77; }
# shellcheck source=/dev/null
source "$LIB"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
W="$T/ws"; P="$T/plugin"; PROJ="$T/projects"
mkdir -p "$W/scripts/lib" "$W/scripts/data" "$W/.claude/skills" "$W/.claude/commands" "$W/.githooks" \
         "$P/templates/hooks" "$P/commands" "$PROJ"
sh() { printf '#!/usr/bin/env bash\n%s\n' "${2:-true}" > "$W/scripts/$1"; chmod +x "$W/scripts/$1"; }

sh orphan.sh
sh selfref.sh 'echo "usage: selfref.sh <x>"'
sh listed.sh
sh by-npm.sh
sh by-script.sh
sh caller.sh 'bash "$(dirname "$0")/by-script.sh"'
sh by-doc.sh
sh by-githook.sh
sh ran.sh
printf 'export const x = 1;\n' > "$W/scripts/mod.ts"
printf "import { x } from './mod';\nconsole.log(x);\n" > "$W/scripts/user.ts"
printf '{"scripts":{"a":"bash scripts/by-npm.sh","u":"tsx scripts/user.ts","c":"bash scripts/caller.sh"}}\n' > "$W/package.json"
printf '# ws\nRun `scripts/by-doc.sh` to rebuild. The mentioned skill helps.\n' > "$W/CLAUDE.md"
printf '#!/usr/bin/env bash\nbash scripts/by-githook.sh\n' > "$W/.githooks/pre-push"
# 3. never considered
printf 'META_NAME=x\n' > "$W/scripts/lib/workspace.sh"
sh lib/hub-resolve.sh; sh lib/worktree-bootstrap.sh; sh rules-on-touch.local.sh; sh test-thing.sh; sh data/seed.sh
sh copied-hook.sh; printf 'x\n' > "$P/templates/hooks/copied-hook.sh"
# skills and commands
for s in lonely mentioned called; do mkdir -p "$W/.claude/skills/$s"; printf -- '---\nname: %s\ndescription: x\n---\n' "$s" > "$W/.claude/skills/$s/SKILL.md"; done
printf 'Use /flows to list flows.\n' > "$W/.claude/commands/flows.md"
printf 'typed\n' > "$W/.claude/commands/typed.md"
printf 'validated\n' > "$W/.claude/commands/validated.md"; printf 'plugin copy\n' > "$P/commands/validated.md"
printf "import { FLOWS } from './flows';\n" > "$W/scripts/flows-runner.ts"
printf '{"scripts":{"a":"bash scripts/by-npm.sh","u":"tsx scripts/user.ts","c":"bash scripts/caller.sh","f":"tsx scripts/flows-runner.ts"}}\n' > "$W/package.json"

# Transcripts: one session ran ran.sh, listed listed.sh in an ls output, called a skill, typed a command.
enc="$(printf '%s' "$W" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$PROJ/$enc"
python3 - "$PROJ/$enc/s1.jsonl" <<'PY'
import json, sys
lines = [
  {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "bash scripts/ran.sh --now"}}]}},
  {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t2", "name": "Bash", "input": {"command": "ls scripts"}}]}},
  {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t2", "content": "listed.sh\norphan.sh\nran.sh"}]}},
  {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "t3", "name": "Skill", "input": {"skill": "called"}}]}},
  {"type": "user", "message": {"content": "<command-name>/typed</command-name>"}},
]
with open(sys.argv[1], "w") as f:
    for l in lines:
        f.write(json.dumps(l, separators=(",", ":")) + "\n")
PY

out="$(shiploop_never_used "$W" "$P" "$PROJ")"
# 1.
for want in "script	scripts/orphan.sh" "script	scripts/selfref.sh" "script	scripts/listed.sh" \
            "skill	.claude/skills/lonely" "command	.claude/commands/flows.md"; do
  assert_contains "$out" "$want" "1. listed: ${want#*	}"
done
# 2./3.
for gone in by-npm.sh by-script.sh by-doc.sh by-githook.sh caller.sh mod.ts ran.sh skills/mentioned skills/called \
            commands/typed workspace.sh hub-resolve.sh worktree-bootstrap.sh rules-on-touch.local.sh test-thing.sh \
            data/seed.sh copied-hook.sh commands/validated; do
  assert_not_contains "$out" "$gone" "2./3. not listed: $gone"
done
assert_eq "$(printf '%s\n' "$out" | grep -c .)" "5" "1. exactly the five never-used abilities"

# Without perl the scan falls back to grep, which reads a name anywhere on a line: never a false
# listing, only a missed one (listed.sh then counts as seen).
if command -v perl >/dev/null 2>&1; then
  out2="$(PATH="$T/noperl:/usr/bin:/bin" bash -c 'mkdir -p "$1/noperl"; for t in sed awk grep find xargs sort cut tr cmp cp mkdir dirname head wc mktemp basename ls cat rm printf; do p="$(command -v $t)"; [ -n "$p" ] && ln -sf "$p" "$1/noperl/$t"; done; PATH="$1/noperl"; source "$2"; shiploop_never_used "$3" "$4" "$5"' _ "$T" "$LIB" "$W" "$P" "$PROJ" 2>/dev/null)"
  assert_contains "$out2" "scripts/selfref.sh" "fallback: the grep scan still lists what nothing names and no transcript shows"
  assert_not_contains "$out2" "scripts/orphan.sh" "fallback: a name a listing printed counts as seen (a missed listing, never a false one)"
fi

# 4.
E="$T/empty"; mkdir -p "$E/scripts/lib"; printf 'x\n' > "$E/scripts/lib/workspace.sh"
assert_eq "$(shiploop_never_used "$E" "$P" "$PROJ")" "" "4. a workspace with no abilities of its own prints nothing"

assert_done
