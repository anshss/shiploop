#!/usr/bin/env bash
# A seeded file names only what that install has. Scaffolds a thin and a full workspace and reads
# every file the scaffold seeded: each backticked workspace path and each `npm run <x>` must exist
# there. A plugin file is named by its bare script name or by a templates/ path, and must exist in
# the plugin. The preferences seed also holds no package-manager placeholder and forbids testing
# against production data.
# Asserts on the hub's scaffold.sh, so it runs from a hub checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e
HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/seed/thin/CLAUDE.md" ] || \
  { echo "SKIP: not running from a hub checkout ($HUB)" >&2; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not installed" >&2; exit 77; }
for _n in $(env | sed -n 's/^\(SHIPLOOP_[A-Z0-9_]*\)=.*/\1/p'); do unset "$_n"; done

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Files a seed may name before they exist: the operator, a later run or Claude Code creates them.
CREATED_LATER=" scripts/rules-on-touch.local.sh scripts/lib/worktree-bootstrap.sh governor/pending-escalations.json governor/.ticket-seq .env.example .env MEMORY.md "

scaf() { # <ws> <profile>
  mkdir -p "$1/api"
  ( cd "$1/api" && git init -q && printf '{"name":"api","scripts":{"dev":"echo dev"}}\n' > package.json \
    && git -c user.email=t@t -c user.name=t add -A && git -c user.email=t@t -c user.name=t commit -qm init ) >/dev/null 2>&1
  bash "$HUB/scaffold.sh" --workspace-dir "$1" --templates "$HUB/templates" --pm npm --org acme \
    --repos "api:3000:npm run dev" --worktree-base "$1/.wt" --profile "$2" --git-init --yes >"$T/scaf-$2.log" 2>&1
}

# path_ok <ws> <token>: 0 when the token names something this install has, or is not a path claim.
path_ok() {
  local ws="$1" p="$2" base
  case "$p" in
    *'<'*|*'*'*|*'$'*|*'{'*|*' '*|/*|'~'*|*://*|*...*) return 0 ;;
  esac
  p="${p%%:[0-9]*}"; p="${p%/}"
  case " $CREATED_LATER " in *" $p "*) return 0 ;; esac
  case "$p" in
    templates/*|tools/*|CONFIGURATION.md) [ -e "$HUB/$p" ] ;;
    scripts/*|governor/*|queue/*|.claude/*|.githooks/*|.worktrees/*) [ -e "$ws/$p" ] ;;
    .shiploop/*) return 0 ;;
    */*) return 0 ;;
    *.md|*.json|*.jsonl)
      [ -e "$ws/$p" ] || [ -e "$ws/queue/$p" ] || [ -e "$ws/governor/$p" ] ;;
    *.sh)
      base="$p"
      [ -n "$(find "$HUB/templates" -name "$base" -print 2>/dev/null)" ] || [ -e "$ws/$p" ] ;;
    *) return 0 ;;
  esac
}

missing_in() { # <ws> <file>... -> one "file: name" line per name the install lacks
  local ws="$1" f tok key
  shift
  for f in "$@"; do
    while IFS= read -r tok; do
      [ -n "$tok" ] || continue
      path_ok "$ws" "$tok" || printf '%s: %s\n' "${f#$ws/}" "$tok"
    done < <(grep -oE '`[^`]+`' "$f" | tr -d '`')
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      jq -e --arg k "$key" '.scripts | has($k)' "$ws/package.json" >/dev/null 2>&1 \
        || printf '%s: npm run %s\n' "${f#$ws/}" "$key"
    done < <(grep -oE '(npm|pnpm|yarn|<pm>) run [A-Za-z0-9:_-]+[<]?' "$f" | grep -v '<$' | awk '{print $3}')
  done
  return 0
}

for profile in thin full; do
  W="$T/$profile"
  scaf "$W" "$profile"; assert_eq "$?" "0" "a $profile scaffold exits 0"
  files=()
  for f in "$W"/CLAUDE.md "$W"/CLAUDE-APPENDIX.md "$W"/README.md "$W"/learnings.md \
           "$W"/queue/*.md "$W"/governor/*.md "$W"/.claude/rules/*.md; do
    [ -f "$f" ] && files+=("$f")
  done
  assert_eq "$(missing_in "$W" ${files[@]+"${files[@]}"})" "" "every name a $profile seeded file gives exists there"
  P="$(cat "$W/governor/preferences.md")"
  assert_not_contains "$P" "<pm>" "$profile preferences hold no package-manager placeholder"
  assert_contains "$P" "Never test against production data or a production database" \
    "$profile preferences forbid testing on production data"
  assert_contains "$P" "CLAUDE.md" "$profile preferences point at the repo's own CLAUDE.md"
done

assert_done
