#!/usr/bin/env bash
# file-ticket.sh under pipefail: a consumer that stops reading early must not SIGPIPE its producer.
#   1. A body past the 64 KB pipe buffer files, and its own Severity marker is still stripped (a
#      quiet grep on a pipe would miss it on exactly those bodies).
#   2. A duplicate found at the top of a large filing history (a long `git log`) still files and
#      still warns; a scan reading that log live would die with 141 having appended nothing.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e   # assert.sh arms -e; the rc-expecting runs below need it off
FILE_TICKET="$DIR/../file-ticket.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/queue" "$T/governor"
printf '# Tickets\n' > "$T/queue/tickets.md"
export GOVERN_NO_PUSH=1

{
  printf '**Severity:** High: carried in the body\n'
  awk 'BEGIN { for (i = 0; i < 2000; i++) printf "line %d xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n", i }'
} > "$T/huge-body.md"
[ "$(wc -c < "$T/huge-body.md")" -gt 65536 ] && big=yes || big=no
assert_eq "$big" "yes" "fixture: the body is larger than the pipe buffer"

rc=0
n="$(GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "a body larger than the pipe buffer" Medium < "$T/huge-body.md" 2>"$T/err1")" || rc=$?
assert_eq "$rc" "0" "1. a body over 64 KB files"
blk="$(awk -v n="${n:-x}" '$0 ~ "^## #" n "[[:space:]]" { p = 1 } p && /^---$/ { exit } p' "$T/queue/tickets.md")"
assert_contains "$blk" "line 1999 " "1. ...with the whole body"
assert_eq "$(grep -c '^\*\*Severity:\*\*' <<<"$blk")" "1" "1. ...and exactly one Severity field"

# A filing history long enough that `git log` is still writing when the newest subject matches.
git -C "$T" init -q -b main
git -C "$T" config user.email t@t; git -C "$T" config user.name t
pad="$(printf 'x%.0s' $(seq 1 240))"
git -C "$T" add queue/tickets.md && git -C "$T" commit -qm init
# One stream of commits: 400 subjects of this length are well past the pipe buffer, newest last.
{
  parent="$(git -C "$T" rev-parse HEAD)"
  for i in $(seq 400 -1 1); do
    msg="docs(tickets): file #$((500 + i)) - unrelated ticket about the $pad subsystem $i"
    [ "$i" -eq 1 ] && msg="docs(tickets): file #501 - filing exits silently on a long history"
    printf 'commit refs/heads/main\ncommitter t <t@t> %s +0000\ndata %s\n%s\n' "$((1700000000 + 401 - i))" "${#msg}" "$msg"
    [ "$i" -eq 400 ] && printf 'from %s\n' "$parent"
    printf 'M 644 inline queue/tickets.md\ndata %s\n# Tickets %s\n\n' "$((11 + ${#i}))" "$i"
  done
} | LC_ALL=C git -C "$T" fast-import --quiet
git -C "$T" reset -q --hard main
[ "$(git -C "$T" log --format=%s -- queue/tickets.md | wc -c)" -gt 65536 ] && big=yes || big=no
assert_eq "$big" "yes" "fixture: the filing history is larger than the pipe buffer"

rc=0
n="$(printf 'Where: nowhere\nDone when: it files\n' \
  | GOVERN_WS_ROOT="$T" bash "$FILE_TICKET" "filing exits silently on a long history" Medium 2>"$T/err2")" || rc=$?
assert_eq "$rc" "0" "2. an early duplicate hit in a long history does not kill the filing"
assert_eq "$(grep -c "^## #${n:-x} " "$T/queue/tickets.md")" "1" "2. ...the ticket is on disk"
assert_contains "$(cat "$T/err2")" "possible duplicate of previously-filed #501" "2. ...and the duplicate warning still prints"

assert_done
