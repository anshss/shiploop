#!/usr/bin/env bash
# Guard: Claude Code substitutes `$0`, `$1`, ... in a skill or command body with the invocation's
# arguments, so an unescaped `$<digit>` inside an awk or shell snippet in a body silently turns into
# the operator's argument words (or stays literal when none were given, which hides the bug until
# someone passes arguments). A body must hold no unescaped `$<digit>`: write the snippet without
# positional parameters, or move it into a script the body calls.
#
# Scans commands/*.md, the root SKILL.md and every SKILL.md under the hub. Hub-context test.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -d "$HUB/commands" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }

# Prints "<file>:<line>: <text>" for each unescaped $<digit> in <file>.
scan() { # <file>
  awk -v f="$1" '{ if ($0 ~ /(^|[^\\])\$[0-9]/) printf "%s:%d: %s\n", f, NR, $0 }' "$1"
}

hits=""
while IFS= read -r f; do
  hits="$hits$(scan "$f")"$'\n'
done < <({ ls "$HUB"/commands/*.md; find "$HUB" -name SKILL.md -not -path '*/.git/*' -not -path '*/node_modules/*'; } 2>/dev/null)
hits="${hits//$'\n'$'\n'/$'\n'}"
assert_eq "$(printf '%s' "$hits" | tr -d '\n')" "" "T1: no skill or command body holds an unescaped \$<digit>: $hits"

# Negative controls: the scanner fires on a planted placeholder and ignores an escaped one.
P="$(mktemp -d)"; trap 'rm -rf "$P"' EXIT
printf 'awk "{print $0}" file\n' > "$P/planted.md"
printf 'awk "{print \\$0}" file\n' > "$P/escaped.md"
assert_contains "$(scan "$P/planted.md")" "planted.md:1:" "T2: a planted \$0 is caught"
assert_eq "$(scan "$P/escaped.md")" "" "T3: an escaped \\\$0 is not flagged"

assert_done
