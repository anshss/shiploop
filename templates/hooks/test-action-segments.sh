#!/usr/bin/env bash
# action_segments (SHIPLOOP_ACTIONS_PY in lib/session-state.sh): which commands a Bash tool call runs.
# Every hook that asks "did this call run X" matches against it, so a command it misses is an action
# no hook sees, and text it wrongly reports is a hook firing on a mention.
#
# Self-contained: no assert.sh, no scaffolded workspace. Exit 77 = SKIP.
# Run: bash templates/hooks/test-action-segments.sh
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$DIR/../lib/session-state.sh"
[ -f "$LIB" ] || { echo "SKIP: lib/session-state.sh not found"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 required"; exit 77; }
# Sourced under -euo pipefail on purpose: a hook with any shell options must survive it.
source "$LIB"

python3 -c "$SHIPLOOP_ACTIONS_PY"'
import sys
fails = 0
def check(name, cmd, want, masked=None):
    global fails
    got = action_segments(cmd)
    ok = [t for t, _ in got] == want and (masked is None or [m for _, m in got] == masked)
    fails += not ok
    print("  %s  %s%s" % ("PASS" if ok else "FAIL", name, "" if ok else "\n        got  %r\n        want %r %r" % (got, want, masked)))

q = chr(39)
check("a leading cd", "cd x && gh pr create", ["gh pr create"])
check("a leading assignment", "VAR=1 npm run dev", ["npm run dev"])
check("a quoted assignment with a space", "VAR=\"a b\" git push", ["git push"])
check("a quoted directory with a space", "cd \"a b\" && git push", ["git push"])
check("shell keywords", "if ! git push; then gh pr view; fi", ["git push", "gh pr view"])
check("a loop body, not its header", "for p in git gh; do git push $p; done", ["git push $p"])
check("a case arm, not its pattern", "case $x in git) npm test ;; esac", ["npm test"])
check("a subshell", "(cd x; git push) || true", ["git push", "true"])
check("a background command", "npm run dev & git push", ["npm run dev", "git push"])
check("a redirect is not a separator", "npm test >out 2>&1", ["npm test >out 2>&1"])
check("a continued line is one command", "gh pr create \\\n  --title x", ["gh pr create --title x"])
check("a searcher is left out", "grep -rn govern:resolve . | wc -l; sed -n 1,4p file-ticket.sh", [])
check("a comment, apostrophe and all", "# don" + q + "t git push\ngit status", ["git status"])

check("quoted text is not in masked", "git commit -m \"see gh pr 4\"",
      ["git commit -m \"see gh pr 4\""], ["git commit -m _____________"])
check("single quotes too", "npm run x -- " + q + "a; gh pr b" + q,
      ["npm run x -- " + q + "a; gh pr b" + q], ["npm run x -- ____________"])
check("an escaped quote does not close the string", "git commit -m \"a \\\" ; gh pr\"",
      ["git commit -m \"a \\\" ; gh pr\""], ["git commit -m ______________"])

check("inside $(...)", "url=$(gh pr create --fill)", ["gh pr create --fill"])
check("inside $(...) in double quotes", "echo \"made $(cd x && gh pr create)\"", ["gh pr create"])
check("nested $(...)", "echo \"$(basename \"$(git push)\")\"", ["git push", "basename \"$(git push)\""])
check("not inside $(...) in single quotes", "echo " + q + "$(git push)" + q, [])
check("arithmetic is not a command", "x=$((1 << 2)); git push", ["git push"])
check("an array is not a command", "a=(git push); npm test", ["npm test"])

check("after a here-document", "cat > f <<EOF\ngh pr create\nEOF\ngit push", ["cat > f", "git push"])
check("on the line that opens one", "python3 - <<" + q + "PY" + q + " && git push\ngh pr edit\nPY\nnpm test",
      ["python3 -", "git push", "npm test"])
check("a tab-indented delimiter", "cat <<-EOF\n\tgit push\n\tEOF\nnpm test", ["npm test"])
check("two on one line", "cat <<A; cat <<B\ngit a\nA\ngit b\nB\nnpm test", ["npm test"])
check("a here-string is not one", "npm test <<< x\ngit push", ["npm test <<< x", "git push"])
for close in ("EOF\n)", "EOF)"):
    check("a commit message from one, closed by %r" % close,
          "git commit -m \"$(cat <<" + q + "EOF" + q + "\ndon" + q + "t gh pr edit\n" + close + "\" && git push",
          ["git commit -m \"$(cat <<" + q + "EOF" + q + " )\"", "git push"])
check("an unterminated one ends at the end", "git push <<EOF\ngh pr", ["git push"])
for bad in ("", "\"", q, "$(", "((", "<<", "\\", "a=(", "$(\"$("):
    action_segments(bad)
print("  PASS  broken input never raises")
sys.exit(1 if fails else 0)
'
echo "all passed"
