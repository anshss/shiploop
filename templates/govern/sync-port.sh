#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# sync-port.sh — the machinery behind /shiploop:push (fail-closed).
#
# A workspace's local improvements to the plugin's mechanism files live in
# <workspace>/.shiploop/overrides/<path>, <path> being the file's path under the plugin's
# templates/. This script sends them upstream as a reviewed PR against the canonical hub. It is
# split around the porter, which is a SUBAGENT the /push session spawns (a script cannot spawn
# one), never a headless process:
#
#   sync-port.sh --dry-run    print the plan (the overrides to port, the branch it would cut, the
#                             PR target, the forbidden identity strings). Changes nothing: it only
#                             fetches origin, so the plan compares with what is published.
#   sync-port.sh --prepare    fetch, delete overrides that already equal the file published on
#                             origin/main, cut a branch off origin/main in a worktree of its own
#                             (<log dir>/port-<digest>), write the porter's instructions and context
#                             to <log dir>/porter-context.md and print its path. The session then
#                             spawns the porter on that file. When that branch already carries work,
#                             it stops there and says how to continue with --finish.
#   sync-port.sh --finish     after the porter committed on that branch: VALIDATE (only the
#                             overrides' files changed, bash -n, forbidden identity strings in the
#                             added lines and the message of every commit, the scaffold suite against
#                             its baseline), push (by the access posture), open the PR, print its URL
#                             and remove the worktree. Never merges.
#   sync-port.sh --abandon "<reason>"
#                             the porter escalated or failed: file the escalation, keep the worktree,
#                             exit non-zero.
#
# The hub clone may be the live plugin checkout with somebody's uncommitted work in it, so its
# branch, index and files are never touched: all work happens in the port's worktree, and a failure
# keeps that worktree and names it in the escalation.
#
# On ANY failure or ambiguity it ESCALATES (a note under governor/escalations.md ## Open) and exits
# non-zero: it NEVER ships an unvalidated or identity-leaking change. An override whose PR merged
# disappears by itself once the plugin ships the change (it is then identical to the plugin's file).
#
# CONFIGURATION (workspace.sh knobs — EMPTY = the whole mechanism no-ops):
#   GOVERN_UPSTREAM_HARNESS_REPO — short repo name of your fork or the canonical shiploop (e.g.
#     "shiploop"). It must resolve via wsp_repo_slug + wsp_repo_localdir to (owner/repo, local
#     working dir).
#   GOVERN_UPSTREAM_HARNESS_DIR — local working dir override for the hub clone when it lives
#     outside $META_ROOT.
#
# Test seams (env): GOVERN_GH_BIN, GOVERN_SCAFFOLD_TEST_CMD (replaces the real scaffold+test step),
#   GOVERN_TEMPLATE_REPO_DIR (hub clone working dir), GOVERN_SYNC_PORT_LOCK, GOVERN_SYNC_PORT_LOGDIR,
#   GOVERN_OVERRIDES_DIR (the overrides dir), GOVERN_FORBIDDEN_EXTRA (extra distinctive identity
#   tokens; extends), GOVERN_FORBIDDEN_TOKENS (curated set that REPLACES the derived org/meta/repo
#   list), GOVERN_FORBIDDEN_MIN_LEN (repo-token length filter, default 4), GOVERN_NO_PUSH (no git
#   push).
# NOT set -e: this script BRANCHES on failures to stay fail-closed; a bare -e would abort before the
# escalation could be filed.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$DIR/lib/common.sh"    # govern:: helpers + workspace identity (GITHUB_ORG, META_NAME, REPOS)
# common.sh enables `set -e`; we deliberately branch on failures ourselves to
# stay fail-closed (file the escalation before exiting), so a failing command
# must NOT abort the script. Re-disable -e.
set +e
govern::require jq
govern::require git
# The override lifecycle helpers live beside the resolver (<root>/lib in the hub, scripts/lib in a workspace).
for _hr in "$DIR/../lib/hub-resolve.sh" "${SHIPLOOP_PLUGIN_ROOT:+$SHIPLOOP_PLUGIN_ROOT/templates/lib/hub-resolve.sh}"; do
  [[ -n "$_hr" && -f "$_hr" ]] && { source "$_hr"; break; }
done
declare -F shiploop_overrides_reconcile >/dev/null 2>&1 || govern::die "sync-port: hub-resolve.sh with the override helpers not found beside $DIR (run /shiploop:update)"

GH_BIN="${GOVERN_GH_BIN:-gh}"
PORTER_PROMPT_FILE="${GOVERN_SYNC_PORTER_PROMPT:-$GOVERNOR_DIR/sync-porter-prompt.md}"
[[ -f "$PORTER_PROMPT_FILE" ]] || PORTER_PROMPT_FILE="$DIR/../governor/sync-porter-prompt.md"
LOCK="${GOVERN_SYNC_PORT_LOCK:-$GOVERNOR_DIR/.locks/sync-port}"
LOG_DIR="${GOVERN_SYNC_PORT_LOGDIR:-$LOG_ROOT/sync-port}"
WORKTREE=""        # the port's own checkout of the hub; set by --prepare, read from the state file after
BRANCH=""; port_files_ml=""
PUBLISHED_TMP=""   # a temp export of origin/main, removed on exit

# ── Guard: the whole mechanism is opt-in. If GOVERN_UPSTREAM_HARNESS_REPO
# isn't set (default), we can't know which repo to open a PR against — so
# there's nothing to do. Print a friendly line and exit 0.
UPSTREAM_REPO="${GOVERN_UPSTREAM_HARNESS_REPO:-}"
if [[ -z "$UPSTREAM_REPO" ]]; then
  govern::log "sync-port: GOVERN_UPSTREAM_HARNESS_REPO not set in workspace.sh — nothing to do (feature off)"
  exit 0
fi

LIVE_ROOT="$(govern::meta_root)"                       # the workspace root
OVERRIDES_DIR="${GOVERN_OVERRIDES_DIR:-$LIVE_ROOT/.shiploop/overrides}"
OVERRIDES_WS="$(dirname "$(dirname "$OVERRIDES_DIR")")"   # the workspace the lifecycle helpers read
# Local working dir for the hub clone. Priority:
#   1. GOVERN_TEMPLATE_REPO_DIR (test seam)
#   2. GOVERN_UPSTREAM_HARNESS_DIR (workspace.sh knob for a checkout outside $META_ROOT)
#   3. wsp_repo_localdir "$UPSTREAM_REPO" (workspace.sh case-arm override)
TEMPLATE_REPO_DIR="${GOVERN_TEMPLATE_REPO_DIR:-${GOVERN_UPSTREAM_HARNESS_DIR:-$(govern::repo_localdir "$UPSTREAM_REPO")}}"
META_SLUG="$(govern::repo_slug "$UPSTREAM_REPO")"

MODE=""
ABANDON_REASON=""
case "${1:-}" in
  --dry-run)  MODE=dry ;;
  --prepare)  MODE=prepare ;;
  --finish)   MODE=finish ;;
  --abandon)  MODE=abandon; ABANDON_REASON="${2:-the porter did not finish}" ;;
  -h|--help)  sed -n '2,/^set -uo/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//; $d'; exit 0 ;;
  *) govern::die "unknown arg '${1:-}' (use --dry-run, --prepare, --finish, or --abandon \"<reason>\")" ;;
esac

# >>> forbidden-token-gate (N3) >>> — keep edits inside this fenced region
# ── forbidden identity strings ──────────────────────────────────────────────
# The gate is generic across workspaces because the list is DERIVED from
# config, not hardcoded. Composition + filter rule (N3):
#   * $GITHUB_ORG and $META_NAME are the highest-signal identity tokens and are
#     ALWAYS forbidden, UNFILTERED — kept even when short (e.g. a 2-letter org),
#     because a real leak of the product's org/name must never slip through.
#   * ${REPOS[@]} names are FILTERED before joining: dropped when shorter than
#     $FORBIDDEN_MIN_LEN OR present in the embedded common-word stop list. Repo
#     names are where dictionary-word collisions happen — reference workspaces
#     have repos literally named `docs`, `console`, `website`, `site`, and a
#     2-letter `aq`. Without the filter, a correctly-genericized line ("see the
#     docs", "print to console") trips the gate as a FAKE leak.
#   * $GOVERN_FORBIDDEN_EXTRA EXTENDS the list (operator-curated, UNFILTERED).
#   * $GOVERN_FORBIDDEN_TOKENS, when non-empty, REPLACES the whole derived
#     (org+meta+repos) list with an explicit curated set — the escape hatch when
#     the auto-derivation is wrong in either direction. EXTRA still extends it.
# Everything is lowercased + deduped. A genericized template must contain NONE
# of these (case-insensitive, bounded by any non-alphanumeric character) in what
# the port publishes: the added lines and the message of each of its commits.
FORBIDDEN_MIN_LEN="${GOVERN_FORBIDDEN_MIN_LEN:-4}"
# Common English words that legitimately appear in genericized templates AND
# also happen to be reference-workspace repo names — never treat as identity.
# (Space-padded so a `*" $lc "*` membership test needs no exact-match loop.)
FORBIDDEN_STOPWORDS=" docs doc console website web site sites app apps api core main mono repo repos test tests node run job jobs log logs lib bin src util utils admin panel client server shared common public static assets asset build dist temp cache queue store data page pages user users team teams "
forbidden_tokens() { # -> one lowercased token per line, deduped
  { if [[ -n "${GOVERN_FORBIDDEN_TOKENS:-}" ]]; then
      # explicit curated override REPLACES the derived org/meta/repos list
      for t in $GOVERN_FORBIDDEN_TOKENS; do printf '%s\n' "$t"; done
    else
      # high-signal identity — ALWAYS forbidden, no length/stop-word filter
      printf '%s\n' "$GITHUB_ORG" "$META_NAME"
      # repo names — filtered (len >= MIN and not a common dictionary word)
      local r lc
      for r in "${REPOS[@]}"; do
        lc="$(printf '%s' "$r" | tr 'A-Z' 'a-z')"
        [[ -z "$lc" ]] && continue
        (( ${#lc} < FORBIDDEN_MIN_LEN )) && continue
        [[ "$FORBIDDEN_STOPWORDS" == *" $lc "* ]] && continue
        printf '%s\n' "$lc"
      done
    fi
    # EXTRA always extends (operator-curated), UNFILTERED
    for t in ${GOVERN_FORBIDDEN_EXTRA:-}; do printf '%s\n' "$t"; done
  } | tr 'A-Z' 'a-z' | awk 'NF' | sort -u
}
forbidden_regex() {
  local re="" t esc
  while IFS= read -r t; do
    esc="$(printf '%s' "$t" | sed 's/[^a-zA-Z0-9]/\\&/g')"
    re+="${re:+|}$esc"
  done < <(forbidden_tokens)
  printf '(%s)' "$re"
}
# forbidden_hits: the stdin lines that name a forbidden token. Any non-alphanumeric character is a
# boundary, `_` included (grep -w counts `_` as a letter and would let ACME_TOKEN through).
# Returns grep's own status: 0 hits, 1 none, anything else means the scan itself failed.
forbidden_hits() {
  LC_ALL=C grep -aiE "(^|[^[:alnum:]])$(forbidden_regex)([^[:alnum:]]|\$)"
}
# <<< forbidden-token-gate (N3) <<<

# ── escalation (fail-closed sink) ───────────────────────────────────────────
find_open_sync_escalation_n() { # branch -> N | ""
  local br="$1"
  [[ -f "$ESCALATIONS_FILE" && -n "$br" ]] || { echo ""; return 0; }
  awk -v br="$br" '
    /^## Open/     { in_open=1; next }
    /^## Resolved/ { exit }
    /^## /         { in_open=0; next }
    in_open && /^### +#[0-9]+/ {
      cur=$0; sub(/^### +#/,"",cur); sub(/[^0-9].*/,"",cur)
      cur_is_sync=($0 ~ /sync-port:/)
      next
    }
    in_open && cur_is_sync && $0 ~ ("^- \\*\\*Branch:\\*\\* " br "( |$)") { print cur; exit }
  ' "$ESCALATIONS_FILE" 2>/dev/null
}

bump_last_seen() { # N ts
  local N="$1" ts="$2" tmp
  [[ -f "$ESCALATIONS_FILE" ]] || return 0
  tmp="$(mktemp)"
  awk -v n="$N" -v ts="$ts" '
    BEGIN{ inblk=0; wrote=0 }
    /^### +#[0-9]+/ {
      if(inblk && !wrote){ print "- **Last-seen:** " ts; wrote=1 }
      cur=$0; sub(/^### +#/,"",cur); sub(/[^0-9].*/,"",cur)
      inblk = (cur == n); wrote=0
      print; next
    }
    /^## / {
      if(inblk && !wrote){ print "- **Last-seen:** " ts; wrote=1 }
      inblk=0; print; next
    }
    inblk && $0 ~ /^- \*\*Last-seen:\*\*/ { print "- **Last-seen:** " ts; wrote=1; next }
    inblk && /^$/ && !wrote { print "- **Last-seen:** " ts; wrote=1; print; next }
    { print }
    END{ if(inblk && !wrote) print "- **Last-seen:** " ts }
  ' "$ESCALATIONS_FILE" > "$tmp" && mv "$tmp" "$ESCALATIONS_FILE"
}

file_sync_escalation() { # reason  branch  files-multiline
  local reason="$1" branch="$2" files="$3" blk tmp ts nfiles N existing
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  nfiles="$(printf '%s' "$files" | grep -c . || echo 0)"

  existing="$(find_open_sync_escalation_n "$branch" || true)"
  if [[ -n "$existing" ]]; then
    bump_last_seen "$existing" "$ts (repeat: $reason)"
    govern::log "sync-port ESCALATION DEDUP: matches open #$existing for branch $branch — bumped Last-seen (no new entry)"
    govern::_commit_escalations "sync-port #$existing (bump Last-seen)"
    return 0
  fi

  N="$(govern::next_ticket_number)"

  blk="$(mktemp)"
  {
    printf '\n### #%s — sync-port: %s file(s) need manual porting\n' "$N" "$nfiles"
    printf -- '- **Opened:** %s%s\n' "$(date +%F)" "${TJ_RUN_ID:+ (run $TJ_RUN_ID)}"
    printf -- '- **Reason:** %s (%s)\n' "$reason" "$ts"
    printf -- '- **Branch:** %s (in %s: inspect, finish the port by hand)\n' "${branch:-<none cut>}" "${WORKTREE:-$TEMPLATE_REPO_DIR}"
    printf -- '- **Files:**'
    if [[ -n "$files" ]]; then printf ' %s' "$(printf '%s' "$files" | tr '\n' ' ')"; fi
    printf '\n'
    printf -- '- **Question:** Port these overrides into the hub by hand (additive + genericized) and merge the branch; the override then equals the plugin file and removes itself.\n'
    printf -- '- **Options:** \n'
    printf -- '- **Answer:** _(operator)_\n'
    printf -- '- **Disposition:** _(operator: do-the-work | defer | mitigated | keep-open)_\n'
    printf -- '- **Make this a rule?:** _(operator)_\n'
  } > "$blk"
  if grep -q '^## Open' "$ESCALATIONS_FILE" 2>/dev/null; then
    tmp="$(mktemp)"
    awk -v bf="$blk" '{print} /^## Open/ && !done {while ((getline l < bf) > 0) print l; close(bf); done=1}' \
      "$ESCALATIONS_FILE" > "$tmp" && mv "$tmp" "$ESCALATIONS_FILE"
  else
    mkdir -p "$(dirname "$ESCALATIONS_FILE")" 2>/dev/null || true
    { printf '## Open\n'; cat "$blk"; } >> "$ESCALATIONS_FILE"
  fi
  rm -f "$blk"
  govern::log "sync-port ESCALATED as #$N → $ESCALATIONS_FILE: $reason"
  govern::_commit_escalations "sync-port escalation #$N"
}

export GOVERN_SUPPRESS_EMIT_PENDING=1

# Physical path: git reports worktrees that way, and the two are compared.
mkdir -p "$LOG_DIR" && LOG_DIR="$(cd "$LOG_DIR" && pwd -P)" || govern::die "sync-port: cannot create the log dir"
STATE_FILE="$LOG_DIR/port-state"

_lock_held=""
sync_port_cleanup() {
  [[ -n "$PUBLISHED_TMP" ]] && rm -rf "$PUBLISHED_TMP"
  [[ -n "$_lock_held" ]] && govern::lock_release "$LOCK"
  return 0
}
trap sync_port_cleanup EXIT
# ── single-owner lock ───────────────────────────────────────────────────────
if [[ "$MODE" != "dry" ]]; then
  if ! govern::lock_try "$LOCK"; then
    govern::log "sync-port: lock $LOCK held by another run — nothing to do."
    exit 0
  fi
  _lock_held=1
fi

# ── access posture (push v2 — the contribution funnel) ──────────────────────
# The templates-repo clone the operator holds can sit in one of three postures:
#   • direct-access — they can push to origin AND origin IS the canonical hub (the
#     maintainer): push to origin, open a SAME-repo PR. Historical behavior.
#   • fork          — origin is the operator's fork of the hub (a `parent`): push to
#     origin (their fork), open a CROSS-repo PR against the canonical hub.
#   • plain-clone   — a clone of the canonical hub with NO push access: `gh repo fork`
#     the origin, push the branch to that fork, open a CROSS-repo PR against the hub.
# We derive origin/canonical/permission from git+GitHub, not from workspace config, so the
# PR always targets the REAL canonical hub (the `parent` of a fork, else origin itself) —
# fixing the old bug where the PR opened inside the operator's own fork and stranded there.
# Every lookup DEGRADES SAFELY: if gh can't resolve the repo (offline / a stub / a non-GitHub
# remote) ORIGIN_SLUG is empty and we fall back to exactly the historical direct-to-origin push
# against META_SLUG — no regression. We take the fork funnel ONLY on an AFFIRMATIVE no-push
# signal (viewerPermission READ/TRIAGE/NONE); an unknown permission never forks.
ORIGIN_SLUG=""; PARENT_SLUG=""; VIEWER_PERM=""
if command -v "$GH_BIN" >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  _repo_json="$( (cd "$TEMPLATE_REPO_DIR" 2>/dev/null && "$GH_BIN" repo view \
    --json nameWithOwner,parent,viewerPermission 2>/dev/null) || true)"
  if [[ -n "$_repo_json" ]]; then
    ORIGIN_SLUG="$(printf '%s' "$_repo_json" | jq -r '.nameWithOwner // empty' 2>/dev/null || true)"
    PARENT_SLUG="$(printf '%s' "$_repo_json" | jq -r '.parent.nameWithOwner // empty' 2>/dev/null || true)"
    VIEWER_PERM="$(printf '%s' "$_repo_json" | jq -r '.viewerPermission // empty' 2>/dev/null || true)"
  fi
fi
# The repo the PR lands in: a fork's parent, else origin, else (gh un-resolvable) META_SLUG.
CANONICAL_SLUG="${PARENT_SLUG:-${ORIGIN_SLUG:-$META_SLUG}}"

# port_state_get <KEY>: the value a --prepare run recorded.
port_state_get() { sed -n "s/^$1=//p" "$STATE_FILE" 2>/dev/null | sed -n '1p'; }

# overrides_digest: a stable key for the set of overrides and their contents, the branch's identity.
overrides_digest() { # paths on stdin
  local rel
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    printf '%s\n' "$rel"; cat "$OVERRIDES_DIR/$rel" 2>/dev/null
  done | git hash-object --stdin | cut -c1-9
}

# branch_checkout <branch>: the worktree of the hub clone that has the branch checked out, or empty.
branch_checkout() {
  git -C "$TEMPLATE_REPO_DIR" worktree list --porcelain 2>/dev/null \
    | awk -v b="branch refs/heads/$1" '/^worktree /{w=substr($0,10)} $0==b{print w}'
}

# prepare_failed <reason>: nothing can be compared or cut. --dry-run only says so; --prepare escalates.
prepare_failed() {
  [[ "$MODE" == "dry" ]] && govern::die "sync-port: $1"
  file_sync_escalation "$1" "$BRANCH" "$port_files_ml"
  exit 1
}

# ── --abandon: the porter escalated or failed ───────────────────────────────
if [[ "$MODE" == "abandon" ]]; then
  _br="$(port_state_get BRANCH)"; WORKTREE="$(port_state_get WORKTREE)"
  _files="$(sed -n 's/^FILE=//p' "$STATE_FILE" 2>/dev/null)"
  file_sync_escalation "porter did not port cleanly: $ABANDON_REASON" "$_br" "$_files"
  exit 1
fi

# ── --dry-run / --prepare ───────────────────────────────────────────────────
if [[ "$MODE" == "dry" || "$MODE" == "prepare" ]]; then
  if [[ -z "$(shiploop_overrides_list "$OVERRIDES_WS")" ]]; then
    govern::log "sync-port: no overrides to port, nothing to do."
    echo "sync-port: no overrides in $OVERRIDES_DIR, nothing to port."
    exit 0
  fi
  [[ -d "$TEMPLATE_REPO_DIR/.git" ]] || govern::die "sync-port: $TEMPLATE_REPO_DIR is not a git repo."
  # Compare with what is published, not with the clone's files: the clone can be behind, on another
  # branch or edited. The export stands in for a checkout because the branch name, and so the port's
  # worktree, comes out of this comparison.
  git -C "$TEMPLATE_REPO_DIR" fetch -q origin 2>/dev/null \
    || prepare_failed "could not 'git fetch origin' in the hub clone (offline / no origin)."
  PUBLISHED_TMP="$(mktemp -d)" || govern::die "sync-port: mktemp failed"
  git -C "$TEMPLATE_REPO_DIR" archive origin/main templates 2>/dev/null | tar -x -C "$PUBLISHED_TMP" 2>/dev/null \
    || prepare_failed "could not export origin/main's templates from the hub clone."
  PORT_FILES=(); REMOVED=(); SHADOWED=()
  while IFS=$'\t' read -r _state _rel; do
    case "$_state" in
      removed)  REMOVED+=("$_rel") ;;
      shadow)   PORT_FILES+=("$_rel"); SHADOWED+=("$_rel") ;;
      unpushed) PORT_FILES+=("$_rel") ;;
    esac
  done < <(shiploop_overrides_reconcile "$OVERRIDES_WS" "$PUBLISHED_TMP" --dry)
  # Report-only above, removal here: a full reconcile would also record origin/main's file as the one
  # an override was started from, which is only true of the plugin copy this workspace runs.
  for _rel in ${REMOVED[@]+"${REMOVED[@]}"}; do
    if [[ "$MODE" == "dry" ]]; then
      govern::log "sync-port: override $_rel equals the hub's file (would be removed)"
    else
      rm -f "$OVERRIDES_DIR/$_rel" "$OVERRIDES_WS/.shiploop/override-base/$_rel"
      govern::log "sync-port: override $_rel equals the hub's file: removed"
    fi
  done
  [[ "$MODE" == "dry" ]] || find "$OVERRIDES_DIR" -mindepth 1 -type d -empty -delete 2>/dev/null
  NFILES="${#PORT_FILES[@]}"
  if [[ "$NFILES" -eq 0 ]]; then
    govern::log "sync-port: no overrides to port — nothing to do."
    echo "sync-port: no overrides in $OVERRIDES_DIR differ from the hub — nothing to port."
    exit 0
  fi
  port_files_ml="$(printf '%s\n' "${PORT_FILES[@]}")"
  DIGEST="$(printf '%s\n' "${PORT_FILES[@]}" | overrides_digest)"
  BRANCH="sync-auto-$DIGEST-${NFILES}f"

  # A PR already open or merged for this exact set of overrides: do not port it again.
  if command -v "$GH_BIN" >/dev/null 2>&1 && [[ "$MODE" != "dry" ]]; then
    _merged_pr="$("$GH_BIN" pr list --repo "$CANONICAL_SLUG" --head "$BRANCH" --state merged --json number --jq '.[0].number' 2>/dev/null || true)"
    if [[ -n "$_merged_pr" ]]; then
      echo "sync-port: PR #$_merged_pr on $CANONICAL_SLUG already merged this port; an override disappears once the plugin ships the merged change (/shiploop:update)."
      exit 0
    fi
    _open_pr="$("$GH_BIN" pr list --repo "$CANONICAL_SLUG" --head "$BRANCH" --state open --json number --jq '.[0].number' 2>/dev/null || true)"
    if [[ -n "$_open_pr" ]]; then
      echo "sync-port: PR #$_open_pr on $CANONICAL_SLUG is already open for these overrides — merge or close it, then re-run."
      exit 0
    fi
  fi

  if [[ "$MODE" == "dry" ]]; then
    echo "sync-port plan (DRY RUN — no branch/PR, no override removed):"
    echo "  hub clone      : $TEMPLATE_REPO_DIR (origin ${ORIGIN_SLUG:-<gh-unresolved>})"
    echo "  PR would target: $CANONICAL_SLUG  (canonical hub)"
    echo "  access posture : $(
      if [[ -z "$ORIGIN_SLUG" ]]; then echo 'direct (gh un-resolvable — historical push to origin)';
      elif [[ -n "$PARENT_SLUG" ]]; then
        case "$VIEWER_PERM" in ADMIN|MAINTAIN|WRITE) echo 'fork (origin is your fork of the hub → cross-repo PR)';;
          READ|TRIAGE|NONE) echo 'plain-clone (no push → gh repo fork → cross-repo PR)';;
          *) echo 'direct (permission unknown — historical push to origin)';; esac
      else
        case "$VIEWER_PERM" in ADMIN|MAINTAIN|WRITE) echo 'direct (you can push to the canonical hub → same-repo PR)';;
          READ|TRIAGE|NONE) echo 'plain-clone (no push → gh repo fork → cross-repo PR)';;
          *) echo 'direct (permission unknown — historical push to origin)';; esac
      fi)"
    echo "  branch it WOULD cut  : $BRANCH  (off origin/main, in $LOG_DIR/port-$DIGEST)"
    echo "  overrides to port ($NFILES):"
    for _rel in "${PORT_FILES[@]}"; do
      case " ${SHADOWED[*]:-} " in *" $_rel "*) echo "    $_rel  (shadows a newer upstream version)" ;; *) echo "    $_rel" ;; esac
    done
    [[ "${#REMOVED[@]}" -gt 0 ]] && { echo "  overrides equal to the hub's file (would be removed):"; printf '    %s\n' "${REMOVED[@]}"; }
    echo "  FORBIDDEN identity strings (added lines and commit messages must hold none):"
    printf '    %s\n' "$(forbidden_tokens | tr '\n' ' ')"
    echo "  → --prepare cuts the branch and writes the porter's instructions; the session spawns the"
    echo "    porter; --finish VALIDATES (only these files changed + bash -n + forbidden grep + scaffold"
    echo "    test) and opens the PR on $CANONICAL_SLUG for human review. Nothing is merged."
    exit 0
  fi

  command -v "$GH_BIN" >/dev/null 2>&1 || govern::die "sync-port: '$GH_BIN' not found — cannot open the PR."
  [[ -f "$PORTER_PROMPT_FILE" ]] || govern::die "sync-port: porter prompt missing at $PORTER_PROMPT_FILE"

  port_dir="$LOG_DIR/port-$DIGEST"
  # A worktree folder deleted by hand stays registered and blocks re-adding it: drop that record only.
  [[ -e "$port_dir" ]] || git -C "$TEMPLATE_REPO_DIR" worktree remove --force "$port_dir" >/dev/null 2>&1
  if ! git -C "$TEMPLATE_REPO_DIR" show-ref --verify --quiet "refs/heads/$BRANCH"; then
    git -C "$TEMPLATE_REPO_DIR" worktree add -q --no-track -b "$BRANCH" "$port_dir" origin/main >/dev/null 2>"$LOG_DIR/worktree.log" \
      || prepare_failed "could not add a worktree for $BRANCH off origin/main: $(tail -1 "$LOG_DIR/worktree.log")"
    WORKTREE="$port_dir"
  else
    # The branch is left over from an earlier run. Reuse its checkout, wherever that is.
    WORKTREE="$(branch_checkout "$BRANCH")"
    if [[ -z "$WORKTREE" ]]; then
      git -C "$TEMPLATE_REPO_DIR" worktree add -q "$port_dir" "$BRANCH" >/dev/null 2>"$LOG_DIR/worktree.log" \
        || prepare_failed "could not add a worktree for the existing branch $BRANCH: $(tail -1 "$LOG_DIR/worktree.log")"
      WORKTREE="$port_dir"
    fi
  fi
  own_commits="$(git -C "$TEMPLATE_REPO_DIR" rev-list --count "origin/main..$BRANCH")" \
    || prepare_failed "could not compare $BRANCH with origin/main."
  wt_changes="$(git -C "$WORKTREE" status --porcelain 2>/dev/null)" \
    || prepare_failed "could not read the state of the worktree $WORKTREE."
  if [[ "$own_commits" -eq 0 && "$WORKTREE" != "$port_dir" ]]; then
    prepare_failed "$BRANCH is checked out at $WORKTREE, which is not the port's own worktree. Switch that checkout to another branch, then run --prepare again."
  fi
  if [[ "$own_commits" -eq 0 && -z "$wt_changes" ]]; then
    git -C "$WORKTREE" merge -q --ff-only origin/main >/dev/null 2>&1 \
      || prepare_failed "could not bring the kept worktree $WORKTREE up to origin/main."
  fi
  BRANCH_BASE="$(git -C "$TEMPLATE_REPO_DIR" merge-base origin/main "$BRANCH")" \
    || prepare_failed "$BRANCH shares no history with origin/main."
  { printf 'BRANCH=%s\nBASE=%s\nWORKTREE=%s\n' "$BRANCH" "$BRANCH_BASE" "$WORKTREE"; printf 'FILE=%s\n' "${PORT_FILES[@]}"; } > "$STATE_FILE"

  if [[ "$own_commits" -gt 0 || -n "$wt_changes" ]]; then
    echo "sync-port: branch $BRANCH already holds a port of these overrides ($own_commits commit(s)${wt_changes:+, plus uncommitted changes}). Nothing was overwritten."
    echo "  worktree  : $WORKTREE"
    echo "  continue  : finish and commit the port there, then run sync-port.sh --finish"
    [[ "$WORKTREE" == "$port_dir" ]] && echo "  start over: git -C $TEMPLATE_REPO_DIR worktree remove --force $WORKTREE && git -C $TEMPLATE_REPO_DIR branch -D $BRANCH, then --prepare (discards that port)"
    exit 0
  fi

  pairs=""
  for _rel in "${PORT_FILES[@]}"; do
    pairs+="  - $OVERRIDES_DIR/$_rel  →  $WORKTREE/templates/$_rel"$'\n'
  done
  {
    cat "$PORTER_PROMPT_FILE"
    printf '\n## CONTEXT (filled by sync-port.sh)\n'
    printf -- '- **Workspace overrides dir:** %s\n' "$OVERRIDES_DIR"
    printf -- '- **Port worktree (the hub checkout made for this port; run git here with `git -C`):** %s\n' "$WORKTREE"
    printf -- '- **Templates root (edit files UNDER here):** %s\n' "$WORKTREE/templates"
    printf -- '- **The worktree is already on branch:** %s  (do NOT switch/create branches; do NOT push)\n' "$BRANCH"
    printf -- '- **Overrides to port (override → template counterpart):**\n%s\n' "$pairs"
    printf -- '- **FORBIDDEN IDENTITY STRINGS (your ADDED lines and your commit message must contain NONE of these):**\n  %s\n' "$(forbidden_tokens | tr '\n' ' ')"
  } > "$LOG_DIR/porter-context.md"
  govern::log "sync-port: cut $BRANCH for $NFILES override(s); porter instructions at $LOG_DIR/porter-context.md"
  echo "sync-port: prepared branch $BRANCH in $WORKTREE for $NFILES override(s)."
  echo "PORTER_CONTEXT=$LOG_DIR/porter-context.md"
  echo "BRANCH=$BRANCH"
  exit 0
fi

# ── --finish: validate the porter's commits, push, open the PR ──────────────
[[ -f "$STATE_FILE" ]] || govern::die "sync-port: no --prepare state at $STATE_FILE (run --prepare first)"
BRANCH="$(port_state_get BRANCH)"; BRANCH_BASE="$(port_state_get BASE)"; WORKTREE="$(port_state_get WORKTREE)"
PORT_FILES=()
while IFS= read -r _f; do [[ -n "$_f" ]] && PORT_FILES+=("$_f"); done < <(sed -n 's/^FILE=//p' "$STATE_FILE")
NFILES="${#PORT_FILES[@]}"
port_files_ml="$(printf '%s\n' "${PORT_FILES[@]}")"
[[ -n "$BRANCH" && -n "$BRANCH_BASE" && -n "$WORKTREE" && "$NFILES" -gt 0 ]] || govern::die "sync-port: $STATE_FILE is incomplete: run --prepare again"
command -v "$GH_BIN" >/dev/null 2>&1 || govern::die "sync-port: '$GH_BIN' not found — cannot open the PR."
[[ -d "$TEMPLATE_REPO_DIR/.git" ]] || govern::die "sync-port: $TEMPLATE_REPO_DIR is not a git repo."
[[ -d "$WORKTREE" ]] || govern::die "sync-port: the port's worktree $WORKTREE is gone: run --prepare again (it checks out $BRANCH afresh, commits included)"

if [[ "$(git -C "$WORKTREE" branch --show-current)" != "$BRANCH" ]]; then
  file_sync_escalation "the worktree $WORKTREE is not on $BRANCH any more; the porter must commit on the branch --prepare cut." "$BRANCH" "$port_files_ml"
  exit 1
fi
HEAD_NOW="$(git -C "$WORKTREE" rev-parse HEAD)"
if [[ "$HEAD_NOW" == "$BRANCH_BASE" ]]; then
  file_sync_escalation "the porter committed NOTHING (HEAD unchanged on $BRANCH)." "$BRANCH" "$port_files_ml"
  exit 1
fi
_dirty="$(git -C "$WORKTREE" status --porcelain 2>/dev/null)"
if [[ -n "$_dirty" ]]; then
  file_sync_escalation "the porter left UNCOMMITTED changes in the worktree (strand: porter incomplete): $(head -5 <<<"$_dirty" | tr '\n' ' ')" "$BRANCH" "$port_files_ml"
  exit 1
fi

# ── VALIDATION GATE ────────────────────────────────────────────────────────
CHANGED=()
while IFS= read -r _c; do [[ -n "$_c" ]] && CHANGED+=("$_c"); done \
  < <(git -C "$WORKTREE" diff --name-only "origin/main...$BRANCH")
if [[ "${#CHANGED[@]}" -eq 0 ]]; then
  file_sync_escalation "porter committed but the diff vs origin/main is empty." "$BRANCH" "$port_files_ml"
  exit 1
fi
# The PR carries only the overrides' own change: every changed file is one of the overrides'
# counterparts.
strays=""
for _c in "${CHANGED[@]}"; do
  _ok=""
  for _rel in "${PORT_FILES[@]}"; do [[ "$_c" == "templates/$_rel" ]] && _ok=1; done
  [[ -n "$_ok" ]] || strays+="$_c "
done
if [[ -n "$strays" ]]; then
  file_sync_escalation "GATE FAIL — the porter changed file(s) that are not one of the overrides: $strays" "$BRANCH" "$port_files_ml"
  exit 1
fi

synfail=""
for f in "${CHANGED[@]}"; do
  case "$f" in *.sh)
    if ! bash -n "$WORKTREE/$f" 2>>"$LOG_DIR/bash-n.log"; then synfail+="$f "; fi ;;
  esac
done
if [[ -n "$synfail" ]]; then
  file_sync_escalation "GATE FAIL — 'bash -n' syntax error in ported template shell file(s): $synfail (see $LOG_DIR/bash-n.log)" "$BRANCH" "$port_files_ml"
  exit 1
fi

# Pushing publishes every commit, not only the final tree, so the scan reads each commit the hub does
# not have: its added lines and its message. Removed and context lines are public already. A merge
# commit is read as a combined diff, where `++` marks a line neither parent had. A scan that cannot
# run blocks the port.
scan_file="$LOG_DIR/leak-scan.txt"
if ! {
  git -C "$WORKTREE" log --no-merges -p --text --no-color --no-ext-diff --no-textconv --format= "origin/main..$BRANCH" \
    | LC_ALL=C awk '/^diff /{h=0} /^@@/{h=1;next} h && /^\+/{print substr($0,2)}' &&
  git -C "$WORKTREE" log --merges --cc --text --no-color --no-ext-diff --no-textconv --format= "origin/main..$BRANCH" \
    | LC_ALL=C awk '/^diff /{h=0} /^@@/{h=1;next} h && /^\+\+/{print substr($0,3)}' &&
  git -C "$WORKTREE" log --no-color --format='commit message: %B' "origin/main..$BRANCH"
} > "$scan_file" 2>>"$LOG_DIR/git.log"; then
  file_sync_escalation "GATE FAIL: could not read the port's commits for the identity scan (see $LOG_DIR/git.log)." "$BRANCH" "$port_files_ml"
  exit 1
fi
leaks="$(forbidden_hits < "$scan_file")"; leak_rc=$?
if [[ "$leak_rc" -ne 1 ]]; then
  file_sync_escalation "GATE FAIL: the port's ADDED lines or commit messages contain FORBIDDEN identity string(s). Every commit is scanned, so rewrite the one that holds it. Sample: $(head -3 <<<"$leaks" | tr '\n' ' ' | cut -c1-200)" "$BRANCH" "$port_files_ml"
  exit 1
fi

run_scaffold_suite() {  # templates_tree label -> prints failing test names
  local troot="$1" label="$2" ws t name fails=""
  ws="$(mktemp -d)"
  mkdir -p "$ws/scripts" "$ws/governor" "$ws/queue"
  cp -R "$troot/govern"  "$ws/scripts/govern"  2>/dev/null || { rm -rf "$ws"; echo "__BUILD_FAIL__"; return; }
  cp -R "$troot/lib"     "$ws/scripts/lib"     2>/dev/null || true
  [[ -d "$troot/worktree" ]] && cp -R "$troot/worktree" "$ws/scripts/worktree"
  [[ -d "$troot/githooks" ]] && cp -R "$troot/githooks" "$ws/.githooks"
  [[ -d "$troot/governor" ]] && cp -R "$troot/governor/." "$ws/governor/"
  [[ -d "$troot/hooks" ]] && cp "$troot/hooks/"*.sh "$ws/scripts/" 2>/dev/null || true
  if [[ -f "$troot/lib/workspace.sh" ]]; then
    sed -e 's/__META_NAME__/scaffoldws/g' -e 's/__GITHUB_ORG__/scaffoldorg/g' \
        -e 's/__REPOS__/alpha web/g' -e 's/__REPO_CMDS__/"echo alpha" "echo web"/g' \
        -e 's/__REPO_PORTS__/3000 3001/g' -e 's/__GOVERN_MERGE_REPOS__/alpha/g' \
        -e "s#__WORKTREE_BASE__#$ws/wt#g" \
        "$troot/lib/workspace.sh" > "$ws/scripts/lib/workspace.sh"
  fi
  [[ -d "$ws/scripts/govern/test" ]] || { rm -rf "$ws"; echo "__BUILD_FAIL__"; return; }
  for t in "$ws/scripts/govern/test/"test-*.sh; do
    [[ -f "$t" ]] || continue
    name="$(basename "$t")"
    bash "$t" >"$LOG_DIR/scaffold-$label-$name.log" 2>&1; rc=$?
    # rc=77 is a well-known SKIP (test-update-channel from a non-hub checkout, test-sync-port
    # when the porter prompt isn't present) — treat as skip, not fail.
    [[ "$rc" -eq 0 || "$rc" -eq 77 ]] || fails+="$name "
  done
  rm -rf "$ws"
  echo "$fails"
}
scaffold_cmd="${GOVERN_SCAFFOLD_TEST_CMD:-}"
if [[ -n "$scaffold_cmd" ]]; then
  "$scaffold_cmd" "$WORKTREE/templates"; scaffold_rc=$?
  if [[ "$scaffold_rc" -ne 0 ]]; then
    file_sync_escalation "GATE FAIL — scaffold test failed (rc=$scaffold_rc; see $LOG_DIR/scaffold-*.log)." "$BRANCH" "$port_files_ml"
    exit 1
  fi
else
  base_tmp="$(mktemp -d)"
  if git -C "$TEMPLATE_REPO_DIR" archive origin/main templates 2>/dev/null | tar -x -C "$base_tmp" 2>/dev/null && [[ -d "$base_tmp/templates/govern" ]]; then
    baseline_fails="$(run_scaffold_suite "$base_tmp/templates" base)"
  else
    baseline_fails=""; govern::log "sync-port: could not build baseline scaffold (git archive origin/main) — treating baseline as clean"
  fi
  rm -rf "$base_tmp"
  ported_fails="$(run_scaffold_suite "$WORKTREE/templates" ported)"
  if [[ "$ported_fails" == *"__BUILD_FAIL__"* ]]; then
    file_sync_escalation "GATE FAIL — could not build a scaffold workspace from the ported templates." "$BRANCH" "$port_files_ml"
    exit 1
  fi
  newfails=""
  for f in $ported_fails; do
    case " $baseline_fails " in *" $f "*) : ;; *) newfails+="$f " ;; esac
  done
  if [[ -n "$newfails" ]]; then
    file_sync_escalation "GATE FAIL — the port NEWLY broke scaffold test(s): $newfails (see $LOG_DIR/scaffold-ported-*.log)." "$BRANCH" "$port_files_ml"
    exit 1
  fi
  [[ -n "$ported_fails" ]] && govern::log "sync-port: scaffold layout-sensitive pre-existing failures IGNORED (also fail on the pre-port baseline): $ported_fails"
fi

# ── 4. gate PASSED → push (posture-aware) + open the PR against the canonical hub ──
# Decide the push destination + PR head namespace from the access posture derived above.
# fork_funnel=1 ONLY on an affirmative no-push signal; head_owner="" ⇒ same-repo (bare head).
fork_funnel=0
head_owner=""
if [[ -n "$ORIGIN_SLUG" ]]; then
  case "$VIEWER_PERM" in
    ADMIN|MAINTAIN|WRITE) head_owner="${ORIGIN_SLUG%%/*}" ;;  # push to origin; head under its owner
    READ|TRIAGE|NONE)     fork_funnel=1 ;;                    # no push → gh repo fork funnel
    *)                    head_owner="${ORIGIN_SLUG%%/*}" ;;  # unknown perm → historical direct push
  esac
fi

# The actual git push. Skipped under GOVERN_NO_PUSH=1 (tests / offline) exactly like every other
# governor writer — the PR-create seam is still exercised so the funnel logic stays verifiable.
if [[ "$fork_funnel" -eq 1 ]]; then
  # plain-clone: no push access to origin → fork it under the operator's login, push the branch there.
  own_login="$(govern::_own_login || true)"
  if [[ -z "$own_login" ]]; then
    file_sync_escalation "gate PASSED but no push access to $ORIGIN_SLUG and could not resolve your gh login to open a fork (is 'gh auth' set up?)." "$BRANCH" "$port_files_ml"
    exit 1
  fi
  fork_slug="$own_login/${ORIGIN_SLUG##*/}"
  head_owner="$own_login"
  # `gh repo fork` is idempotent (an already-existing fork is fine) and routes through GH_BIN (stubbed
  # in tests). It is the mechanism that makes the cross-repo PR possible, so it runs even under NO_PUSH.
  if ! "$GH_BIN" repo fork "$ORIGIN_SLUG" --clone=false >>"$LOG_DIR/gh.log" 2>&1; then
    file_sync_escalation "gate PASSED but 'gh repo fork $ORIGIN_SLUG' failed (see $LOG_DIR/gh.log)." "$BRANCH" "$port_files_ml"
    exit 1
  fi
  if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]]; then
    # A freshly-created fork can lag a moment before it accepts a push — retry briefly.
    fork_url="https://github.com/${fork_slug}.git"
    pushed=0
    for _try in 1 2 3 4 5; do
      if git -C "$WORKTREE" push -q "$fork_url" "refs/heads/$BRANCH:refs/heads/$BRANCH" 2>>"$LOG_DIR/git.log"; then pushed=1; break; fi
      sleep 3
    done
    if [[ "$pushed" -ne 1 ]]; then
      file_sync_escalation "gate PASSED, fork $fork_slug ensured, but pushing $BRANCH to the fork failed (see $LOG_DIR/git.log)." "$BRANCH" "$port_files_ml"
      exit 1
    fi
  fi
else
  # direct-access / operator-owns-origin (their fork): push the branch to origin as before.
  if [[ "${GOVERN_NO_PUSH:-0}" != "1" ]]; then
    if ! git -C "$WORKTREE" push -q -u origin "$BRANCH" 2>>"$LOG_DIR/git.log"; then
      file_sync_escalation "gate PASSED but 'git push' of $BRANCH failed (see $LOG_DIR/git.log)." "$BRANCH" "$port_files_ml"
      exit 1
    fi
  fi
fi

# Head ref: cross-repo (owner:branch) when the branch lives OUTSIDE the canonical hub, else bare.
canon_owner="${CANONICAL_SLUG%%/*}"
if [[ -n "$head_owner" && "$head_owner" != "$canon_owner" ]]; then
  head_ref="$head_owner:$BRANCH"
else
  head_ref="$BRANCH"
fi


pr_title="sync: port local overrides into templates ($NFILES file(s))"
pr_body="Ported from a workspace's overrides of plugin files (sync-port.sh).

Overrides ported:
$(printf -- '- %s\n' "${PORT_FILES[@]}")

Validated: only these files changed, bash -n, forbidden-identity-strings gate (added lines and commit messages), scaffold govern test suite.

🤖 Generated with sync-port.sh"
pr_url="$("$GH_BIN" pr create --repo "$CANONICAL_SLUG" --base main --head "$head_ref" \
           --title "$pr_title" --body "$pr_body" 2>>"$LOG_DIR/gh.log")"
gh_rc=$?
if [[ "$gh_rc" -ne 0 || -z "$pr_url" ]]; then
  file_sync_escalation "gate PASSED, branch pushed, but 'gh pr create' failed (rc=$gh_rc; see $LOG_DIR/gh.log)." "$BRANCH" "$port_files_ml"
  exit 1
fi
pr_num="$(printf '%s' "$pr_url" | grep -oE '[0-9]+$' || true)"
govern::log "sync-port: opened $CANONICAL_SLUG PR #$pr_num (head $head_ref) — $pr_url"
rm -f "$STATE_FILE"
# Only the worktree --prepare made is removed; the branch stays. The checkout is clean (checked above),
# so no --force: git refuses if something changed since, and the folder is then kept.
case "$WORKTREE" in
  "$LOG_DIR"/port-*) git -C "$TEMPLATE_REPO_DIR" worktree remove "$WORKTREE" 2>>"$LOG_DIR/git.log" \
    || govern::log "sync-port: kept the worktree $WORKTREE (git would not remove it; see $LOG_DIR/git.log)" ;;
esac
echo "sync-port: ported $NFILES override(s) → $CANONICAL_SLUG PR #$pr_num ($pr_url) — opened for HUMAN review, not merged."
exit 0
