#!/usr/bin/env bash
# lib/tickets.sh is the one owner of the queue/tickets.md format: no govern script, lib or hook
# carries its own ticket-heading regex or ticket-field regex. Twin parsers drifted for a year (one
# reader needed `^\*\*Where:\*\*`, another took a bullet, another a plain label, a fourth any
# backtick in the body), and every drift shipped as a bug. A reader that needs a heading, a field, a
# block, paths, deps or a number calls the module.
#   1. no heading regex for a ticket (`^##[[:space:]]+#`, `^## #`, python `^##\s+#`) outside it
#   2. no field regex for a ticket field label (`^\*\*Where`, `Where:\*\*`, ...) outside it
#   3. positive control: the module itself carries the rules, so the scan sees what it looks for
# escalations.md (`### #N` entries) and CLAUDE.md gotchas (`**Paths:**`) are other formats.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

GOV="$DIR/.."
files=()
for f in "$GOV"/*.sh "$GOV"/lib/*.sh "$GOVERN_HOOKS_DIR"/*.sh; do
  [[ -f "$f" ]] || continue
  case "$(basename "$f")" in tickets.sh|test-*) continue ;; esac
  files+=("$f")
done
assert_eq "$([[ "${#files[@]}" -gt 20 ]] && echo scanned || echo "only ${#files[@]} files")" "scanned" "the scan covers the govern scripts, libs and hooks"

LABELS='Where|Files|Depends on|Severity|Proposed solution|Done when|Pre-approvals|Ref|Externalize|Precision|Fix-PR|PRs?'
L="($LABELS|\[[A-Z][a-z]\])"   # a label, or a case class like [Ww] opening one
heading_re='\^##(\[\[:space:\]\]\+?|\\s\+?| )+\\?#'
# A field regex: escaped bold stars (\*\* or \\*\\*, [*][*], \*{0,2}, (\*\*)?) right before a label,
# or a label right before an escaped-bold colon. A literal **Where:** in a printf or a message has
# no backslash and never matches.
field_alts=(
  '\\\\?\*\\\\?\*\(?'"$L"
  '\[\*\]\[\*\]\(?'"$L"
  '\\\*\{0,2\}\(?'"$L"
  '\\\*\)\??'"$L"
  '('"$LABELS"')(:\\\\?\*\\\\?\*|\\\\?\*\\\\?\*:)'
)
field_re="$(IFS='|'; printf '%s' "${field_alts[*]}")"

# Comment lines are prose about the format, not a reader of it.
code_only() { command grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true; }
hits="$(command grep -nE "$heading_re" "${files[@]}" 2>/dev/null | code_only)"
assert_eq "$hits" "" "1. no ticket-heading regex outside lib/tickets.sh"
hits="$(command grep -nE "$field_re" "${files[@]}" 2>/dev/null | code_only)"
assert_eq "$hits" "" "2. no ticket-field regex outside lib/tickets.sh"

# 3. the scan's own patterns match the shapes they exist to catch, and the module carries its rules.
assert_contains "$(command grep -cE "$heading_re" <<< "awk '/^##[[:space:]]+#[0-9]+/'")" "1" "3. the heading pattern catches an awk heading regex"
assert_contains "$(command grep -cE "$heading_re" <<< "grep -oE '^## #[0-9]+'")" "1" "3. ...and a one-space grep heading regex"
assert_contains "$(command grep -cE "$field_re" <<< "awk '/^\\*\\*Where:\\*\\*/{grab=1}'")" "1" "3. the field pattern catches a strict Where regex"
assert_contains "$(command grep -cE "$field_re" <<< "sed -n 's/^\\*\\*Precision[^*]*\\*\\*//p'")" "1" "3. ...and a Precision reader"
assert_contains "$(command grep -cE "$field_re" <<< "ticket_field \"\$n\" '^(\\\\*\\\\*Done when:?\\\\*\\\\*|Done when:)'")" "1" "3. ...and a double-escaped Done when reader"
assert_contains "$(command grep -cE "$field_re" <<< "sed -n -E 's/^[[:space:]]*(-[[:space:]]+)?\\*{0,2}([Ww]here|[Ff]iles)(:\\*{0,2}|\\*{0,2}:)//p'")" "1" "3. ...and a loose Where/Files reader"
assert_contains "$(command grep -cE "$field_re" <<< "SEV='^[[:space:]]*(-[[:space:]]+)?[*][*]Severity([*][*]:|:[*][*])'")" "1" "3. ...and a bracketed Severity regex"
assert_contains "$(command grep -cE "$field_re" <<< "printf '**Severity:** %s'")" "0" "3. a literal field in a printf is not a reader"
assert_contains "$(cat "$GOV/lib/tickets.sh")" "GOVERN_TICKET_HEADING_RE=" "3. lib/tickets.sh owns the heading rule"
assert_contains "$(cat "$GOV/lib/tickets.sh")" "GOVERN_TICKET_FIELD_LABELS=" "3. lib/tickets.sh owns the field vocabulary"
( source "$GOV/lib/tickets.sh"; declare -F govern::ticket_precision >/dev/null ) && got=present || got=gone
assert_eq "$got" "gone" "the retired Precision reader is gone"

assert_done
