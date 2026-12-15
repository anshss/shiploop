#!/usr/bin/env bash
# gen-mechanism-hashes.sh: regenerate templates/lib/mechanism-hashes.txt from git history.
#
# Hub-only maintenance tool (never installed into a workspace). Emits every content hash each
# mechanism script (the files component_core_scripts / component_worktrees / component_govern
# install) has EVER been shipped with, so mechanism_install can decide whether a workspace's copy
# is provably unedited (safe to upgrade) or carries local edits (kept, never overwritten).
#
# Usage:  bash tools/gen-mechanism-hashes.sh [hub-dir] > templates/lib/mechanism-hashes.txt
#
# Run it after ANY commit that changes a mechanism template. CI check `mechanism-hashes-current`
# fails when a currently-shipped mechanism file is absent from the manifest. The set of files comes
# from `scaffold.sh --list-mechanism-files`, the same map the installer uses.
set -uo pipefail

HUB="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$HUB" || { echo "cannot cd to $HUB" >&2; exit 1; }

# History walked: the published main branch plus every release tag (v<digit>*), never every local ref
# or ad-hoc backup tag, so the output is the same on any clone. MAIN_REF is the first of origin/main
# (dev clones and CI checkouts), main (bare or local-only clones), HEAD that resolves.
MAIN_REF=HEAD
for cand in origin/main main; do
  if git rev-parse --verify --quiet "$cand^{commit}" >/dev/null; then MAIN_REF="$cand"; break; fi
done

cat <<'HEADER'
# Mechanism-script content-hash manifest: every version of each hash-tracked mechanism script
# shiploop has ever shipped.
#
# Format: <sha256>  <template-relative path>
#
# WHY: /shiploop:update used to `cp` mechanism scripts over the workspace's, silently dropping any
# local fix. mechanism_install in scaffold.sh now overwrites a file ONLY when its hash is recorded
# here (provably an unedited shipped version). Any other hash = locally edited = kept, with the hub
# version written beside it as <file>.shiploop-new. Byte-identity is the whole safety argument.
#
# GENERATED: do not hand-edit. Regenerate after any mechanism template change:
#     bash tools/gen-mechanism-hashes.sh > templates/lib/mechanism-hashes.txt
HEADER
echo

bash "$HUB/scaffold.sh" --list-mechanism-files | cut -f1 | sort -u | while IFS= read -r rel; do
  [ -n "$rel" ] || continue
  path="templates/$rel"
  printf '# -- %s --\n' "$rel"
  {
    git log --format='%H' "$MAIN_REF" --tags='v[0-9]*' --follow -- "$path" 2>/dev/null \
    | while IFS= read -r sha; do
        [ -n "$sha" ] || continue
        git cat-file -e "$sha:$path" 2>/dev/null || continue
        git cat-file blob "$sha:$path" | shasum -a 256 | cut -d' ' -f1
      done
    # The working-tree copy too, so the manifest is right before the template change is committed.
    [ -f "$path" ] && shasum -a 256 "$path" | cut -d' ' -f1
  } | sort -u | while IFS= read -r h; do
    printf '%s  %s\n' "$h" "$rel"
  done
  echo
done

# ── Retired paths (templates/lib/purge.txt) ─────────────────────────────────────────
# purge_removed deletes a retired file only when its bytes are a version shiploop shipped, so every
# path in purge.txt needs its historical hashes here, keyed by the INSTALLED path (what the
# workspace holds), not by a template path that no longer exists. A directory entry (trailing /)
# records every file that ever lived under its template dir.
echo "# ---- retired paths (purge.txt), keyed by installed path ----"
echo

# retired_hashes <installed-path> <template-pathspec>: "<sha256>  <installed key>" lines.
retired_hashes() {
  local inst="$1" spec="$2" tprefix="$3"
  git log "$MAIN_REF" --tags='v[0-9]*' --no-renames --raw --no-abbrev --format= -- "$spec" 2>/dev/null \
  | awk '$5 != "D" { print $4 "\t" $6 }' | sort -u \
  | while IFS=$'\t' read -r blob path; do
      [ -n "$blob" ] || continue
      key="$inst${path#$tprefix}"
      printf '%s  %s\n' "$(git cat-file blob "$blob" 2>/dev/null | shasum -a 256 | cut -d' ' -f1)" "$key"
    done
}

while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"; line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
  [ -z "$line" ] && continue
  case "$line" in /*|*..*) continue ;; esac
  printf '# -- %s --\n' "$line"
  {
    case "$line" in
      */)
        # directory: scripts/govern/test/ -> templates/govern/test/
        rest="${line#scripts/}"
        retired_hashes "$line" "templates/$rest" "templates/$rest" ;;
      *)
        rest="${line#scripts/}"
        retired_hashes "$line" "templates/$rest" "templates/$rest"
        # top-level scripts/<x>.sh were also installed from templates/hooks/<x>.sh
        case "$line" in scripts/*/*) ;; scripts/*) retired_hashes "$line" "templates/hooks/$rest" "templates/hooks/$rest" ;; esac ;;
    esac
  } | sort -u
  echo
done < templates/lib/purge.txt
# ---- dead workspace state (#301) ----
# purge.txt entries for runtime files the hub never shipped: git history yields no hash, so the
# hashes of the copies that existed in scaffolded workspaces on 2026-12-15 are recorded verbatim.
# Regenerating this file re-emits them; a copy with different bytes is KEPT and named, never
# silently removed.
cat <<'DEAD_STATE_HASHES'
374825e49a88c912fc364bed5fe1cade09810420edc89c1be605e3f0d2aec89d  governor/.sync-port-fail-counts
3838f599af8e9554d8861d6548b8b018363109e9997fe22ba7c58c4ad4f3949b  logs/govern/lever-events.jsonl
5106a9796211d8fbce2dfce71cf903d703785044a4314e3a9d7f2dfb159e0260  governor/.run-id
5da0d8a9105dae83d617dffd2014a9700be327c779e4aeb03a9dd75a87da0f09  logs/govern/last-session.md
68b3d6e8c475f586f4838256a796be4cb796199fc676889037365a4184321c39  logs/govern/.batch-current
6b86b273ff34fce19d6b804eff5a3f5747ada4eaa22f1d49c01e52ddb7875b4b  governor/.claude-real-bin
9414bbbe72d34dbd828042c6a4a5f94882e19363be03ce847e54e9929dda28e5  logs/govern/lever-events.jsonl
966834fe414bc9994a50e21d9d22ac35d6085a2158367fd3da496c103ceb6b2c  governor/.run-id
bf5fdf9c5b3ae10f58b3f8eec6b1c7fccf1ad596da5742894bc2f4fac7e3b3ec  governor/pending-waits.json
bfeb1a8d1bde6f106ee07bca59f07fa7d9ccb4834931a798316bc1ed9f718f5e  logs/govern/last-session.md
DEAD_STATE_HASHES
