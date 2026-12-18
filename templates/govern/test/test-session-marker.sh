#!/usr/bin/env bash
# lib/session-state.sh's two helpers for session-scoped hooks:
#   govern::session_marker <dir> <session_id> [<hours>] [--touch]
#     1. a marker younger than <hours> prints seen; an absent one prints new and writes nothing;
#     2. a marker older than <hours> prints new (default 12 hours, a non-number reads as 12);
#     3. a missing dir prints new; --touch writes the marker (creating the dir), so the next call
#        prints seen; an empty or unsafe session id is always new and never written;
#     4. it always returns 0, so a caller under set -e branches on the word;
#   govern::hook_payload_once
#     5. reads the payload once and exports session_id, transcript_path, stop_hook_active and
#        hook_payload, with jq and without it;
#     6. stop_hook_active is "true" only for a true value; an empty or malformed payload leaves the
#        fields empty and stop_hook_active "false", and never fails a set -e caller.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
LIB="$DIR/../../lib/session-state.sh"
[ -f "$LIB" ] || { echo "SKIP: lib/session-state.sh not found"; exit 77; }
# shellcheck source=../../lib/session-state.sh
source "$LIB"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
old_stamp() { date -v-"$1"H +%Y%m%d%H%M 2>/dev/null || date -d "$1 hours ago" +%Y%m%d%H%M; }

# ── 1. seen / new ──
mkdir -p "$T/m"
: > "$T/m/sid-fresh"
assert_eq "$(govern::session_marker "$T/m" sid-fresh)" "seen" "1. a fresh marker prints seen"
assert_eq "$(govern::session_marker "$T/m" sid-absent)" "new" "1. an absent marker prints new"
assert_eq "$([ -e "$T/m/sid-absent" ] && echo written || echo none)" "none" "1. without --touch nothing is written"

# ── 2. expiry ──
: > "$T/m/sid-old"; touch -t "$(old_stamp 13)" "$T/m/sid-old"
assert_eq "$(govern::session_marker "$T/m" sid-old)" "new" "2. a 13h-old marker is past the 12h default"
assert_eq "$(govern::session_marker "$T/m" sid-old 14)" "seen" "2. and inside a 14h window"
: > "$T/m/sid-7h"; touch -t "$(old_stamp 7)" "$T/m/sid-7h"
assert_eq "$(govern::session_marker "$T/m" sid-7h 6)" "new" "2. a 7h-old marker is past a 6h window"
assert_eq "$(govern::session_marker "$T/m" sid-7h abc)" "seen" "2. a non-number window reads as 12h"

# ── 3. missing dir, --touch, unsafe ids ──
assert_eq "$(govern::session_marker "$T/nodir" sid1)" "new" "3. a missing dir prints new"
assert_eq "$([ -d "$T/nodir" ] && echo made || echo absent)" "absent" "3. and is not created without --touch"
assert_eq "$(govern::session_marker "$T/nodir" sid1 --touch)" "new" "3. --touch on a first call prints new"
assert_eq "$(govern::session_marker "$T/nodir" sid1)" "seen" "3. and writes the marker, so the next call prints seen"
assert_eq "$(govern::session_marker "$T/m" sid-old 6 --touch)" "new" "3. --touch after an expired marker prints new"
assert_eq "$(govern::session_marker "$T/m" sid-old 6)" "seen" "3. and refreshes it"
assert_eq "$(govern::session_marker "$T/m" "" --touch)" "new" "3. an empty session id is new"
assert_eq "$(govern::session_marker "$T/m" "../escape" --touch)" "new" "3. a session id with a slash is new"
assert_eq "$([ -e "$T/escape" ] && echo written || echo none)" "none" "3. and is never written"
assert_eq "$(govern::session_marker "$T/m" ".hidden" --touch)" "new" "3. a leading-dot session id is new"
assert_eq "$([ -e "$T/m/.hidden" ] && echo written || echo none)" "none" "3. and is never written"
assert_eq "$(govern::session_marker "" sid1)" "new" "3. an empty dir is new"

# ── 4. set -e callers ──
out="$( set -e; source "$LIB"; w="$(govern::session_marker "$T/m" sid-absent-2)"; echo "survived:$w" )"
assert_eq "$out" "survived:new" "4. a set -e caller survives a new marker"

# ── 5. hook_payload_once ──
P='{"session_id":"abc-123","transcript_path":"/tmp/t x.jsonl","stop_hook_active":true,"hook_event_name":"Stop"}'
out="$( source "$LIB"; govern::hook_payload_once <<< "$P"; printf '%s|%s|%s' "$session_id" "$transcript_path" "$stop_hook_active" )"
assert_eq "$out" "abc-123|/tmp/t x.jsonl|true" "5. jq: the three fields"
out="$( source "$LIB"; govern::hook_payload_once <<< "$P"; printf '%s' "$hook_payload" | jq -r .hook_event_name )"
assert_eq "$out" "Stop" "5. hook_payload keeps the whole payload for any other field"
out="$( source "$LIB"; govern::hook_payload_once <<< "$P"; bash -c 'printf %s "$session_id"' )"
assert_eq "$out" "abc-123" "5. the fields are exported to a child process"
NOJQ="$T/nojq"; mkdir -p "$NOJQ"
for b in bash cat sed printf; do p="$(command -v "$b")"; [ -n "$p" ] && ln -s "$p" "$NOJQ/$b"; done
out="$( PATH="$NOJQ" bash -c 'source "$1"; govern::hook_payload_once <<< "$2"; printf "%s|%s|%s" "$session_id" "$transcript_path" "$stop_hook_active"' _ "$LIB" "$P" )"
assert_eq "$out" "abc-123|/tmp/t x.jsonl|true" "5. no jq: the same three fields"
out="$( PATH="$NOJQ" bash -c 'source "$1"; govern::hook_payload_once <<< "$2"; printf "%s" "$stop_hook_active"' _ "$LIB" '{"session_id":"s","stop_hook_active": true}' )"
assert_eq "$out" "true" "5. no jq: a spaced true reads true"

# ── 6. false, absent, empty, malformed ──
for case_ in '{"session_id":"s","stop_hook_active":false}' '{"session_id":"s"}' '{"session_id":"s","stop_hook_active":"true"}'; do
  out="$( source "$LIB"; govern::hook_payload_once <<< "$case_"; printf '%s' "$stop_hook_active" )"
  assert_eq "$out" "false" "6. stop_hook_active is false for $case_"
done
out="$( set -e; source "$LIB"; govern::hook_payload_once < /dev/null; printf 'ok|%s|%s|%s' "$session_id" "$transcript_path" "$stop_hook_active" )"
assert_eq "$out" "ok|||false" "6. an empty payload: empty fields, false, a set -e caller survives"
out="$( set -e; source "$LIB"; govern::hook_payload_once <<< 'not json {'; printf 'ok|%s|%s' "$session_id" "$stop_hook_active" )"
assert_eq "$out" "ok||false" "6. a malformed payload: empty fields, false, a set -e caller survives"

assert_done
