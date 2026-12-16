#!/usr/bin/env bash
# govern::is_operator_prompt: a UserPromptSubmit payload is an operator prompt unless its text is a
# <task-notification> or a SYSTEM NOTIFICATION turn; without jq every payload reads as an operator
# prompt (the hook then behaves as it did before the helper existed).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required"; exit 77; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
source "$DIR/../lib/common.sh"
set +e

is_op() { govern::is_operator_prompt "$1"; echo $?; }
payload() { python3 -c 'import json,sys; print(json.dumps({"session_id":"s","prompt":sys.argv[1]}))' "$1"; }

assert_eq "$(is_op "$(payload 'resolve ticket #5 and push')")" "0" "a typed prompt is an operator prompt"
assert_eq "$(is_op "$(payload '<task-notification><task-id>x</task-id>done</task-notification>')")" "1" "a task notification is not"
assert_eq "$(is_op "$(payload 'SYSTEM NOTIFICATION: a teammate went idle')")" "1" "a system notification is not"
assert_eq "$(is_op "$(payload 'what does a <task-notification> look like?')")" "1" "a prompt that quotes the tag reads as a notification (the tag is the marker)"
assert_eq "$(is_op 'not json at all')" "0" "an unparseable payload is treated as an operator prompt"
assert_eq "$(PATH="/nonexistent" is_op "$(payload '<task-notification>x</task-notification>')")" "0" "without jq every payload is an operator prompt"
assert_done
