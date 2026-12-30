#!/usr/bin/env bash
# detect-inputs.sh — one-shot interview-defaults detection for /shiploop:setup.
#
# Everything the setup interview needs, emitted as key=value lines in ONE call,
# so the setup command spends one tool round-trip on detection instead of a
# model turn per probe (port, lockfile, org, visibility, ... each used to be a
# separate think-act cycle — the dominant cost of a live onboarding run).
#
#   detect-inputs.sh --workspace-dir DIR --mode wrap|fresh
#   detect-inputs.sh --repo-dir DIR          one repo's commands only (scaffold.sh renders seeds from it)
#
# Output (stdout), stable and grep-able:
#   root_pm=<npm|pnpm|yarn|bun>
#   worktree_base=</abs/path/.wt>   ($SHIPLOOP_WORKTREE_HOME/<workspace folder>.wt when that is set)
#   org=<github-org or empty>
#   workspace_name=<name>       the one repo's name when there is exactly one, else the folder name
#   repo=<name>|<port>|<dev-cmd>|<visibility PUBLIC|PRIVATE|unknown>   (one per repo)
#   repo_test=<name>|<test-cmd>                                        (one per repo, cmd may be empty)
#   repo_run=<name>|<run-cmd>                                          (one per repo, cmd may be empty)
#   repos_spec=<name:port:cmd,...>                                     (scaffold --repos arg)
# --repo-dir prints dev=, test=, run= and port= for that one directory.
#
# wrap mode: DIR itself is the (single) repo being wrapped — its `repo=` line
# carries the wrap subfolder NAME (from origin, else folder name).
# fresh mode: every DIR/*/  with its own .git is a repo.
#
# Like wrap.sh, this is a setup-time tool that lives only in the hub/template
# checkout (templates/lib/); it is NOT installed into scaffolded workspaces.
set -uo pipefail

WORKSPACE_DIR=""
MODE=""
REPO_DIR=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --workspace-dir) WORKSPACE_DIR="$2"; shift 2 ;;
    --mode)          MODE="$2"; shift 2 ;;
    --repo-dir)      REPO_DIR="$2"; shift 2 ;;
    -h|--help)       sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
    *) printf 'detect-inputs.sh: unknown arg: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ -z "$REPO_DIR" ]; then
  [ -n "$WORKSPACE_DIR" ] || WORKSPACE_DIR="$(pwd)"
  WORKSPACE_DIR="$(cd "$WORKSPACE_DIR" 2>/dev/null && pwd -P)" || { printf 'detect-inputs.sh: bad --workspace-dir\n' >&2; exit 2; }
  case "$MODE" in wrap|fresh) : ;; *) printf 'detect-inputs.sh: --mode wrap|fresh is required\n' >&2; exit 2 ;; esac
fi

# ── Per-repo probes ──────────────────────────────────────────────────────────

# org/name from a git remote url (git@host:org/repo.git or https://host/org/repo[.git]).
origin_org()  { sed -E 's#^git@[^:]+:##; s#^[a-z]+://[^/]+/##; s#\.git$##' <<<"$1" | cut -d/ -f1; }
origin_name() { sed -E 's#^git@[^:]+:##; s#^[a-z]+://[^/]+/##; s#\.git$##' <<<"$1" | cut -d/ -f2; }

# Dev command by lockfile signal, falling back to Makefile/Cargo.toml/go.mod.
# npm-family commands only when package.json actually has a dev script.
detect_cmd() { # <repo-dir>
  local d="$1" has_dev=0
  if [ -f "$d/package.json" ] && grep -q '"dev"[[:space:]]*:' "$d/package.json" 2>/dev/null; then has_dev=1; fi
  if [ "$has_dev" -eq 1 ]; then
    if   [ -f "$d/pnpm-lock.yaml" ]; then echo "pnpm dev"
    elif [ -f "$d/yarn.lock" ];      then echo "yarn dev"
    elif [ -f "$d/bun.lockb" ] || [ -f "$d/bun.lock" ]; then echo "bun run dev"
    else echo "npm run dev"; fi
    return
  fi
  if [ -f "$d/Makefile" ] && grep -qE '^run[[:space:]]*:' "$d/Makefile" 2>/dev/null; then echo "make run"; return; fi
  [ -f "$d/Cargo.toml" ] && { echo "cargo run"; return; }
  [ -f "$d/go.mod" ]     && { echo "go run ./..."; return; }
  echo ""
}

# The package-manager prefix a repo's own scripts run under, from its lockfile.
repo_pm() { # <repo-dir>
  local d="$1"
  if   [ -f "$d/pnpm-lock.yaml" ]; then echo pnpm
  elif [ -f "$d/yarn.lock" ];      then echo yarn
  elif [ -f "$d/bun.lockb" ] || [ -f "$d/bun.lock" ]; then echo bun
  else echo npm; fi
}

# A package.json script body, by key ("" when absent).
pkg_script() { # <repo-dir> <key>
  [ -f "$1/package.json" ] || { echo ""; return; }
  grep -oE "\"$2\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\"" "$1/package.json" 2>/dev/null | sed -n '1p' \
    | sed -E 's/^"[^"]*"[[:space:]]*:[[:space:]]*"(.*)"$/\1/'
}

# Test command: the package.json `test` script (npm's placeholder `echo "Error: no test specified"`
# does not count), else a Makefile `test:` target, Cargo, Go, or pytest.
detect_test() { # <repo-dir>
  local d="$1" body pm
  body="$(pkg_script "$d" test)"
  if [ -n "$body" ] && ! grep -q 'no test specified' <<<"$body"; then
    pm="$(repo_pm "$d")"
    case "$pm" in bun) echo "bun run test" ;; *) echo "$pm test" ;; esac
    return
  fi
  if [ -f "$d/Makefile" ] && grep -qE '^test[[:space:]]*:' "$d/Makefile" 2>/dev/null; then echo "make test"; return; fi
  [ -f "$d/Cargo.toml" ] && { echo "cargo test"; return; }
  [ -f "$d/go.mod" ]     && { echo "go test ./..."; return; }
  if [ -f "$d/pytest.ini" ] || { [ -f "$d/pyproject.toml" ] && grep -q 'pytest' "$d/pyproject.toml" 2>/dev/null; }; then
    echo "pytest"; return
  fi
  echo ""
}

# Run command (the production-style start, distinct from dev): package.json `start`, else a Makefile
# `run:` target, Cargo, Go.
detect_run() { # <repo-dir>
  local d="$1" pm
  if [ -n "$(pkg_script "$d" start)" ]; then
    pm="$(repo_pm "$d")"
    case "$pm" in bun) echo "bun run start" ;; *) echo "$pm start" ;; esac
    return
  fi
  if [ -f "$d/Makefile" ] && grep -qE '^run[[:space:]]*:' "$d/Makefile" 2>/dev/null; then echo "make run"; return; fi
  [ -f "$d/Cargo.toml" ] && { echo "cargo run"; return; }
  [ -f "$d/go.mod" ]     && { echo "go run ./..."; return; }
  echo ""
}

# Port, first hit wins: the dev script's `-p NNNN` / `--port NNNN` / PORT=NNNN; a PORT= line in the
# repo's .env.example, .env or .env.local; else the framework's own default port, from the
# package.json dependency that runs the dev server.
detect_port() { # <repo-dir>
  local d="$1" script p f
  script="$(pkg_script "$d" dev)"
  if [ -n "$script" ]; then
    p="$(sed -nE 's/.*(-p |--port[ =]|PORT=)([0-9]{2,5}).*/\2/p' <<<"$script" | sed -n '1p')"
    [ -n "$p" ] && { echo "$p"; return; }
  fi
  for f in .env.example .env .env.local; do
    [ -f "$d/$f" ] || continue
    p="$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?PORT[[:space:]]*=[[:space:]]*"?([0-9]{2,5})"?[[:space:]]*$/\2/p' "$d/$f" 2>/dev/null | sed -n '1p')"
    [ -n "$p" ] && { echo "$p"; return; }
  done
  [ -f "$d/package.json" ] || { echo ""; return; }
  # Framework defaults, most specific first (a Next.js app also lists react, a SvelteKit app vite).
  if   grep -q '"next"[[:space:]]*:' "$d/package.json";          then echo 3000
  elif grep -q '"astro"[[:space:]]*:' "$d/package.json";         then echo 4321
  elif grep -q '"@angular/core"[[:space:]]*:' "$d/package.json"; then echo 4200
  elif grep -q '"nuxt"[[:space:]]*:' "$d/package.json";          then echo 3000
  elif grep -q '"gatsby"[[:space:]]*:' "$d/package.json";        then echo 8000
  elif grep -q '"react-scripts"[[:space:]]*:' "$d/package.json"; then echo 3000
  elif grep -q '"vite"[[:space:]]*:' "$d/package.json";          then echo 5173
  else echo ""; fi
}

if [ -n "$REPO_DIR" ]; then
  [ -d "$REPO_DIR" ] || { printf 'detect-inputs.sh: bad --repo-dir\n' >&2; exit 2; }
  printf 'dev=%s\n' "$(detect_cmd "$REPO_DIR")"
  printf 'test=%s\n' "$(detect_test "$REPO_DIR")"
  printf 'run=%s\n' "$(detect_run "$REPO_DIR")"
  printf 'port=%s\n' "$(detect_port "$REPO_DIR")"
  exit 0
fi

detect_visibility() { # <org> <name>
  local org="$1" name="$2" vis
  [ -n "$org" ] || { echo "unknown"; return; }
  command -v gh >/dev/null 2>&1 || { echo "unknown"; return; }
  vis="$(gh repo view "$org/$name" --json visibility -q .visibility 2>/dev/null)"
  echo "${vis:-unknown}"
}

# ── Collect repos ────────────────────────────────────────────────────────────
REPO_DIRS=()
if [ "$MODE" = "wrap" ]; then
  REPO_DIRS+=("$WORKSPACE_DIR")
else
  for d in "$WORKSPACE_DIR"/*/; do
    [ -e "$d/.git" ] && REPO_DIRS+=("${d%/}")
  done
fi

ORG=""
NAMES=() PORTS=() CMDS=() VIS=() TESTS=() RUNS=()
for d in "${REPO_DIRS[@]:-}"; do
  [ -n "$d" ] || continue
  url="$(git -C "$d" remote get-url origin 2>/dev/null || true)"
  name=""
  [ -n "$url" ] && name="$(origin_name "$url")"
  [ -n "$name" ] || name="$(basename "$d")"
  [ -n "$ORG" ] || { [ -n "$url" ] && ORG="$(origin_org "$url")"; }
  NAMES+=("$name"); PORTS+=("$(detect_port "$d")"); CMDS+=("$(detect_cmd "$d")")
  TESTS+=("$(detect_test "$d")"); RUNS+=("$(detect_run "$d")")
done

# Resolve port collisions: keep the first claimant, bump later duplicates to the
# next port not already taken (3000, 3000 → 3000, 3001).
n="${#NAMES[@]}"
for ((i=0; i<n; i++)); do
  p="${PORTS[$i]}"; [ -n "$p" ] || continue
  taken=0
  for ((j=0; j<i; j++)); do [ "${PORTS[$j]}" = "$p" ] && taken=1; done
  while [ "$taken" -eq 1 ]; do
    p=$((p+1)); taken=0
    for ((j=0; j<i; j++)); do [ "${PORTS[$j]}" = "$p" ] && taken=1; done
  done
  PORTS[$i]="$p"
done

for ((i=0; i<n; i++)); do VIS+=("$(detect_visibility "$ORG" "${NAMES[$i]}")"); done

# ── Workspace-level probes ───────────────────────────────────────────────────
ROOT_PM="npm"
if   [ -f "$WORKSPACE_DIR/pnpm-lock.yaml" ]; then ROOT_PM="pnpm"
elif [ -f "$WORKSPACE_DIR/yarn.lock" ];      then ROOT_PM="yarn"
elif [ -f "$WORKSPACE_DIR/bun.lockb" ] || [ -f "$WORKSPACE_DIR/bun.lock" ]; then ROOT_PM="bun"
fi

# ── Emit ─────────────────────────────────────────────────────────────────────
printf 'root_pm=%s\n' "$ROOT_PM"
# Inside the workspace root (not a sibling): a worker's Read/Write/Edit there stay covered by
# the same working-directory grant the workspace itself has, with no additionalDirectories entry
# or trust step needed. Gitignored (templates/gitignore's `.wt/` line). SHIPLOOP_WORKTREE_HOME
# moves the default to one folder that holds every workspace's worktrees.
WT_BASE="$WORKSPACE_DIR/.wt"
[ -z "${SHIPLOOP_WORKTREE_HOME:-}" ] || WT_BASE="${SHIPLOOP_WORKTREE_HOME%/}/$(basename "$WORKSPACE_DIR").wt"
printf 'worktree_base=%s\n' "$WT_BASE"
printf 'org=%s\n' "$ORG"
# The workspace is named after its one repo (the name the repo has on its remote, else its folder),
# never after an outer folder that only holds it; with several repos the folder name is all there is.
if [ "$n" -eq 1 ]; then printf 'workspace_name=%s\n' "${NAMES[0]}"; else printf 'workspace_name=%s\n' "$(basename "$WORKSPACE_DIR")"; fi
SPEC=""
for ((i=0; i<n; i++)); do
  printf 'repo=%s|%s|%s|%s\n' "${NAMES[$i]}" "${PORTS[$i]}" "${CMDS[$i]}" "${VIS[$i]}"
  printf 'repo_test=%s|%s\n' "${NAMES[$i]}" "${TESTS[$i]}"
  printf 'repo_run=%s|%s\n' "${NAMES[$i]}" "${RUNS[$i]}"
  SPEC="${SPEC:+$SPEC,}${NAMES[$i]}:${PORTS[$i]}:${CMDS[$i]}"
done
printf 'repos_spec=%s\n' "$SPEC"
