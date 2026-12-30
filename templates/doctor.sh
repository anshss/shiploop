#!/usr/bin/env bash
# Verify the meta-repo workspace is healthy. Pass/warn/fail per check.
set -uo pipefail

# MECH: the tree this script sits in (scripts/ in a workspace copy, templates/ when the plugin
# serves it); its sibling mechanism files live there. ROOT: the workspace, which is MECH's parent
# for a workspace copy and GOVERN_WS_ROOT when the runner (lib/hub-resolve.sh) serves it, which it
# marks by exporting SHIPLOOP_PLUGIN_ROOT.
MECH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$MECH/.." && pwd)"
[ -f "$ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ROOT="${GOVERN_WS_ROOT:-$ROOT}"

# ── workspace config ──
# shellcheck source=/dev/null
if [ -f "$MECH/lib/workspace-lib.sh" ]; then source "$MECH/lib/workspace-lib.sh" "$ROOT"; else source "$ROOT/scripts/lib/workspace.sh"; fi

# ── worktree env (no-op in main checkout) ──
# shellcheck source=/dev/null
[ -f "$ROOT/worktree.env" ] && source "$ROOT/worktree.env"

# ── shared hub resolution (one candidate list for update-channel + knob drift) ──
# shellcheck source=/dev/null
[ -f "$MECH/lib/hub-resolve.sh" ] && source "$MECH/lib/hub-resolve.sh"

SLOT="${WORKTREE_SLOT:-0}"

PASS=0; WARN=0; FAIL=0; INFO=0
ok()      { echo "  ✓ $1"; PASS=$((PASS+1)); }
warn()    { echo "  ⚠ $1"; WARN=$((WARN+1)); }
fail()    { echo "  ✗ $1"; FAIL=$((FAIL+1)); }
info()    { echo "  · $1"; INFO=$((INFO+1)); }
section() { echo ""; echo "── $1 ──"; }

# The install profile (lib/profile.sh, resolved when workspace-lib.sh was sourced above). A thin
# install needs neither gh nor a root remote for what it runs (worktrees, learnings, the ability
# habit), so their absence there is information, not a warning.
PROFILE="${SHIPLOOP_PROFILE:-full}"
thin_info_or() { # <warn|fail> <message>: info in a thin install, else the given level
  if [ "$PROFILE" = "thin" ]; then info "$2"; else "$1" "$2"; fi
}

# ── Tooling ──
section "tooling"
command -v node >/dev/null   && ok "node $(node -v)"        || warn "node missing"
command -v git  >/dev/null   && ok "git $(git --version | awk '{print $3}')" || fail "git missing"
if command -v gh >/dev/null; then
  if gh auth status >/dev/null 2>&1; then ok "gh authenticated"; else thin_info_or warn "gh installed but not authenticated (run 'gh auth login'; workers need it to open PRs)"; fi
else thin_info_or fail "gh missing (brew install gh / https://cli.github.com; workers need it to open PRs)"; fi
command -v curl >/dev/null && ok "curl" || fail "curl missing"
command -v jq   >/dev/null && ok "jq"   || warn "jq missing: hard-required by every govern script (resolve-ticket.sh, pre-dispatch-check.sh, ... fail closed at startup); also used by the worktree registry"

# Root package manager
case "$ROOT_PM" in
  npm)  command -v npm  >/dev/null && ok "npm $(npm -v)"   || warn "npm missing" ;;
  pnpm) command -v pnpm >/dev/null && ok "pnpm"            || warn "pnpm missing" ;;
  yarn) command -v yarn >/dev/null && ok "yarn"            || warn "yarn missing" ;;
  bun)  command -v bun  >/dev/null && ok "bun"             || warn "bun missing" ;;
  *)    warn "unknown ROOT_PM '$ROOT_PM'" ;;
esac

# ── Install profile and components ──
section "shiploop components (profile: $PROFILE)"
if [ -f "$MECH/lib/profile.sh" ] && command -v shiploop_components >/dev/null 2>&1; then
  _on=""; _off=""
  while read -r _sw _t _f; do
    [ -n "$_sw" ] || continue
    if shiploop_switch_on "$_sw"; then _on="$_on ${_sw}"; else _off="$_off ${_sw}"; fi
  done < <(shiploop_components)
  info "on: ${_on# }"
  info "off: ${_off# }"
  info "switch one with a line in scripts/lib/workspace.sh (the commented switches there), or SHIPLOOP_PROFILE=full for every component"
fi

# ── Sub-repos ──
section "sub-repos"
for sub in "${REPOS[@]}"; do
  if [ -d "$ROOT/$sub/.git" ]; then
    ok "$sub/ present (git repo)"
  elif [ -d "$ROOT/$sub" ]; then
    warn "$sub/ exists but not a git repo"
  else
    fail "$sub/ missing — clone the sub-repo into this folder"
  fi
done

# ── Env files ──
section "env files"
check_env() {
  local sub="$1" env_dir="$2"
  if [ -f "$ROOT/$env_dir/.env" ] || [ -f "$ROOT/$env_dir/.env.local" ]; then
    ok "$sub/ has .env or .env.local"
  elif [ -f "$ROOT/$env_dir/.env.example" ]; then
    warn "$sub/.env missing (copy $env_dir/.env.example)"
  else
    thin_info_or warn "$sub/.env missing and no .env.example (nothing to copy; fine for a repo that reads no env)"
  fi
}
# Check each sub-repo's root for an env file (convention: .env at sub-repo root).
for sub in "${REPOS[@]}"; do
  check_env "$sub" "$sub"
done

# ── Ports ──
section "ports (free or in-use by dev server)"
for repo in "${REPOS[@]}"; do
  port=$(wsp_repo_port "$repo" "$SLOT")
  [ -n "$port" ] || continue
  if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    # sed slice instead of `| head -1`: sed drains the pipe fully, so lsof can never
    # get SIGPIPEd by an early-exit consumer under pipefail.
    pid=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN -t 2>/dev/null | sed -n '1p')
    cmd=$(ps -p "$pid" -o comm= 2>/dev/null | xargs basename 2>/dev/null || echo "?")
    ok "$repo port $port in use by $cmd (pid $pid)"
  else
    ok "$repo port $port free"
  fi
done

# ── Workspace config ──
section "workspace"
[ -f "$ROOT/package.json" ] && ok "root package.json present" || warn "root package.json missing"
[ -f "$ROOT/scripts/lib/workspace.sh" ] && ok "scripts/lib/workspace.sh present" || fail "scripts/lib/workspace.sh missing — run meta-repo setup"

# Git-hooks enforcement: the harness activates .githooks/ via core.hooksPath (pre-push guard +
# commit-attribution). If it's unset (e.g. a fresh clone that never ran setup's git config step),
# the enforcement is silently inert — warn with the one-liner to activate it.
hooks_path="$(git -C "$ROOT" config --get core.hooksPath 2>/dev/null || true)"
if [ "$hooks_path" = ".githooks" ]; then
  ok "core.hooksPath = .githooks (push guard + attribution active)"
elif [ -z "$hooks_path" ]; then
  warn "core.hooksPath unset — run 'git config core.hooksPath .githooks' in the harness root to activate .githooks/"
else
  warn "core.hooksPath = '$hooks_path' (expected .githooks) — harness push guard/attribution may be inactive"
fi

# Root remote: the governor pushes meta-repo runtime artifacts (tickets.md CAS,
# harness commits) to the root's `origin` and cross-driver ticket sync relies on
# it. A wrap-in-place scaffold can leave the root remote-less ("skip for now"), which
# silently DISABLES those paths — surface it as a first-class status line, not a
# buried caveat.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  if [ -n "$(git -C "$ROOT" remote 2>/dev/null)" ]; then
    ok "root has a git remote ($(git -C "$ROOT" remote | tr '\n' ' '))"
  else
    thin_info_or warn "root has no remote: governor CAS pushes and cross-driver ticket sync are DISABLED"
  fi
else
  warn "root is not a git repo yet — run setup's git-init step"
fi

# ── Sub-repo commit hooks (attribution + optional pre-commit) ──
# The root core.hooksPath above says NOTHING about sub-repo hook state: each sub-repo is an
# independent git repo, and a framework reinstall (husky's `prepare` on `npm install`) silently
# regenerates its hooks dir, wiping the attribution/pre-commit hooks the harness installs there.
# Audit each sub-repo's RESOLVED hooks dir against .githooks/ so a stubbed repo is visible. The
# fix is to re-run the installers — `/shiploop:update` (or `worktree:new`) does that.
section "sub-repo commit hooks"
if [ -f "$MECH/lib/githooks.sh" ]; then
  # shellcheck source=/dev/null
  source "$MECH/lib/githooks.sh"
  for sub in "${REPOS[@]}"; do
    subdir="$ROOT/$sub"
    { [ -d "$subdir/.git" ] || [ -f "$subdir/.git" ]; } || continue
    while read -r _hook _state; do
      case "$_hook:$_state" in
        prepare-commit-msg:match)    ok   "$sub: attribution hook installed" ;;
        prepare-commit-msg:mismatch) warn "$sub: attribution hook STUBBED/stale (a husky/framework reinstall wiped it?) — re-run installers ('$ROOT_PM run doctor' won't fix; run /shiploop:update or recreate the worktree)" ;;
        prepare-commit-msg:absent)   warn "$sub: attribution hook missing — re-run installers (/shiploop:update or worktree:new)" ;;
        prepare-commit-msg:skip)     : ;;   # not a git repo / no canonical source — nothing to assert
        pre-commit:stale-ours)       warn "$sub: workspace pre-commit hook stale (drifted from the plugin's) — re-run installers (/shiploop:update)" ;;
        pre-commit:*)                : ;;   # match/foreign/absent/skip are all acceptable (pre-commit is optional + chain-safe)
      esac
    done < <(audit_subrepo_hooks "$ROOT" "$subdir")
  done
else
  warn "lib/githooks.sh missing beside doctor.sh — cannot audit sub-repo commit hooks"
fi

# Git drift across the checkout (root + every sub-repo): off-main branch, dirty
# tree, and ahead/behind vs the tracked upstream. Pure read.
git_drift() {
  local label="$1" dir="$2"
  [ -d "$dir/.git" ] || [ -f "$dir/.git" ] || { warn "$label: not a git repo"; return; }
  local br dirty ahead behind upstream
  br=$(git -C "$dir" branch --show-current 2>/dev/null)
  [ -n "$br" ] || br="(detached)"
  dirty=$(git -C "$dir" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
  ahead=0; behind=0
  if upstream=$(git -C "$dir" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null); then
    ahead=$(git -C "$dir" rev-list --count "$upstream..HEAD" 2>/dev/null || echo 0)
    behind=$(git -C "$dir" rev-list --count "HEAD..$upstream" 2>/dev/null || echo 0)
  fi
  local msg="$label on $br"
  [ "$dirty" != "0" ] && msg="$msg, $dirty dirty"
  [ "${ahead:-0}" -gt 0 ] 2>/dev/null && msg="$msg, +$ahead ahead"
  [ "${behind:-0}" -gt 0 ] 2>/dev/null && msg="$msg, -$behind behind"
  if [ "$dirty" = "0" ] && [ "${ahead:-0}" -eq 0 ] && [ "${behind:-0}" -eq 0 ]; then
    ok "$msg (clean)"
  else
    warn "$msg"
  fi
}
git_drift "root" "$ROOT"
for sub in "${REPOS[@]}"; do git_drift "$sub" "$ROOT/$sub"; done

# Dependency drift (node_modules vs package.json) — a declared-but-uninstalled
# dep crashes the dev server with "Cannot find module" at runtime. Pure probe
# from scripts/lib/preflight.sh.
# shellcheck source=/dev/null
if [ -f "$MECH/lib/preflight.sh" ]; then
  source "$MECH/lib/preflight.sh"
  for sub in "${REPOS[@]}"; do
    [ -f "$ROOT/$sub/package.json" ] || continue
    missing=$(preflight_missing_deps "$ROOT/$sub") || continue   # return 2 → skip (no node / no pkg)
    if [ "$missing" = "__NO_NODE_MODULES__" ]; then
      warn "$sub: node_modules absent — run install in $sub/"
    elif [ -n "$missing" ]; then
      warn "$sub: declared deps not installed: $missing (run install in $sub/)"
    else
      ok "$sub: node_modules satisfies package.json"
    fi
  done
fi

# ── Worktrees ──
section "worktrees"
# Read the registry through registry.sh, never by jq against $ROOT/.worktrees/registry.json
# directly. The library refuses to operate when this scripts/ copy resolves WT_ROOT into a
# linked worktree (its guard prints the reason to stderr); a direct read bypasses that guard
# and would print scoped/wrong data as if it were the real registry state. Check the guard
# FIRST — before any file-existence test, which from inside a worktree would silently fall
# through to the "registry missing" warn and exit 0. On refusal, abort nonzero.
if ! source "$MECH/worktree/lib/registry.sh"; then
  fail "worktree registry unusable from this context — see the refusal above; aborting"
  exit 1
fi
if command -v jq >/dev/null 2>&1 && [ -f "$WT_REGISTRY" ]; then
  count=$(wt_registry_read | jq '[.slots | to_entries[] | select(.key != "0")] | length')
  if [ "$count" -eq 0 ]; then
    ok "no worktrees registered (slot 0 only)"
  else
    ok "$count worktree(s) registered"
    while IFS=$'\t' read -r slot name path; do
      if [ -d "$path" ]; then
        ok "slot $slot: $name → $path"
      else
        warn "slot $slot: $name → $path (orphaned, run $ROOT_PM run worktree:status -- --gc)"
      fi
    done < <(wt_registry_read | jq -r '.slots | to_entries[] | select(.key != "0") | [.key, .value.name, .value.path] | @tsv')
  fi
elif command -v jq >/dev/null 2>&1 && [ -z "$(ls -A "${WORKTREE_BASE:-/nonexistent}" 2>/dev/null)" ]; then
  # No registry and nothing under the worktree base: no worktree:new has run yet (it creates the
  # registry), which is a new workspace's normal state.
  ok "no worktrees yet (the first worktree:new creates the registry)"
else
  warn "jq unavailable: worktree state unknown"
fi

# Worktree base trust: outside the workspace root, a worker's Read/Write/Edit under it need
# permissions.additionalDirectories (written by scaffold's settings/settings-merge components),
# which Claude Code only applies once this workspace has been through the trust dialog. Detect the
# accepted state from ~/.claude.json's projects[<repo-root>].hasTrustDialogAccepted when it's
# readable; when it isn't (no jq, no file, key absent), print the line anyway rather than staying
# silent about a grant that may not be active yet. Inside the workspace root (the default since
# this ticket), no trust step is needed at all, so the whole check is skipped.
if [ "${GOVERN_DOCTOR_WORKTREE_TRUST:-1}" != "0" ]; then
  case "$WORKTREE_BASE" in
    "$ROOT"|"$ROOT"/*) : ;;   # inside the workspace root — covered by the working-directory grant
    *)
      trust_state="unknown"
      if command -v jq >/dev/null 2>&1 && [ -f "$HOME/.claude.json" ]; then
        # NOT `.hasTrustDialogAccepted // "unknown"`: jq's `//` treats an explicit `false` the
        # same as absent/null and would report every untrusted workspace as "unknown" — check
        # `has()` instead so a real `false` (untrusted) is distinguished from no recorded state.
        trust_state="$(jq -r --arg p "$ROOT" \
          '(.projects[$p] // {}) as $proj | if ($proj | type) == "object" and ($proj | has("hasTrustDialogAccepted")) then ($proj.hasTrustDialogAccepted | tostring) else "unknown" end' \
          "$HOME/.claude.json" 2>/dev/null || echo unknown)"
      fi
      case "$trust_state" in
        true)  ok "worktree base $WORKTREE_BASE is outside the workspace and trusted (additionalDirectories active)" ;;
        false) warn "worktree base $WORKTREE_BASE is outside the workspace and NOT trusted yet — accept the trust dialog once, or in a headless/CI session set projects[\"$ROOT\"].hasTrustDialogAccepted to true in ~/.claude.json, for permissions.additionalDirectories to grant workers Read/Write/Edit there" ;;
        *)     warn "worktree base $WORKTREE_BASE is outside the workspace — trust state unknown (no jq or no ~/.claude.json entry); trust this workspace once so permissions.additionalDirectories grants workers Read/Write/Edit there" ;;
      esac
      ;;
  esac
fi

# ── Project-specific doctor hook ──
# If the project provides scripts/lib/doctor-extra.sh, source it here.
# That file can add project-specific checks (e.g. blockchain/RPC health,
# ORM migration drift, cloud CLI auth, database reachability) using
# the same ok/warn/fail/section helpers defined above.
# shellcheck source=/dev/null
if [ -f "$ROOT/scripts/lib/doctor-extra.sh" ]; then
  source "$ROOT/scripts/lib/doctor-extra.sh"
fi

# ── Base branch CI: is main red before this session builds on it? ──
# Advisory only: reuses preflight-base-ci.sh (the governor's own run-start gate) so a plain
# session learns it is about to build on a red base without needing to know the dispatch path
# exists at all. Never duplicates its logic here; the script itself already fails open (exit 0) on
# everything that is not an unambiguous red: gh missing, gh unauthenticated, no CI configured, no
# runs yet, an in-progress run, or an API error. Kill switch: GOVERN_DOCTOR_BASE_CI=0.
if [ "${GOVERN_DOCTOR_BASE_CI:-1}" != "0" ] && [ -f "$MECH/govern/preflight-base-ci.sh" ]; then
  _bci_out="$(GOVERN_WS_ROOT="$ROOT" bash "$MECH/govern/preflight-base-ci.sh" 2>&1)"; _bci_rc=$?
  # rc 0 covers green, no CI configured, gh missing, and offline: none of those are evidence of
  # anything wrong locally, so this check stays COMPLETELY silent (no section, nothing) exactly like
  # preflight-base-ci.sh's own fail-open contract, and must never itself break doctor on a flake.
  if [ "$_bci_rc" -eq 2 ]; then
    section "base branch CI"
    # Here-strings, not `printf | grep -m1`/`printf | tail`: $_bci_out is already fully
    # collected, so no live producer remains for an early-exit consumer to SIGPIPE.
    _bci_line="$(grep -m1 'CI-RED' <<< "$_bci_out" || tail -1 <<< "$_bci_out")"
    _bci_line="${_bci_line#*preflight: }"
    warn "$_bci_line (building on it now would inherit the break)"
  fi
fi

# ── Context budget — is CLAUDE.md over the per-turn budget? ──
# CLAUDE.md is re-sent on EVERY turn of EVERY session, so an over-budget file is a permanent tax
# charged to work that never touches the topic. This used to be enforced only inside a per-ticket
# bookkeep, which coupled context hygiene to dispatch volume: stop dispatching and the file grows
# unchecked. A FAILING check here (not a warning) is the decoupling — the fix is one command.
# Folds in what govern:context-budgets reported before it was folded away: the per-section
# lesson cap (informational, nothing ever moves automatically) on top of the total budget.
if [ -f "$ROOT/CLAUDE.md" ]; then
  section "context budget"
  _cb_budget="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
  _cb_size="$(wc -c < "$ROOT/CLAUDE.md" 2>/dev/null | tr -d '[:space:]')"
  _cb_size="${_cb_size:-0}"
  if [ "$_cb_size" -gt "$_cb_budget" ]; then
    fail "CLAUDE.md is $_cb_size chars, over the $_cb_budget budget (re-sent every turn): run '/shiploop:compress' to work through the compression candidates. Nothing is ever moved automatically."
    if [ -f "$ROOT/governor/claudemd-trim-proposals.md" ]; then
      _cb_props="$(grep -c '^- `' "$ROOT/governor/claudemd-trim-proposals.md" 2>/dev/null || true)"
      _cb_props="${_cb_props:-0}"
      warn "CLAUDE.md $_cb_size/$_cb_budget chars, $_cb_props compression candidate(s) pending in governor/claudemd-trim-proposals.md: run '/shiploop:compress'"
    fi
  else
    ok "CLAUDE.md $_cb_size/$_cb_budget chars"
  fi
  # Per-section cap (GOVERN_LESSON_MAX_CHARS): informational only — a single oversized section is
  # a per-turn tax too, and the trim candidates file already ranks it. Nothing is ever moved.
  _cb_cap="${GOVERN_LESSON_MAX_CHARS:-600}"
  _cb_over="$(awk -v cap="$_cb_cap" '
    /^## / { if (h != "") { if (n > cap) over++ } ; h = $0; n = length($0) + 1; next }
    h != "" { n += length($0) + 1 }
    END { if (h != "" && n > cap) over++; print over + 0 }
  ' "$ROOT/CLAUDE.md" 2>/dev/null || echo 0)"
  if [ "${_cb_over:-0}" -gt 0 ]; then
    thin_info_or warn "$_cb_over CLAUDE.md section(s) exceed GOVERN_LESSON_MAX_CHARS=$_cb_cap chars (informational): run '/shiploop:compress'"
  fi
fi

# Every other file a session loads: in-repo, on-touch and hook rows each carry their own budget (the
# root file's verdict is the check above). govern:trim --targets does the listing, so doctor and
# the compress playbook read the same table. MEMORY.md and the user-global CLAUDE.md are listed for
# their size only.
if [ -f "$MECH/govern/claudemd-trim.sh" ] && [ -f "$ROOT/CLAUDE.md" ]; then
  _lf_rows="$(GOVERN_WS_ROOT="$ROOT" bash "$MECH/govern/claudemd-trim.sh" --targets 2>/dev/null | tail -n +2)"
  _lf_n=0; _lf_over=0
  while read -r _lf_size _lf_bud _lf_state _lf_class _lf_name _lf_rest; do
    [ -n "$_lf_name" ] || continue
    if [ "$_lf_state" = "report-only" ]; then
      info "$_lf_name $_lf_size chars (loaded every turn; no budget)"
      continue
    fi
    case "$_lf_class" in
      in-repo|on-touch|hook)
        _lf_n=$((_lf_n+1))
        if [ "$_lf_state" = "over" ]; then
          _lf_over=$((_lf_over+1))
          warn "$_lf_name is $_lf_size chars, over its $_lf_bud budget ($_lf_class): run '/shiploop:compress'"
        fi
        ;;
    esac
  done <<EOF
$_lf_rows
EOF
  if [ "$_lf_over" -eq 0 ]; then ok "$_lf_n loaded files within budget"; fi
fi

# ── Escalations awaiting an operator answer ──
# A parked escalation sits in governor/escalations.md "## Open" until the operator answers it;
# nothing else surfaces the count outside a run. Read through govern::escalations_open_ndjson
# (the same parser escalations-emit-pending.sh uses, so the two can never disagree) in a subshell,
# so common.sh's `set -e` never leaks into this script's continue-on-error flow.
if [ -f "$ROOT/governor/escalations.md" ] && [ "${GOVERN_SESSION_RECONCILE:-1}" != "0" ]; then
  section "escalations"
  # The count runs in a subshell so common.sh's `set -e` can never leak into this script's
  # continue-on-error flow; every failure mode degrades to a count of 0.
  _esc_n="$( { source "$MECH/govern/lib/common.sh" >/dev/null 2>&1 || true
               govern::escalations_open_ndjson 2>/dev/null \
                 | jq -s '[.[] | select((.answer // "") == "" or (.answer | test("\\(operator\\)")))] | length' 2>/dev/null; } || echo 0 )"
  _esc_n="${_esc_n:-0}"
  case "$_esc_n" in (*[!0-9]*|"") _esc_n=0 ;; esac
  if [ "$_esc_n" -gt 0 ]; then
    warn "$_esc_n open escalation(s) awaiting an operator answer (governor/escalations.md ## Open; pending-escalations.json has the machine-readable list)"
  else
    ok "no escalations awaiting an answer"
  fi
fi

# ── Govern config — the smoke config-check.sh used to print ──
# Folded from the retired config-check script: required knobs resolve, no npm script
# or CLAUDE.md rule names a missing file, helper probes return, and the hub-default knob-drift
# advisory. Same contract: a required knob empty or a named script missing is a FAIL; everything
# else is advisory.
section "govern config"
_gov_problems=0
for _k in META_NAME ROOT_PM WORKTREE_BASE; do
  eval "_v=\${$_k:-}"
  if [ -z "$_v" ]; then fail "required knob '$_k' is empty"; _gov_problems=1; fi
done
# A workspace whose repos have no remote is a working one: everything but opening a PR runs.
if [ -z "${GITHUB_ORG:-}" ]; then
  info "GITHUB_ORG is empty: a worker cannot open a PR until the repo has a remote (add one, then set GITHUB_ORG in scripts/lib/workspace.sh)"
fi
# The rung, resolved the way the merge gate resolves it (govern/lib/common.sh): anything but the
# three names, an absent line included, is auto.
case "${GOVERN_AUTONOMY:-}" in observe|pr-only|auto) _rung="$GOVERN_AUTONOMY" ;; *) _rung="auto" ;; esac
case "$_rung" in
  observe) ok "autonomy: observe (workers open draft PRs, nothing merges)" ;;
  pr-only) ok "autonomy: pr-only (workers open PRs, you merge)" ;;
  auto)    ok "autonomy: auto (merge allowlist: ${GOVERN_MERGE_REPOS:-none})" ;;
esac
if [ -n "${GOVERN_MERGE_REPOS:-}" ] && [ "$_rung" != "auto" ]; then
  warn "GOVERN_MERGE_REPOS lists '$GOVERN_MERGE_REPOS' but GOVERN_AUTONOMY is $_rung, so nothing auto-merges: set GOVERN_AUTONOMY to auto in scripts/lib/workspace.sh, or empty the list"
fi
[ "${#REPOS[@]}" -gt 0 ] || { fail "REPOS is empty (no sub-repos configured)"; _gov_problems=1; }

# Named-but-missing scripts (hard problems, two live shapes):
#  (a) a package.json script literally invoking `bash|sh|node <path>` — the path must exist;
#  (b) an `npm run <key>` mention in CLAUDE.md — the key must exist in package.json
#      (GOVERN_CLAUDE_SCRIPT_IGNORE is the declared-exemption escape).
if command -v jq >/dev/null 2>&1 && [ -f "$ROOT/package.json" ]; then
  while IFS=$'\t' read -r skey scmd spath; do
    [ -n "$spath" ] || continue
    [ -f "$ROOT/$spath" ] || { fail "package.json script '$skey' runs '$scmd' but '$spath' does not exist on disk"; _gov_problems=1; }
  done < <(jq -r '.scripts // {} | to_entries[] | [.key, .value, (.value | capture("^(?:bash|sh|node)\\s+(?<p>\\S+)").p // "")] | @tsv' "$ROOT/package.json" 2>/dev/null)
  if [ -f "$ROOT/CLAUDE.md" ]; then
    _claude_ignore=" ${GOVERN_CLAUDE_SCRIPT_IGNORE:-} "
    while IFS= read -r rkey; do
      [ -n "$rkey" ] || continue
      case "$_claude_ignore" in *" $rkey "*) continue ;; esac
      jq -e --arg k "$rkey" '.scripts // {} | has($k)' "$ROOT/package.json" >/dev/null 2>&1 && continue
      # A sub-repo's own script, named where CLAUDE.md lists each repo's commands, is a real one.
      _sub_has=0
      for _sr in "${REPOS[@]}"; do
        [ -f "$ROOT/$_sr/package.json" ] && jq -e --arg k "$rkey" '.scripts // {} | has($k)' "$ROOT/$_sr/package.json" >/dev/null 2>&1 && { _sub_has=1; break; }
      done
      [ "$_sub_has" = 1 ] || \
        { fail "CLAUDE.md references 'npm run $rkey' but package.json has no such script (declare it in GOVERN_CLAUDE_SCRIPT_IGNORE in workspace.sh if deliberate)"; _gov_problems=1; }
    done < <(grep -ohE '(npm|pnpm|yarn) run [A-Za-z0-9:_-]+' "$ROOT/CLAUDE.md" | awk '{print $3}' | sort -u)
  fi
fi

# Hub-default knob drift (advisory): scripts/lib/workspace.sh is copied once at scaffold time and
# never overwritten by an update, so a bumped hub default leaves old workspaces behind silently.
# Compare every `KNOB="${KNOB:-default}"` line in the hub template against the local value.
_hub_ws=""
if command -v jq >/dev/null 2>&1 && command -v hub_resolve_dir >/dev/null 2>&1; then
  _hub_ws="$(hub_resolve_dir templates/lib/workspace.sh 2>/dev/null || true)/templates/lib/workspace.sh"
  [ -f "$_hub_ws" ] || _hub_ws=""
fi
if [ -n "$_hub_ws" ]; then
  _drift_ack=" ${GOVERN_CONFIG_DRIFT_ACK:-} "
  # A knob the install profile sets (lib/profile.sh) takes the profile's value, not the template's;
  # the components section above reports those.
  _profile_knobs=" "
  if command -v shiploop_components >/dev/null 2>&1; then
    while read -r _sw _t _f; do _profile_knobs="$_profile_knobs$_sw "; done < <(shiploop_components)
  fi
  while IFS=$'\t' read -r kname kdefault; do
    [ -n "$kname" ] || continue
    case "$kdefault" in __*__) continue ;; esac
    case "$_drift_ack" in *" $kname "*) continue ;; esac
    case "$_profile_knobs" in *" $kname "*) continue ;; esac
    eval "cur=\${$kname:-$kdefault}"
    [ "$cur" = "$kdefault" ] || warn "knob '$kname' diverges from hub default: local='$cur' hub default='$kdefault' — if deliberate, add it to GOVERN_CONFIG_DRIFT_ACK in workspace.sh to stop this warning"
  done < <(sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)="\$\{[A-Za-z_][A-Za-z0-9_]*:-([^}]+)\}".*/\1\t\2/p' "$_hub_ws" 2>/dev/null)
else
  warn "hub not resolvable (no CLAUDE_PLUGIN_ROOT / GOVERN_UPSTREAM_HARNESS_DIR / ~/.claude/skills/shiploop) — skipped hub-default knob-drift check"
fi

# Externalize-lane combinatorics (advisory): LANE=1 without REPO+SUBREPO no-ops.
if [ "${GOVERN_EXTERNALIZE_LANE:-0}" = "1" ] && { [ -z "${GOVERN_EXTERNALIZE_REPO:-}" ] || [ -z "${GOVERN_EXTERNALIZE_SUBREPO:-}" ]; }; then
  warn "GOVERN_EXTERNALIZE_LANE=1 but REPO/SUBREPO empty — lane no-ops (expected for pure-consumer instances)"
fi

# ── Update channel — is the harness behind the installed hub? ──
# scaffold.sh writes scripts/lib/.harness-version (the hub VERSION this workspace
# was last synced against). If the installed hub is locally resolvable and its
# VERSION file names a newer version, warn that a bump is due. When the hub
# can't be resolved (adopter installed via plugin cache / offline / repo
# elsewhere), degrade to a soft "cannot compare" notice — never an error.
# Hub resolution goes through scripts/lib/hub-resolve.sh — the ONE candidate list,
# shared with the knob-drift check above and the SessionStart digest.
section "update channel"
stamp="$ROOT/scripts/lib/.harness-version"
if [ -f "$stamp" ]; then
  stamp_v="$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$stamp")"
  hub_dir="$(hub_resolve_dir 2>/dev/null || true)"
  hub_v=""
  [ -n "$hub_dir" ] && hub_v="$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$hub_dir/VERSION" 2>/dev/null || true)"
  if [ -z "$hub_v" ]; then
    warn "workspace stamped at $stamp_v — cannot locate the installed hub to compare (soft: not an error)"
  elif [ "$stamp_v" = "$hub_v" ]; then
    ok "harness stamp = hub VERSION = $hub_v (up to date)"
  else
    # Best-effort ordering: if the two are lexicographically or numerically ordered, count releases behind.
    behind=""
    if command -v sort >/dev/null 2>&1; then
      _newer="$(printf '%s\n%s\n' "$stamp_v" "$hub_v" | sort -V | tail -1)"
      if [ "$_newer" = "$hub_v" ]; then behind="behind"; else behind="ahead"; fi
    fi
    if [ "$behind" = "behind" ]; then
      # Name the COMMAND, not the machinery. The old text pointed at a raw
      # `scaffold.sh --component <name>` invocation with an unresolved $HUB and a literal
      # `<name>` the operator had to guess — so the actionable step was effectively hidden,
      # and workspaces sat many releases behind while doctor "warned" every run.
      warn "harness $stamp_v BEHIND hub $hub_v — run /shiploop:update to converge (config, seeds, git hook stubs)"
    elif [ "$behind" = "ahead" ]; then
      warn "harness $stamp_v AHEAD of installed hub $hub_v (dev checkout?)"
    else
      warn "harness stamp $stamp_v ≠ hub $hub_v — versions differ"
    fi
  fi
else
  warn "no scripts/lib/.harness-version stamp — re-run scaffold.sh once to write one (harmless if the hub is unresolvable)"
fi

# ── Copied mechanism files: the plugin serves every mechanism file, so a copy an older scaffold
# installed only shadows it or goes stale. templates/migration/migrate.sh retires them once and
# writes .shiploop/migrated; its --check says whether anything is left.
_migrate="$MECH/migration/migrate.sh"
if [ ! -f "$_migrate" ] && command -v hub_resolve_dir >/dev/null 2>&1; then
  _migrate="$(hub_resolve_dir templates/migration/migrate.sh 2>/dev/null || true)/templates/migration/migrate.sh"
fi
if [ -f "$_migrate" ]; then
  _mline="$(bash "$_migrate" --workspace-dir "$ROOT" --check 2>/dev/null)" && _mrc=0 || _mrc=$?
  case "$_mrc" in
    0) ok "$_mline" ;;
    3) warn "$_mline — run /shiploop:update (the one-time migration; --dry-run shows the plan first)" ;;
    *) warn "could not check for copied mechanism files ($_migrate exited $_mrc)" ;;
  esac
fi

# ── Workspace hooks ──
# What the workspace itself registers that can enter a session: each hook declared in
# scripts/hooks/ (its event, matcher and component, read from its header by lib/profile.sh, which
# scaffold.sh's settings-merge registers), and each command entry in .claude/settings.json or
# settings.local.json the registry does not own, listed as undeclared. Information only.
command -v shiploop_hook_header >/dev/null 2>&1 || { [ -f "$MECH/lib/profile.sh" ] && . "$MECH/lib/profile.sh"; }
_wsh_components=" "
if command -v shiploop_hook_header >/dev/null 2>&1; then
  _wsh_out=""; _wsh_declared=" "
  for _f in "$ROOT"/scripts/hooks/*.sh; do
    [ -f "$_f" ] || continue
    _n="${_f##*/}"
    shiploop_hook_header "$_f" || continue
    if shiploop_hook_event_ok "$_slp_hk_event"; then
      _wsh_out="${_wsh_out}scripts/hooks/$_n: $_slp_hk_event, matcher ${_slp_hk_matcher:-*}, component ${_slp_hk_component:--}"$'\n'
      _wsh_declared="$_wsh_declared$_n "
      [ -z "$_slp_hk_component" ] || _wsh_components="$_wsh_components$_slp_hk_component "
    else
      _wsh_out="${_wsh_out}scripts/hooks/$_n is not registered: its header has no '# event:' line naming a hook event"$'\n'
    fi
  done
  if command -v jq >/dev/null 2>&1; then
    for _sf in "$ROOT/.claude/settings.json" "$ROOT/.claude/settings.local.json"; do
      [ -f "$_sf" ] || continue
      while IFS=$'\t' read -r _ev _m _c; do
        [ -n "$_c" ] || continue
        case "$_c" in
          "$SHIPLOOP_WS_HOOK_CMD_PREFIX"*)
            _n="${_c#"$SHIPLOOP_WS_HOOK_CMD_PREFIX"}"
            case "$_wsh_declared" in
              *" $_n "*) ;;
              *) _wsh_out="${_wsh_out}${_sf##*/} registers scripts/hooks/$_n on $_ev, which scripts/hooks/ no longer declares (settings-merge removes the entry)"$'\n' ;;
            esac ;;
          *)
            [ "${#_c}" -le 160 ] || _c="${_c:0:157}..."
            _wsh_out="${_wsh_out}undeclared in ${_sf##*/}: $_ev, matcher $_m: $_c"$'\n' ;;
        esac
      done < <(jq -r '(.hooks // {}) | to_entries[] | .key as $e
        | (.value | if type == "array" then .[] else empty end)
        | ((.matcher // "") | if . == "" then "*" else . end) as $m
        | (.hooks // [])[] | select(.type == "command")
        | [$e, $m, (.command // "")] | @tsv' "$_sf" 2>/dev/null)
    done
  fi
  if [ -n "$_wsh_out" ]; then
    section "workspace hooks"
    while IFS= read -r _l; do
      [ -z "$_l" ] || info "$_l"
    done <<< "$_wsh_out"
  fi
fi

# ── Knobs nothing reads ──
# Every GOVERN_* / SHIPLOOP_* name this workspace's workspace.sh assigns that no file of the hub
# mentions: a knob set here that no template, hook, command, tool, the scaffold or the two public
# docs reads configures nothing. A name a workspace hook declares as its component is read by the
# hook runner, so it is not listed. The list is computed from the hub at run time, never
# maintained. Information only; nothing is removed, and it prints nothing when every name is read.
_knob_hub=""
if command -v hub_resolve_dir >/dev/null 2>&1; then
  _knob_hub="$(hub_resolve_dir templates/lib/workspace.sh 2>/dev/null || true)"
  [ -d "$_knob_hub/templates" ] || _knob_hub=""
fi
if [ -n "$_knob_hub" ] && [ -f "$ROOT/scripts/lib/workspace.sh" ]; then
  _unread=""
  while IFS= read -r _kn; do
    [ -n "$_kn" ] || continue
    case "$_wsh_components" in *" $_kn "*) continue ;; esac
    if ! grep -rwqF --exclude-dir=test --exclude-dir=migration -- "$_kn" \
         "$_knob_hub/templates" "$_knob_hub/hooks" "$_knob_hub/commands" "$_knob_hub/tools" \
         "$_knob_hub/scaffold.sh" "$_knob_hub/SKILL.md" "$_knob_hub/CONFIGURATION.md" 2>/dev/null; then
      _unread="$_unread $_kn"
    fi
  done < <(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?((GOVERN|SHIPLOOP)_[A-Z0-9_]+)=.*/\2/p' "$ROOT/scripts/lib/workspace.sh" | sort -u)
  if [ -n "$_unread" ]; then
    section "knobs nothing reads"
    for _kn in $_unread; do
      info "$_kn is set in scripts/lib/workspace.sh and no file of the hub reads it"
    done
  fi
fi

# ── Abilities nothing uses ──
# The other side of the ability habit (lib/abilities.sh): the workspace's own scripts, skills and
# commands that nothing calls and no session transcript on disk ever shows in use. Information only;
# nothing is deleted, and there is no time window.
if [ -f "$MECH/lib/abilities.sh" ] && [ "${SHIPLOOP_ABILITY_HABIT:-1}" != "0" ]; then
  # shellcheck source=/dev/null
  . "$MECH/lib/abilities.sh"
  section "abilities never used"
  _plug="${SHIPLOOP_PLUGIN_ROOT:-}"
  [ -n "$_plug" ] || { command -v shiploop_plugin_root >/dev/null 2>&1 && _plug="$(shiploop_plugin_root 2>/dev/null || true)"; }
  _wtb=""; wt_base_outside="${WORKTREE_BASE:-}"
  case "$wt_base_outside" in "$ROOT"|"$ROOT"/*) ;; *) _wtb="$wt_base_outside" ;; esac
  _never="$(shiploop_never_used "$ROOT" "$_plug" "" "$_wtb" 2>/dev/null || true)"
  if [ -z "$_never" ]; then
    info "every script, skill and command of this workspace is called somewhere or has been used"
  else
    while IFS=$'\t' read -r _kind _path; do
      [ -n "$_path" ] || continue
      info "never used: $_path ($_kind: nothing calls it, and no session transcript shows it in use)"
    done <<< "$_never"
  fi
fi

# ── Workspace scripts that name a deleted copy ──
# A workspace-owned file (tracked, outside queue/, governor/, *.md, .shiploop/) that names a
# govern/, worktree/ or hooks/ path under scripts/ that exists neither at the workspace root nor
# under a declared repo: the plugin serves those files now, so the reference silently finds nothing. Information only.
_stale=""
while IFS= read -r _f; do
  case "$_f" in
    queue/*|governor/*|.shiploop/*|*.md|.gitignore|*/.gitignore|package.json|package-lock.json) continue ;;
  esac
  [ -f "$ROOT/$_f" ] || continue
  # A comment line of a shell script is prose, not a call.
  _sh=0
  case "$_f" in *.sh) _sh=1 ;; *) case "$(head -n1 "$ROOT/$_f" 2>/dev/null)" in '#!'*sh*) _sh=1 ;; esac ;; esac
  while IFS=: read -r _ln _hit; do
    [ -n "$_hit" ] || continue
    _hit="${_hit%%[.,;:)\"\']}"
    [ -e "$ROOT/$_hit" ] && continue
    _inrepo=0
    for _sub in "${REPOS[@]}"; do [ -e "$ROOT/$_sub/$_hit" ] && { _inrepo=1; break; }; done
    [ "$_inrepo" = 1 ] && continue
    _stale="$_stale$_f:$_ln ($_hit)"$'\n'
  done < <(awk -v sh="$_sh" '
    sh == 1 && /^[[:space:]]*#/ { next }
    { s = $0; while (match(s, /scripts\/(govern|worktree|hooks)\/[A-Za-z0-9_.\/-]+/)) { print NR ":" substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH) } }
  ' "$ROOT/$_f" 2>/dev/null || true)
done < <(git -C "$ROOT" ls-files 2>/dev/null)
if [ -n "$_stale" ]; then
  section "scripts naming a deleted copy"
  while IFS= read -r _l; do
    [ -n "$_l" ] && info "$_l does not exist"
  done <<< "$_stale"
  info "the plugin serves those files: reach one through scripts/lib/hub-resolve.sh (--run <path> to run a script, or source it the way CONFIGURATION.md shows: export GOVERN_WS_ROOT, source hub-resolve.sh, export SHIPLOOP_PLUGIN_ROOT, then source \"\$(shiploop_resolve \"\$ROOT\" <path>)\")"
fi

# ── Hook errors ──
# The hook runner (lib/hub-resolve.sh) logs every hook that crashed: time, hook, code, last stderr
# line. Count the last week and show the newest.
if [ -s "$ROOT/governor/hook-errors.log" ]; then
  section "hook errors"
  _he_log="$ROOT/governor/hook-errors.log"
  # BSD date takes -v, GNU date takes -d.
  _he_cut="$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)"
  _he_n="$(LC_ALL=C awk -F '\t' -v cut="$_he_cut" '$1 >= cut { n++ } END { print n + 0 }' "$_he_log")"
  _he_new="$(LC_ALL=C awk -F '\t' 'NF >= 3 { t = $1; h = $2; c = $3; m = $4 } END { if (t != "") print t " " h " exit " c (m == "" ? "" : ": " m) }' "$_he_log")"
  if [ "$_he_n" -gt 0 ]; then
    warn "$_he_n hook error(s) in the last 7 days (governor/hook-errors.log); newest: $_he_new"
  else
    ok "no hook errors in the last 7 days (newest: $_he_new)"
  fi
fi

# ── Summary ──
echo ""
echo "── summary ──"
echo "  ✓ pass: $PASS    ⚠ warn: $WARN    ✗ fail: $FAIL    · info: $INFO"
if [ $FAIL -gt 0 ]; then exit 1; fi
