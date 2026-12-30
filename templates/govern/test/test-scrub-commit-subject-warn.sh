#!/usr/bin/env bash
# govern::warn_commit_ticket_ref: a PR's title and body can be edited after the fact, but a pushed
# commit subject cannot be rewritten without a force-push, so a subject that still carries the local
# ticket number is reported. It warns and never fails, stays quiet on a clean subject, and
# resolve-ticket.sh calls it in its PR hygiene step.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
source "$DIR/../lib/common.sh"
set +e

mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "$1" = "api" ] && [ "$2" = "repos/acme/alpha/pulls/219/commits" ]; then
  jq -n --arg m "$FAKE_COMMIT_MESSAGE" '[{"commit":{"message":$m}}]'
  exit 0
fi
echo "unexpected gh call: $*" >&2
exit 1
SH
chmod +x "$T/bin/gh"

warn() { # <commit message> -> everything the function prints
  ( export PATH="$T/bin:$PATH" FAKE_COMMIT_MESSAGE="$1"
    govern::warn_commit_ticket_ref acme/alpha 219 41 2>&1 )
}

leak="fix(setup): one hung installer no longer starves the rest (#41)"
out="$(warn "$leak")"; rc=$?
assert_eq "$rc" "0" "1. a leaked number warns, it does not fail"
assert_contains "$out" "WARN acme/alpha#219" "1. ...naming the repo and the PR"
assert_contains "$out" "$leak" "1. ...and quoting the subject"

assert_eq "$(warn "fix(setup): one hung installer no longer starves the rest")" "" "2. a clean subject is silent"
assert_eq "$(warn "fix(setup): follow-up to #410")" "" "3. a longer number is another ticket"
assert_eq "$(warn "fix(setup): clean subject"$'\n\n'"refs #41 in the body")" "" "4. only the subject line is read"

assert_eq "$(grep -cF 'govern::warn_commit_ticket_ref "$_pr_slug" "$_pr_num" "$N"' "$DIR/../resolve-ticket.sh")" "1" \
  "5. resolve-ticket.sh's PR hygiene step calls it"

assert_done
