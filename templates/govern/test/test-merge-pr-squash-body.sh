#!/usr/bin/env bash
# merge-pr.sh hands the squash an explicit empty --body, so no branch commit message reaches the
# merge commit. The gh stub models GitHub: given no --body, the squash body is every branch commit
# message (here a `wip(#7): ...` subject naming a local ticket); given one, it is that text.
#   1. a branch carrying a wip(#7) commit merges with a body that has no #7 in it
#   2. negative control: the same stub with no --body writes the #7 subject, so case 1 is the flag
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
MERGE="$DIR/../merge-pr.sh"

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
mkdir -p "$T/bin"
printf 'wip(#7): half the fix\n\nwip(#7): the rest\n' > "$T/branch-commits.txt"
cat > "$T/bin/gh" <<EOF
#!/usr/bin/env bash
case "\$*" in
  *"pr view"*"baseRefName"*) printf '%s' '{"number":42,"state":"OPEN","baseRefName":"main"}' ;;
  *"pr view"*"--json title"*) echo "Fix the retry ladder" ;;
  *"pr merge"*)
    body_set=0; body=""; prev=""
    for a in "\$@"; do
      [[ "\$prev" == "--body" ]] && { body_set=1; body="\$a"; }
      prev="\$a"
    done
    if [[ "\$body_set" == "1" ]]; then printf '%s' "\$body" > "$T/merge-body.txt"
    else cat "$T/branch-commits.txt" > "$T/merge-body.txt"; fi
    echo merged ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$T/bin/gh"

# 1. the real merge path (not echo mode), CI skipped: only the body is under test here
rm -f "$T/merge-body.txt"
out="$(PATH="$T/bin:$PATH" GOVERN_SKIP_CI=1 "$MERGE" alpha 42 2>&1)"; rc=$?
assert_eq "$rc" "0" "1. the PR merges"
assert_eq "$([[ -f "$T/merge-body.txt" ]] && echo written || echo missing)" "written" "1. the squash ran through gh pr merge"
assert_not_contains "$(cat "$T/merge-body.txt" 2>/dev/null)" "#7" "1. the merge commit body carries no #7 from the branch's wip commits"
assert_eq "$(cat "$T/merge-body.txt" 2>/dev/null)" "" "1. the body is explicitly empty"

# 2. negative control: without --body the stub writes the branch commit messages
rm -f "$T/merge-body.txt"
PATH="$T/bin:$PATH" gh pr merge 42 --repo acme/alpha --squash >/dev/null 2>&1
assert_contains "$(cat "$T/merge-body.txt" 2>/dev/null)" "wip(#7)" "2. control: with no --body the branch commit messages would reach the merge commit"

assert_done
