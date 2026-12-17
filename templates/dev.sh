#!/usr/bin/env bash
# Boot dev servers across sub-repos in parallel; tee each one's output to logs/<name>.log.
# Each sub-repo has its own dev command — driven by REPO_CMDS from workspace.sh.
# Do NOT assume one package manager for all: each sub-repo's REPO_CMDS entry handles
# its own PM (npm/pnpm/yarn/bun/make/cargo/go) explicitly.
# usage:  <pm> run dev              # all sub-repos
#         <pm> run dev -- --only a,b   # subset
set -uo pipefail

# MECH: the tree this script sits in (scripts/ in a workspace copy, templates/ when the plugin
# serves it); its sibling mechanism files live there. ROOT: the workspace, which is MECH's parent
# for a workspace copy and GOVERN_WS_ROOT when the runner (lib/hub-resolve.sh) serves it, which it
# marks by exporting SHIPLOOP_PLUGIN_ROOT.
MECH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$MECH/.." && pwd)"
[ -f "$ROOT/scripts/lib/workspace.sh" ] || [ -z "${SHIPLOOP_PLUGIN_ROOT:-}" ] || ROOT="${GOVERN_WS_ROOT:-$ROOT}"
LOGS="$ROOT/logs"
mkdir -p "$LOGS"

# ── workspace config ──
# shellcheck source=/dev/null
if [ -f "$MECH/lib/workspace-lib.sh" ]; then source "$MECH/lib/workspace-lib.sh" "$ROOT"; else source "$ROOT/scripts/lib/workspace.sh"; fi

# ── worktree env (no-op in main checkout) ──
# Inside a per-task worktree this exports WORKTREE_*_PORT + outbound URLs.
# These are the canonical port values for this slot; workspace.sh's wsp_repo_port
# gives the same numbers but worktree.env makes them available as named vars for
# any sub-repo dev command that interpolates them directly (e.g. PORT=... make run).
# shellcheck source=/dev/null
[ -f "$ROOT/worktree.env" ] && source "$ROOT/worktree.env"

# Resolve the worktree slot (0 = main checkout).
SLOT="${WORKTREE_SLOT:-0}"

# ── central port assignment ──
# We intentionally IGNORE each sub-repo's pinned port in its own package.json/Makefile
# (e.g. "next dev --port 3000" hard-coded in a sub-repo dev script) and override here,
# so all worktree slots coexist without collision. Port for repo at this slot =
# wsp_repo_port <repo> <slot>  (base + slot * SLOT_PORT_STEP).
#
# Per-repo dev commands in REPO_CMDS (workspace.sh) must accept a PORT env or explicit
# --port flag so this override reaches the process. See the workspace.sh REPO_CMDS
# comment block for the convention per project type (Next.js, Go, Rust, etc.).

SCOPE="$(wsp_repos_csv)"
while [ $# -gt 0 ]; do
  case "$1" in
    --only) SCOPE="$2"; shift 2 ;;
    -h|--help) echo "usage: $ROOT_PM run dev -- [--only $(wsp_repos_csv)]"; exit 0 ;;
    *) echo "unknown arg: $1"; exit 2 ;;
  esac
done

pids=()
names=()
# Each repo's dev command records its exit status in a file when it ends, so a stop (ctrl-c) still
# knows a command that had already died and exits non-zero for it.
RC_DIR="$(mktemp -d "${TMPDIR:-/tmp}/shiploop-dev.XXXXXX")"
# dead_repos: "<repo>:<status>" for every dev command that has ended with a non-zero status.
dead_repos() {
  local f out=""
  for f in "$RC_DIR"/*.rc; do
    [ -f "$f" ] || continue
    [ "$(cat "$f" 2>/dev/null)" = "0" ] && continue
    out="$out $(basename "$f" .rc):$(cat "$f" 2>/dev/null)"
  done
  printf '%s' "${out# }"
}
cleanup() {
  local dead
  echo ""
  echo "stopping dev servers..."
  for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; done
  sleep 1
  for pid in ${pids[@]+"${pids[@]}"}; do kill -9 "$pid" 2>/dev/null || true; done
  dead="$(dead_repos)"
  rm -rf "$RC_DIR"
  if [ -n "$dead" ]; then
    echo "[dev] dev command(s) that had died: $dead" >&2
    exit 1
  fi
  exit 0
}
trap cleanup INT TERM

run_one() {
  local name="$1"
  local cmd="$2"
  local dir="$ROOT/$name"
  local log="$LOGS/$name.log"
  : > "$log"

  if [ ! -d "$dir" ]; then
    echo "[$name] (directory missing, skipping)"
    return
  fi
  if [ -z "$cmd" ]; then
    echo "[$name] (no dev command configured, skipping)"
    return
  fi

  # The command's own status is PIPESTATUS[0]: the subshell's status would be the read loop's,
  # which is 0 however the command ended.
  (
    cd "$dir" || { echo 1 > "$RC_DIR/$name.rc"; exit 1; }
    bash -c "$cmd" 2>&1 | while IFS= read -r line; do
      printf '[%s] %s\n' "$name" "$line"
      printf '%s\n' "$line" >> "$log"
    done
    rc="${PIPESTATUS[0]}"
    echo "$rc" > "$RC_DIR/$name.rc"
    [ "$rc" -eq 0 ] || echo "[$name] dev command exited with status $rc (log: $log)" >&2
    exit "$rc"
  ) &
  pids+=("$!")
  names+=("$name")
}

# Preflight: free each scoped service's port before binding, so a stale stack
# from a non-clean prior exit (or another terminal on the same port) doesn't
# cause a silent EADDRINUSE that serves stale code. macOS bash 3.2
# has no `xargs -r`, so guard the empty case.
free_port() {
  local port="$1" held_pids
  [ -n "$port" ] || return 0
  held_pids=$(lsof -ti tcp:"$port" 2>/dev/null) || true
  if [ -n "$held_pids" ]; then
    echo "[dev] port $port held by stale PID(s): $held_pids — killing before bind"
    kill -9 $held_pids 2>/dev/null || true
    sleep 0.3
  fi
}

for repo in "${REPOS[@]}"; do
  [[ ",$SCOPE," == *",$repo,"* ]] || continue
  cmd="$(wsp_repo_cmd "$repo")"
  port=$(wsp_repo_port "$repo" "$SLOT")
  # Export the repo's port under its own variable name (wsp_repo_portvar) BEFORE running its dev
  # command: a dev command that interpolates its port var (e.g. `${MYREPO_PORT} --port`) evaluated
  # an ALWAYS-EMPTY variable before this, because nothing exported it into the environment — a
  # refusal-that-exits-0, and worse when the command's own fallback silently binds a default port
  # instead of the slot's advertised one, so every caller pointed at the slot gets
  # connection-refused. A non-resolvable port refuses loudly (skip the repo) rather than exporting
  # an empty or garbage value.
  portvar="$(wsp_repo_portvar "$repo")"
  if [ -n "$portvar" ]; then
    if ! [[ "$port" =~ ^[0-9]+$ ]]; then
      echo "[dev] refusing to boot $repo: could not resolve a numeric port for \$$portvar (got '$port') — skipping" >&2
      continue
    fi
    export "$portvar=$port"
  fi
  free_port "$port"
  run_one "$repo" "$cmd"
done

echo ""
echo "logs → $LOGS/<repo>.log"
echo "(ctrl-c to stop)"
# Wait on each repo's own pid: a bare `wait` returns 0 whatever the children did, so a dev command
# that died read as a clean run.
failed=""
for i in ${pids[@]+"${!pids[@]}"}; do
  wait "${pids[$i]}"; rc=$?
  [ "$rc" -eq 0 ] || failed="$failed ${names[$i]}:$rc"
done
rm -rf "$RC_DIR"
if [ -n "$failed" ]; then
  echo "[dev] dev command(s) failed:$failed" >&2
  exit 1
fi
exit 0
