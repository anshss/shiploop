#!/usr/bin/env bash
# Native path rules (templates/rules/shiploop-*.md) and the rules-on-touch hook.
#
# Contract:
#   1. Each native rule carries `paths:` frontmatter and the same imperatives as the rules-on-touch
#      pack it replaces in a thin install (the pack's text minus its [RULES/x] header line), so the
#      two deliveries never drift apart.
#   2. With rules-on-touch on, a path pack whose native copy sits in the workspace's .claude/rules/
#      is left to Claude Code: editing a matching file adds nothing from the hook.
#   3. Without the native copy (every workspace scaffolded before them), the hook still delivers
#      the path pack, and a command pack (git) is delivered either way.
#
# Self-contained: no assert.sh. Exit 77 = SKIP.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$DIR/rules-on-touch.sh"
RULES="$DIR/../rules"
[ -f "$HOOK" ] && [ -d "$RULES" ] || { echo "SKIP: rules-on-touch.sh or templates/rules not found"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required by the hook under test"; exit 77; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL  %s\n' "$1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GOVERN_RULES_STATE_DIR="$T/state"
unset GOVERN_RULES_ON_TOUCH GOVERN_RULES_ON_TOUCH_PACKS GOVERN_RULES_LOCAL

# 1.
for f in "$RULES"/shiploop-*.md; do
  pack="$(basename "$f" .md)"; pack="${pack#shiploop-}"
  [ "$(sed -n '1p' "$f")" = "---" ] && [ "$(sed -n '2p' "$f")" = "paths:" ] \
    && ok "1. $pack: paths: frontmatter" || bad "1. $pack: paths: frontmatter"
  want="$(awk -v p="$pack" '$0 ~ "^    " p "\\) cat <<.EOF.$" { on = 1; skip = 1; next } on && /^EOF$/ { exit } on { if (skip) { skip = 0; next } print }' "$HOOK")"
  got="$(awk 'fm < 2 { if ($0 == "---") fm++; next } /^# / { next } { print }' "$f" | sed '/./,$!d')"
  [ -n "$want" ] && [ "$want" = "$got" ] && ok "1. $pack: the native rule's text is the pack's" \
    || bad "1. $pack: the native rule's text is the pack's (want: ${want:0:80} / got: ${got:0:80})"
done

# A fixture workspace the hook is served for (the runner exports these two).
WS="$T/ws"; mkdir -p "$WS/scripts/lib" "$WS/.claude/rules"
: > "$WS/scripts/lib/workspace.sh"
call() { # <tool> <file_path|command> <session>
  python3 -c '
import json, sys
t, v, s = sys.argv[1:4]
ti = {"command": v} if t == "Bash" else {"file_path": v}
print(json.dumps({"tool_name": t, "session_id": s, "tool_input": ti}))' "$1" "$2" "$3" \
    | SHIPLOOP_PLUGIN_ROOT="$DIR/.." GOVERN_WS_ROOT="$WS" bash "$HOOK" 2>/dev/null
}

# 3. (no native copies yet)
o="$(call Edit "$WS/tools/build.sh" s1)"
case "$o" in *"[RULES/shell]"*) ok "3. no native copy: the hook delivers the shell pack" ;; *) bad "3. no native copy: the hook delivers the shell pack (got: ${o:0:120})" ;; esac

# 2.
cp "$RULES"/shiploop-*.md "$WS/.claude/rules/"
o="$(call Edit "$WS/tools/build.sh" s2)"
[ -z "$o" ] && ok "2. native copy present: editing a .sh adds nothing from the hook" || bad "2. native copy present: editing a .sh adds nothing from the hook (got: ${o:0:120})"
o="$(call Write "$WS/queue/tickets.md" s2)"
[ -z "$o" ] && ok "2. native copy present: the worklist pack is left to Claude Code" || bad "2. native copy present: the worklist pack is left to Claude Code (got: ${o:0:120})"
o="$(call Bash "git push origin main" s2)"
case "$o" in *"[RULES/git]"*) ok "3. a command pack is delivered either way" ;; *) bad "3. a command pack is delivered either way (got: ${o:0:120})" ;; esac

echo
echo "native-rules: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
