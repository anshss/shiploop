#!/usr/bin/env bash
# validation-find.sh <path|word>...: list the validation records (<meta-root>/.claude/shiploop/validation/
# ticket-<N>-<slug>.md) worth reading before verifying the same thing again, and say whether each
# one still holds at HEAD. Two tiers, labeled, because they answer different questions:
#
#   path match       every argument containing a `/` is a path. A record whose structured `paths:`
#                    line overlaps it (equal, or one is a directory prefix of the other) prints one
#                    line and is marked against HEAD: `current` when no commit after the record's
#                    verified sha in that sub-repo touches those paths, `stale: <n> commits since
#                    <sha> in <repo>, newest <sha> <subject>` naming the newest one, or `unverified`
#                    when the sha is unknown to that sub-repo, is not an ancestor of its HEAD, or the sub-repo is
#                    not checked out here. A `paths:` entry that is only a repo name covers the whole repo.
#                    A record without a usable structured block prints
#                    `unstructured (read to judge)` when its body mentions the path.
#
#   related          an argument with no `/` is a word, matched whole-word and case-insensitively
#                    against the record's file name, title, proved line and body. Prints the file
#                    and its title, never current or stale: a word match says where to look, not
#                    that the record still holds. Capped at 20 lines with a count.
#
#   A path argument runs both tiers.
#
# A `current` mark is necessary, never sufficient: the record proves what its `proved:` line says,
# in its `env:`, and whether that is the claim you need is your judgment. Read the record.
#
#   --brief   one `<file> (<state>)` per line and nothing else, tier 1 only (the dispatch packet
#             reads this)
#
# Exit 0 whether or not anything matched; 2 on no arguments. Nothing is written.
# Records live under the meta root (govern::meta_root), so run it from the workspace root, in the
# main checkout or in a worktree.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"
govern::require git

VF_BRIEF=0
declare -a VF_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --brief)    VF_BRIEF=1; shift ;;
    -h|--help)  sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --)         while [[ $# -gt 1 ]]; do shift; VF_ARGS+=("$1"); done; break ;;
    -*)         govern::die "validation-find.sh: unknown argument: $1 (try --help)" ;;
    *)          VF_ARGS+=("$1"); shift ;;
  esac
done
[[ ${#VF_ARGS[@]} -gt 0 ]] || { sed -n '2,30p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
command -v git >/dev/null 2>&1 || govern::die "validation-find.sh: git not found"

vf_dir="$(govern::meta_root)/.claude/shiploop/validation"
[[ -d "$vf_dir" ]] || exit 0
declare -a vf_records=()
for f in "$vf_dir"/ticket-*.md; do
  if [[ -f "$f" ]]; then vf_records+=("$f"); fi   # glob order: by file name
done
[[ ${#vf_records[@]} -gt 0 ]] || exit 0

vf_meta_root="$(govern::meta_root)"

# The structured block's lines, one `key: value` per line, or nothing when the record has none.
vf_fields() { awk '/^```validation[[:space:]]*$/ { f = 1; next } f && /^```/ { exit } f && /^[a-z]+: / { print }' "$1"; }
vf_field() { sed -n "s/^$2: //p" <<<"$1"; }   # $1 = fields, $2 = key: the value, "" when absent

# vf_state <fields> -> `current` | `stale: ...` | `unverified: ...`. Structured means a sha AND a
# path: with only shas there is nothing to check the commits against, with only paths nothing to
# check them from. Paths map to a sub-repo by their first segment; a path under none of the
# record's repos is checked in the one repo named when the record names exactly one, otherwise in
# every repo against the whole tree.
vf_state() {
  local fields="$1" sha_lines path_line repo sha ldir mapped=() log n newest
  sha_lines="$(vf_field "$fields" sha)"
  path_line="$(vf_field "$fields" paths)"
  [[ -n "$sha_lines" && -n "$path_line" ]] || { printf 'unstructured'; return 0; }
  while IFS= read -r repo_sha; do
    [[ -n "$repo_sha" ]] || continue
    repo="${repo_sha%%=*}"; sha="${repo_sha#*=}"
    ldir="$(govern::repo_localdir "$repo" 2>/dev/null || true)"
    [[ -n "$ldir" && -d "$ldir" ]] || ldir="$vf_meta_root/$repo"
    if ! git -C "$ldir" rev-parse --verify --quiet "$sha^{commit}" >/dev/null 2>&1; then
      printf 'unverified: %s sha %s not found' "$repo" "$sha"; return 0
    fi
    if ! git -C "$ldir" merge-base --is-ancestor "$sha" HEAD >/dev/null 2>&1; then
      printf 'unverified: %s sha %s is not an ancestor of HEAD' "$repo" "$sha"; return 0
    fi
    mapped=()
    local p whole=0
    for p in $path_line; do
      p="${p%/}"
      if [[ "$p" == "$repo" ]]; then whole=1
      elif [[ "$p" == "$repo"/* ]]; then mapped+=("${p#"$repo"/}")
      fi
    done
    if [[ "$whole" -eq 1 ]]; then
      mapped=()
    elif [[ ${#mapped[@]} -eq 0 ]]; then
      # shellcheck disable=SC2206  # the paths line is deliberately word-split into pathspecs
      [[ "$(printf '%s\n' "$sha_lines" | wc -l | tr -d ' ')" -eq 1 ]] && mapped=($path_line)
    fi
    log="$(git -C "$ldir" log --format='%h %s' "$sha..HEAD" ${mapped[@]+"${mapped[@]}"} 2>/dev/null || true)"
    [[ -z "$log" ]] && continue
    n="$(printf '%s\n' "$log" | wc -l | tr -d ' ')"; newest="$(printf '%s\n' "$log" | sed -n '1p')"
    printf 'stale: %s commits since %s in %s, newest %s' "$n" "$sha" "$repo" "$newest"; return 0
  done <<<"$sha_lines"
  printf 'current'
  return 0
}

# Overlap of two paths: equal, or one is a directory prefix of the other.
vf_overlaps() { [[ "$1" == "$2" || "$1" == "$2/"* || "$2" == "$1/"* ]]; }

# The record's title: its first heading, else its first non-empty line.
vf_title() { sed -e 's/^#* //' -e 's/[[:space:]]*$//' "$1" | sed -n '/./{p;q;}'; }

vf_rel() { printf '%s\n' "${1#"$vf_meta_root"/}"; }

declare -a vf_paths=() vf_words=()
for a in "${VF_ARGS[@]}"; do
  a="${a#./}"; a="${a%/}"
  [[ -z "$a" ]] && continue
  if [[ "$a" == */* ]]; then vf_paths+=("$a"); else vf_words+=("$a"); fi
done

# ── tier 1: path match ─────────────────────────────────────────────────────────────────────────
if [[ ${#vf_paths[@]} -gt 0 ]]; then
  declare -a vf_t1=() vf_t1u=()
  for f in "${vf_records[@]}"; do
    fields="$(vf_fields "$f")"
    hit=""
    if [[ -n "$fields" ]]; then
      for rp in $(vf_field "$fields" paths); do
        for a in "${vf_paths[@]}"; do
          if vf_overlaps "$rp" "$a"; then hit=1; break 2; fi
        done
      done
    fi
    rel="$(vf_rel "$f")"
    if [[ -n "$hit" ]]; then
      state="$(vf_state "$fields")"
      if [[ "$state" == unstructured ]]; then vf_t1u+=("$rel|unstructured"); continue; fi
      vf_t1+=("$rel|$state|$(vf_field "$fields" env)|$(vf_field "$fields" date)|$(vf_field "$fields" proved)")
    else
      # No structured paths to compare: a record that merely mentions the path is still worth a look.
      for a in "${vf_paths[@]}"; do
        if grep -qF -- "$a" "$f"; then vf_t1u+=("$rel|unstructured"); break; fi
      done
    fi
  done
  if [[ "$VF_BRIEF" -eq 1 ]]; then
    for e in ${vf_t1[@]+"${vf_t1[@]}"} ${vf_t1u[@]+"${vf_t1u[@]}"}; do
      IFS='|' read -r rel state _ <<<"$e"
      if [[ "$state" == unstructured ]]; then printf '%s (unstructured, read to judge)\n' "$rel"
      else printf '%s (%s)\n' "$rel" "$state"; fi
    done
    exit 0
  fi
  printf 'path match (%s)\n' "$(( ${#vf_t1[@]} + ${#vf_t1u[@]} ))"
  for e in ${vf_t1[@]+"${vf_t1[@]}"}; do
    IFS='|' read -r rel state env date proved <<<"$e"
    line="$rel  $state"
    [[ -n "$env" ]]    && line+="  env=$env"
    [[ -n "$date" ]]   && line+="  date=$date"
    [[ -n "$proved" ]] && line+="  proved: $proved"
    printf '%s\n' "$line"
  done
  for e in ${vf_t1u[@]+"${vf_t1u[@]}"}; do
    IFS='|' read -r rel _ <<<"$e"
    printf '%s  unstructured (read to judge)\n' "$rel"
  done
fi

# ── tier 2: related (name match) ───────────────────────────────────────────────────────────────
VF_CAP=20
for w in ${vf_words[@]+"${vf_words[@]}"}; do
  hits="$(grep -ilFw -- "$w" "${vf_records[@]}" 2>/dev/null || true)"
  n="$(printf '%s' "$hits" | grep -c . || true)"
  printf 'related (name match): %s\n' "$w"
  if [[ "$n" -eq 0 ]]; then printf 'none\n'; continue; fi
  shown=0
  while IFS= read -r f; do
    [[ -n "$f" && "$shown" -lt "$VF_CAP" ]] || continue
    printf '%s  %s\n' "$(vf_rel "$f")" "$(vf_title "$f")"
    shown=$((shown + 1))
  done <<<"$hits"
  printf 'related: %s shown of %s\n' "$shown" "$n"
done
exit 0
