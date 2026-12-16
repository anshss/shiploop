#!/usr/bin/env bash
# landed.sh: the squash-merge landed-branch check, shared by reap.sh (worktree lifecycle)
# and ship.sh (the per-repo push/PR step). Source, don't execute.
#
# A squash merge severs SHA ancestry forever: the commit a worktree branched off is never
# an ancestor of the squashed merge commit origin/main gains, even though its CONTENT
# landed byte-for-byte. An ancestry count alone therefore cannot distinguish "already
# landed" from "unlanded work"; the tree compare below is the decisive signal, and it
# FAILS CLOSED: a ref that cannot be resolved reports "not landed", never the reverse.
#
# Whether the ticket is resolved is lib/facts.sh's fact (govern::ticket_resolved), sourced from
# beside this file when the caller has not loaded it already.
set -uo pipefail

GOVERN_LANDED_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F govern::ticket_resolved >/dev/null 2>&1 && [ -f "$GOVERN_LANDED_LIB_DIR/facts.sh" ]; then
  # shellcheck source=facts.sh
  . "$GOVERN_LANDED_LIB_DIR/facts.sh"
fi

# rc 0 iff HEAD's tree is byte-identical to origin/<branch>'s. A missing or unresolvable
# origin ref returns 1: could-not-look is never treated as "landed".
govern::tree_matches_origin() { # <repo-dir> <branch>
  git -C "$1" rev-parse --verify -q "origin/$2" >/dev/null 2>&1 || return 1
  git -C "$1" diff --quiet "origin/$2" HEAD -- 2>/dev/null
}

# rc 0 iff the named ticket is resolved (govern::ticket_resolved: its heading is gone from the
# queue on origin/main, which once carried it) AND the repo's committed tree already landed on
# origin/<branch>. Both signals must agree: a resolved ticket alone proves nothing (a ticket can
# resolve without this repo's half actually merging), and a tree match alone proves nothing about
# the ticket lifecycle. An unknown resolution (no ref to read) is never "landed".
govern::branch_is_landed() { # <repo-dir> <branch> <ticket>
  [ -n "${3:-}" ] || return 1
  declare -F govern::ticket_resolved >/dev/null 2>&1 || return 1
  govern::ticket_resolved "$3" || return 1
  govern::tree_matches_origin "$1" "$2"
}
