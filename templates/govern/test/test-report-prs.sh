#!/usr/bin/env bash
# govern::report_prs is the one reader of a worker report's PR list: one compact {repo,number,url}
# object per line from `.pr` then `.prs[]`, deduplicated on repo and number (first occurrence wins).
# Pins its exact output for a report naming a PR through `.pr` only, `.prs` only, and both, plus the
# file-path form and a report that names none.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq unavailable"; exit 0; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mk_ws_stub "$T"
source "$DIR/../lib/common.sh"

pr_only='{"status":"resolved","pr":{"repo":"alpha","number":12,"url":"https://x/alpha/pull/12"}}'
assert_eq "$(govern::report_prs "$pr_only")" \
  '{"repo":"alpha","number":12,"url":"https://x/alpha/pull/12"}' \
  "pr only: one object"

prs_only='{"status":"resolved","pr":null,"prs":[{"repo":"alpha","number":12,"url":"u12"},{"repo":"web","number":3,"url":"u3"}]}'
assert_eq "$(govern::report_prs "$prs_only")" \
  '{"repo":"alpha","number":12,"url":"u12"}
{"repo":"web","number":3,"url":"u3"}' \
  "prs only: one object per entry, in order"

both='{"status":"resolved","pr":{"repo":"alpha","number":12,"url":"first"},"prs":[{"repo":"alpha","number":12,"url":"second"},{"repo":"alpha","number":13,"url":"u13"},{"repo":"web","number":12,"url":"w12"}]}'
assert_eq "$(govern::report_prs "$both")" \
  '{"repo":"alpha","number":12,"url":"first"}
{"repo":"alpha","number":13,"url":"u13"}
{"repo":"web","number":12,"url":"w12"}' \
  "both: .pr first, deduplicated on repo AND number (same number on another repo kept)"

printf '%s' "$both" > "$T/report.json"
assert_eq "$(govern::report_prs "$T/report.json")" "$(govern::report_prs "$both")" "a report file path reads the same as its JSON"

assert_eq "$(govern::report_prs '{"status":"resolved","pr":null,"prs":[]}')" "" "a report naming no PR prints nothing"
assert_eq "$(govern::report_prs '{"status":"resolved","prs":[{"repo":"","number":4},{"number":5}]}')" "" "entries without a repo and a number are skipped"
assert_eq "$(govern::report_prs_json "$prs_only")" '[{"repo":"alpha","number":12,"url":"u12"},{"repo":"web","number":3,"url":"u3"}]' "report_prs_json: the same list as one array"
assert_eq "$(govern::report_prs_json '{"status":"resolved"}')" "[]" "report_prs_json: an empty array when none"

assert_done
