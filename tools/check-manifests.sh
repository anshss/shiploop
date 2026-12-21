#!/usr/bin/env bash
# check-manifests.sh — the seed hash manifest stays current.
#
#   seed-hashes-current   Every currently-shipped file under templates/seed/ (the set
#                         component_seeds fills-if-absent) must have its sha256 recorded in
#                         templates/lib/seed-hashes.txt — otherwise a hub improvement to a
#                         seed's content can never losslessly reach an existing workspace
#                         (component_seeds has nothing to match the old content against).
#
# Usage:  bash tools/check-manifests.sh
set -euo pipefail

HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$HUB"

fail=0

check_seed_hashes() {
  local seed_dir="templates/seed"
  local hash_file="templates/lib/seed-hashes.txt"
  local seeds="CLAUDE.md thin/CLAUDE.md CLAUDE-APPENDIX.md learnings.md focus.md tickets.md tickets-parked.md"

  if [ ! -f "$hash_file" ]; then
    echo "::error::seed-hashes-current: missing $hash_file"
    fail=1
    return 0
  fi

  local missing=()
  local seed
  for seed in $seeds; do
    local path="$seed_dir/$seed"
    [ -f "$path" ] || continue
    local sha
    sha="$(shasum -a 256 "$path" | cut -d' ' -f1)"
    if ! grep -qE "^${sha}[[:space:]]+${seed}\$" "$hash_file"; then
      missing+=("$seed  (sha256 $sha not recorded in $hash_file)")
    fi
  done

  if [ "${#missing[@]}" -gt 0 ]; then
    echo "::error::seed-hashes-current: current seed content missing from $hash_file"
    local m
    for m in "${missing[@]}"; do
      echo "  MISSING: $m"
    done
    echo "Run: bash tools/gen-seed-hashes.sh > $hash_file"
    fail=1
    return 0
  fi

  echo "ok - seed-hashes-current (every shipped seed's content hash is recorded)"
  return 0
}

main() {
  echo "== seed-hashes-current =="
  check_seed_hashes
  echo

  if [ "$fail" -ne 0 ]; then
    echo "check-manifests: FAILED — see ::error:: lines above"
    exit 1
  fi
  echo "check-manifests: all checks passed"
  return 0
}

main "$@"
