#!/usr/bin/env bash
# migrate.sh: move a workspace off copied mechanism files, once.
#
# Through 1.20.53 scaffold.sh copied every mechanism file into the workspace (scripts/, .githooks/,
# .claude/commands/, .claude/agents/, the governor/ prompt templates) and registered shiploop's hooks
# in .claude/settings.json by workspace path. The plugin serves all of them now (hooks/hooks.json,
# templates/lib/hub-resolve.sh), so a copy only shadows it or goes stale. This script retires them:
#
#   - a copy whose bytes are a version the hub shipped (mechanism-hashes.txt, retired-paths.txt) is
#     deleted: nothing local is lost;
#   - any other copy is PARKED in .shiploop/overrides-pending/<path> (<path> being its path under the
#     plugin's templates/), which nothing serves, so a stale edited copy never shadows the current
#     plugin file. The record holds its diff against the closest shipped version; the operator moves
#     it to .shiploop/overrides/<path> (served from then on) or deletes it;
#   - package.json keys that run a mechanism script as `bash scripts/<x>` run it through the
#     resolver, a harness key whose script the hub retired is removed, every other key is untouched;
#   - .githooks/{pre-commit,pre-push,prepare-commit-msg} become one-line stubs that run the resolver
#     (git needs a file on disk), and scripts/lib/hub-resolve.sh is refreshed to the plugin's copy;
#   - shiploop's hook entries leave .claude/settings.json and settings.local.json (the plugin
#     registers them); every other entry stays;
#   - a helper function in scripts/lib/workspace.sh that is an unedited shipped version
#     (helper-hashes.txt) is stripped, so workspace-lib.sh's current one applies; every other
#     function stays and is listed;
#   - governor/index/, a validation flows.md that registers no flow, the old update records
#     (.gitignore-applied, .templates-synced-at) and *.shiploop-new files are removed.
#
# scripts/lib/workspace.sh, every workspace-owned file and every hook entry of the workspace's own
# stay. The three frozen inputs beside this script are never regenerated.
#
# Usage:  migrate.sh [--workspace-dir DIR] [--dry-run | --check]
#   (none)      print the plan, apply it, write the record .shiploop/migrated (first line: the hub
#               version it ran from)
#   --dry-run   print the full plan, write nothing
#   --check     print one line; exit 3 when there is something to migrate, 0 when not
# A run with nothing to do writes nothing and says so, so a second run is a no-op.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HUB="$(cd "$HERE/../.." && pwd)"
T="$HUB/templates"
HASHES="$HERE/mechanism-hashes.txt"
RESOLVERS="$HERE/resolver-hashes.txt"
RETIRED="$HERE/retired-paths.txt"
HELPERS="$HERE/helper-hashes.txt"
RECORD=".shiploop/migrated"
PENDING=".shiploop/overrides-pending"

WS="$PWD"
MODE=apply
while [ "$#" -gt 0 ]; do
  case "$1" in
    --workspace-dir) WS="$2"; shift 2 ;;
    --dry-run)       MODE=dry; shift ;;
    --check)         MODE=check; shift ;;
    -h|--help)       sed -n '2,37p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "migrate: unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
done

die() { echo "migrate: $*" >&2; exit 1; }
[ -f "$WS/scripts/lib/workspace.sh" ] || die "$WS is not a shiploop workspace (no scripts/lib/workspace.sh)"
for f in "$HASHES" "$RETIRED" "$HELPERS"; do [ -f "$f" ] || die "frozen input missing: $f"; done
command -v jq >/dev/null 2>&1 || die "needs jq"
WS="$(cd "$WS" && pwd)"
cd "$WS"

HUB_V="$(awk 'NF && $0 !~ /^#/ {print $1; exit}' "$HUB/VERSION" 2>/dev/null || echo unknown)"
TMPD="$(mktemp -d "${TMPDIR:-/tmp}/shiploop-migrate.XXXXXX")"
trap 'rm -rf "$TMPD"' EXIT

# The hook scripts scaffold.sh ever registered in settings.json, by installed path: the ones the
# plugin's hooks/hooks.json serves today (each one, so a hand-registered copy of a newer hook is
# stripped too) and the ones retired before 1.20.53.
OUR_HOOKS='learnings-digest|focus-digest|ability-habit|check-main-on-main|session-reconcile|model-family-line|router-posture-reminder|child-usage-line|bg-task-ledger|router-posture-guard|rules-on-touch|claudemd-on-touch|rules-rearm|advisor-steer-guard|ticket-sweep-reminder|session-spend|agent-progress-guard|worker-report-capture|worktree/session-end-cleanup|session-snapshot|validations-pending-hook|worker-event-emit|agent-watchdog-guard|agent-resume-credit'
# The second alternative is the inline learnings slot SessionStart ran before learnings-digest.sh.
HOOK_RE="(^|[^A-Za-z0-9_.-])scripts/($OUR_HOOKS)\\.sh|(head) +-n? *[0-9]+ +[^ ]*learnings\\.md"
HELPER_NAMES=" wsp_repo_index wsp_repo_port wsp_repo_portvar wsp_repo_cmd wsp_repos_csv wsp_is_merge_repo wsp_is_local_first_repo wsp_repo_slug wsp_repo_localdir "
STUBS="pre-commit pre-push prepare-commit-msg"

sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }
# shipped <sha> <key>: the frozen manifest records these bytes under this key.
shipped() { grep -Fxq "$1  $2" "$HASHES"; }
# released_resolver <sha>: these bytes are a resolver the hub released, frozen list or maintained one.
released_resolver() { shipped "$1" lib/hub-resolve.sh || grep -Fxq "$1  lib/hub-resolve.sh" "$RESOLVERS"; }
# known_key <key>: the frozen manifest has any version under this key.
known_key() { awk -v k="$1" '$2 == k { f = 1; exit } END { exit !f }' "$HASHES"; }
# retired <installed-path>: on retired-paths.txt, itself or under a listed directory.
retired() {
  local p
  while IFS= read -r p; do
    case "$p" in ''|\#*) continue ;; */) case "$1" in "$p"*) return 0 ;; esac ;; *) [ "$1" = "$p" ] && return 0 ;; esac
  done < "$RETIRED"
  return 1
}
# rel_of <installed-path>: the path under templates/ a copy came from ("" for a path shiploop never
# installed to).
rel_of() {
  case "$1" in
    scripts/lib/*|scripts/govern/*|scripts/worktree/*) printf '%s' "${1#scripts/}" ;;
    scripts/doctor.sh|scripts/dev.sh|scripts/sync.sh) printf '%s' "${1#scripts/}" ;;
    scripts/*/*) ;;
    scripts/*) printf 'hooks/%s' "${1#scripts/}" ;;
    .githooks/*/*) ;;
    .githooks/*) printf 'githooks/%s' "${1#.githooks/}" ;;
    .claude/commands/*|.claude/agents/*|governor/*) printf '%s' "$1" ;;
  esac
  return 0
}
stub_text() {
  printf '#!/usr/bin/env bash\nexec bash "$(dirname "$0")/../scripts/lib/hub-resolve.sh" --run githooks/%s "$@"\n' "$1"
}
in_list() { case $'\n'"$2" in *$'\n'"$1"$'\n'*) return 0 ;; esac; return 1; }

# ── Plan ─────────────────────────────────────────────────────────────────────────────────────────
# Each list holds one entry per line.
P_DELETE=""      # <installed>
P_PARK=""        # <installed>\t<rel>\t<summary>
P_CONFLICT=""    # <installed>\t<rel>
P_STUB=""        # <hook>\t<why>
P_BOOT=""        # one line when scripts/lib/hub-resolve.sh is written
P_OWNED=""       # <installed>
P_CLEAN=""       # <path>\t<why>
P_PKG=""         # <key>\t<old>\t<new> (new empty = remove)
P_SET_RM=""      # <file>\t<event>\t<matcher>\t<script>
P_SET_KEEP=""    # <file>\t<event>\t<matcher>\t<command>
P_STRIP=""       # <name>\t<doc_start>\t<start>\t<end>
P_FKEEP=""       # <name>\t<why>
P_CALLERS=""     # <file>\t<helpers>
DIFFS="$TMPD/diffs"; : > "$DIFFS"

# closest <file> <rel> <key>: "<label>\t+A -B" for the shipped version of <rel> nearest to <file>,
# and its unified diff appended to $DIFFS. Walks the hub's git history when the hub is a clone,
# else compares with the plugin's current file.
closest() {
  local file="$1" rel="$2" key="$3" best="" bestn="" bestc="" c blob n seen="" tpl cand label adds dels
  if git -C "$HUB" rev-parse --git-dir >/dev/null 2>&1; then
    for cand in "templates/$rel" "templates/${key#scripts/}" "templates/hooks/${key#scripts/}"; do
      while IFS= read -r c; do
        [ -n "$c" ] || continue
        blob="$(git -C "$HUB" rev-parse -q --verify "$c:$cand" 2>/dev/null)" || continue
        in_list "$blob" "$seen" && continue
        seen="$seen$blob"$'\n'
        git -C "$HUB" cat-file blob "$blob" > "$TMPD/cand" 2>/dev/null || continue
        n="$(diff "$TMPD/cand" "$file" 2>/dev/null | grep -c '^[<>]' || true)"
        if [ -z "$bestn" ] || [ "$n" -lt "$bestn" ]; then bestn="$n"; best="$blob"; bestc="$c"; fi
      done < <(git -C "$HUB" log --format=%H HEAD --tags='v[0-9]*' -- "$cand" 2>/dev/null)
      [ -n "$best" ] && break
    done
  fi
  if [ -n "$best" ]; then
    git -C "$HUB" cat-file blob "$best" > "$TMPD/base"
    label="$(git -C "$HUB" tag --contains "$bestc" --sort=version:refname 2>/dev/null | awk '/^v[0-9]/ && !f { print; f = 1 }')"
    label="${label:-hub commit ${bestc:0:12}}"
  elif [ -f "$T/$rel" ]; then
    cp "$T/$rel" "$TMPD/base"; label="the plugin's current file"
  else
    : > "$TMPD/base"; label="no shipped version on disk"
  fi
  adds="$(diff "$TMPD/base" "$file" 2>/dev/null | grep -c '^>' || true)"
  dels="$(diff "$TMPD/base" "$file" 2>/dev/null | grep -c '^<' || true)"
  {
    printf '### %s (closest shipped version: %s, +%s -%s)\n\n```diff\n' "$rel" "$label" "$adds" "$dels"
    diff -u "$TMPD/base" "$file" 2>/dev/null | sed '1,2d' || true
    printf '```\n\n'
  } >> "$DIFFS"
  printf '%s\t+%s -%s' "$label" "$adds" "$dels"
}

# park <installed> <rel>: plan to move an edited copy to the pending dir. Returns 1 when the copy
# cannot be parked (a different file already sits there): it stays where it is, so nothing that
# would replace or drop it may be planned.
plan_park() {
  local inst="$1" rel="$2" dest="$PENDING/$2"
  if [ -e "$dest" ] && ! cmp -s "$inst" "$dest"; then
    P_CONFLICT="$P_CONFLICT$inst"$'\t'"$rel"$'\n'
    return 1
  fi
  if [ "$MODE" = check ]; then P_PARK="$P_PARK$inst"$'\t'"$rel"$'\n'; return 0; fi
  P_PARK="$P_PARK$inst"$'\t'"$rel"$'\t'"$(closest "$inst" "$rel" "$inst")"$'\n'
}

# 1. Copied files.
SCAN="$TMPD/scan"
{
  [ -d scripts ] && find scripts -type f ! -path scripts/lib/workspace.sh 2>/dev/null
  [ -d .githooks ] && find .githooks -mindepth 1 -maxdepth 1 -type f 2>/dev/null
  for d in .claude/commands .claude/agents; do [ -d "$d" ] && find "$d" -mindepth 1 -maxdepth 1 -type f 2>/dev/null; done
  for f in governor/README.md governor/sync-porter-prompt.md governor/worker-prompt.md governor/supervisor-prompt.md; do
    [ -f "$f" ] && printf '%s\n' "$f"
  done
  true
} | LC_ALL=C sort -u > "$SCAN"

while IFS= read -r inst; do
  [ -n "$inst" ] || continue
  base="${inst##*/}"
  case "$inst" in
    *.shiploop-new) P_CLEAN="$P_CLEAN$inst"$'\t'"a hub copy an older /shiploop:update wrote beside an edited file"$'\n'; continue ;;
    scripts/lib/.harness-version) continue ;;
    scripts/lib/.gitignore-applied|scripts/govern/.templates-synced-at)
      P_CLEAN="$P_CLEAN$inst"$'\t'"record of the retired update channel"$'\n'; continue ;;
  esac
  case "$base" in .*) P_OWNED="$P_OWNED$inst"$'\n'; continue ;; esac
  rel="$(rel_of "$inst")"
  if [ "$inst" = scripts/lib/hub-resolve.sh ]; then
    cmp -s "$inst" "$T/lib/hub-resolve.sh" && continue
    h="$(sha "$inst")"
    # An older release plans nothing: /shiploop:update's config-merge refreshes it every run.
    released_resolver "$h" && continue
    if plan_park "$inst" lib/hub-resolve.sh; then
      P_BOOT="refresh scripts/lib/hub-resolve.sh to the plugin's copy (the resolver every npm script and git hook runs through)"
    fi
    continue
  fi
  case "$inst" in
    .githooks/pre-commit|.githooks/pre-push|.githooks/prepare-commit-msg)
      stub_text "$base" > "$TMPD/stub"
      cmp -s "$inst" "$TMPD/stub" && continue
      h="$(sha "$inst")"
      if shipped "$h" "$rel"; then
        P_STUB="$P_STUB$base"$'\t'"replaces an unedited shipped copy"$'\n'
      elif plan_park "$inst" "$rel"; then
        P_STUB="$P_STUB$base"$'\t'"replaces an edited copy (parked)"$'\n'
      fi
      continue ;;
  esac
  if [ -z "$rel" ]; then P_OWNED="$P_OWNED$inst"$'\n'; continue; fi
  h="$(sha "$inst")"
  if retired "$inst"; then
    if shipped "$h" "$inst"; then P_DELETE="$P_DELETE$inst"$'\n'; else plan_park "$inst" "$rel" || true; fi
  elif [ -f "$T/$rel" ] || known_key "$rel"; then
    if shipped "$h" "$rel"; then P_DELETE="$P_DELETE$inst"$'\n'; else plan_park "$inst" "$rel" || true; fi
  else
    P_OWNED="$P_OWNED$inst"$'\n'
  fi
done < "$SCAN"
for hk in $STUBS; do
  [ -f ".githooks/$hk" ] || P_STUB="$P_STUB$hk"$'\t'"absent"$'\n'
done
[ -f scripts/lib/hub-resolve.sh ] || P_BOOT="write scripts/lib/hub-resolve.sh (the resolver every npm script and git hook runs through)"

# Every installed path that is gone once the plan runs, and every one that stays in conflict.
GONE="$P_DELETE$(printf '%s' "$P_PARK" | cut -f1)"$'\n'
STAYS="$(printf '%s' "$P_CONFLICT" | cut -f1)"$'\n'
# goes_away <installed>: absent now, or deleted or parked by this plan.
goes_away() { [ ! -e "$1" ] || in_list "$1" "$GONE"; }

# 2. package.json.
if [ -f package.json ] && jq -e . package.json >/dev/null 2>&1; then
  while IFS=$'\t' read -r key val; do
    [ -n "$key" ] || continue
    new="$val"
    case "$val" in
      "bash scripts/lib/hub-resolve.sh --run "*)
        r="${val#bash scripts/lib/hub-resolve.sh --run }"; r="${r%% *}"
        if [ ! -f "$T/$r" ] && [ ! -f ".shiploop/overrides/$r" ] && known_key "$r"; then new=""; fi ;;
      "bash scripts/"*)
        rest="${val#bash }"; path="${rest%% *}"
        args=""; [ "$path" = "$rest" ] || args=" ${rest#* }"
        r="$(rel_of "$path")"
        # A script left in place by a conflict keeps its key, so the key still runs the local copy.
        if in_list "$path" "$STAYS"; then :
        elif [ -n "$r" ] && [ -f "$T/$r" ] && [ "$path" != scripts/lib/hub-resolve.sh ]; then
          new="bash scripts/lib/hub-resolve.sh --run $r$args"
        elif [ -n "$r" ] && { retired "$path" || known_key "$path" || known_key "$r"; } && goes_away "$path"; then
          new=""
        fi ;;
    esac
    [ "$new" = "$val" ] || P_PKG="$P_PKG$key"$'\t'"$val"$'\t'"$new"$'\n'
  done < <(jq -r '(.scripts // {}) | to_entries[] | select(.value | type == "string") | [.key, .value] | @tsv' package.json)
fi

# 3. settings.json and settings.local.json.
for sf in .claude/settings.json .claude/settings.local.json; do
  [ -f "$sf" ] || continue
  jq -e . "$sf" >/dev/null 2>&1 || { P_SET_KEEP="$P_SET_KEEP$sf"$'\t-\t-\t'"not valid JSON: left untouched"$'\n'; continue; }
  while IFS=$'\t' read -r verdict ev m cmd; do
    [ -n "$verdict" ] || continue
    if [ "$verdict" = ours ]; then
      s="$(grep -oE "scripts/($OUR_HOOKS)\\.sh|learnings\\.md" <<< "$cmd" | sed -n 1p || true)"
      P_SET_RM="$P_SET_RM$sf"$'\t'"$ev"$'\t'"$m"$'\t'"${s:-$cmd}"$'\n'
    else
      P_SET_KEEP="$P_SET_KEEP$sf"$'\t'"$ev"$'\t'"$m"$'\t'"$cmd"$'\n'
    fi
  done < <(jq -r --arg re "$HOOK_RE" '
    (.hooks // {}) | select(type == "object") | to_entries[] | .key as $ev
    | (.value | if type == "array" then .[] else empty end) | (.matcher // "" | tostring | if . == "" then "-" else . end) as $m
    | (.hooks // [] | if type == "array" then .[] else empty end)
    | (.command? // "") as $c
    | [(if ($c | test($re)) then "ours" else "theirs" end), $ev, $m, $c] | @tsv' "$sf")
done

# 4. workspace.sh helpers.
WSF=scripts/lib/workspace.sh
STRIPPED_NAMES=""
while read -r name d st en; do
  [ -n "$name" ] || continue
  case "$HELPER_NAMES" in
    *" $name "*)
      if [ "$en" -gt 0 ] && grep -Fxq "$(sed -n "${st},${en}p" "$WSF" | shasum -a 256 | cut -d' ' -f1)  $name" "$HELPERS"; then
        if [ "$d" -lt "$st" ] && ! grep -Fxq "$(sed -n "${d},$((st - 1))p" "$WSF" | shasum -a 256 | cut -d' ' -f1)  $name#doc" "$HELPERS"; then
          d="$st"
        fi
        P_STRIP="$P_STRIP$name"$'\t'"$d"$'\t'"$st"$'\t'"$en"$'\n'
        STRIPPED_NAMES="$STRIPPED_NAMES $name"
      else
        P_FKEEP="$P_FKEEP$name"$'\t'"edited shipped helper: stays, and overrides the plugin's"$'\n'
      fi ;;
    *) P_FKEEP="$P_FKEEP$name"$'\t'"workspace function: stays"$'\n' ;;
  esac
done < <(awk '
  { line[NR] = $0 }
  END {
    i = 1
    while (i <= NR) {
      if (match(line[i], /^[A-Za-z_][A-Za-z0-9_]*\(\)/)) {
        name = substr(line[i], 1, RLENGTH - 2); start = i; end = 0
        if (line[i] ~ /\}[ \t]*$/) end = i
        else for (k = i + 1; k <= NR; k++) if (line[k] ~ /^\}[ \t]*$/) { end = k; break }
        d = start
        while (d > 1 && line[d - 1] ~ /^#/) d--
        print name, d, start, end
        i = (end > 0 ? end : start) + 1
      } else i++
    }
  }' "$WSF")
# A workspace-owned script that calls a stripped helper must now get it from the plugin's
# workspace-lib.sh; list each one so the operator can check how it sources the config.
if [ -n "$STRIPPED_NAMES" ]; then
  re="$(printf '%s' "${STRIPPED_NAMES# }" | tr ' ' '|')"
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    hits="$(grep -owE "($re)" "$f" 2>/dev/null | sort -u | tr '\n' ' ' || true)"
    [ -z "$hits" ] || P_CALLERS="$P_CALLERS$f"$'\t'"${hits% }"$'\n'
  done <<< "$P_OWNED"
fi

# 5. Cleanups.
if [ -d governor/index ]; then
  P_CLEAN="${P_CLEAN}governor/index/"$'\t'"a codebase index older releases built, $(find governor/index -type f | wc -l | tr -d ' ') file(s); nothing reads it"$'\n'
fi
FLOWS=.claude/shiploop/validation/flows.md
if [ -f "$FLOWS" ]; then
  nflows="$(awk '/^## / { id = $2; next } /^- \*\*Kind:\*\*/ && id != "" && id !~ /\.example$/ { n++; id = "" } END { print n + 0 }' "$FLOWS")"
  if [ "$nflows" -eq 0 ]; then
    P_CLEAN="$P_CLEAN$FLOWS"$'\t'"the retired flow registry, holding no flow (only its grammar and example blocks)"$'\n'
  else
    P_FKEEP="${P_FKEEP}$FLOWS"$'\t'"registers $nflows flow(s); the registry is retired, so read it and delete it by hand"$'\n'
  fi
fi

count() { printf '%s' "$1" | grep -c . || true; }
N_TODO=$(( $(count "$P_DELETE") + $(count "$P_PARK") + $(count "$P_STUB") + $(count "$P_BOOT") + $(count "$P_PKG") \
  + $(count "$P_SET_RM") + $(count "$P_STRIP") + $(count "$P_CLEAN") ))

stamp_line() {
  if [ -f "$RECORD" ]; then
    printf 'migrated on %s from hub %s' "$(sed -n 's/^date: //p' "$RECORD" | sed -n 1p)" "$(sed -n 1p "$RECORD")"
  else
    printf 'no migration record'
  fi
}

if [ "$MODE" = check ]; then
  if [ "$N_TODO" -gt 0 ] || [ -n "$P_CONFLICT" ]; then
    echo "migration pending: $(count "$P_DELETE") copied file(s) to delete, $(count "$P_PARK") to park, $(count "$P_SET_RM") settings hook(s), $(count "$P_PKG") npm key(s), $(count "$P_STRIP") helper(s), $(count "$P_CLEAN") cleanup(s)"
    exit 3
  fi
  echo "no copied mechanism files ($(stamp_line))"
  exit 0
fi

if [ "$N_TODO" -eq 0 ] && [ -z "$P_CONFLICT" ]; then
  echo "── migrate: nothing to migrate in $WS ($(stamp_line)) ──"
  exit 0
fi

# ── Report ───────────────────────────────────────────────────────────────────────────────────────
section() { printf '\n%s\n' "$1"; }
report() {
  printf '── migrate: %s%s (hub %s) ──\n' "$WS" "$([ "$MODE" = dry ] && printf ' [dry run: nothing is written]')" "$HUB_V"
  section "Copied mechanism files deleted (bytes match a shipped version): $(count "$P_DELETE")"
  printf '%s' "$P_DELETE" | while IFS= read -r p; do
    [ -n "$p" ] || continue
    r="$(rel_of "$p")"
    if retired "$p"; then k="$p"; else k="$r"; fi
    printf '  delete  %s  (shipped %s)\n' "$p" "$(shipped_version "$p" "$k")"
  done
  section "Edited copies parked in $PENDING/ (not served; promote to .shiploop/overrides/ or delete): $(count "$P_PARK")"
  printf '%s' "$P_PARK" | while IFS=$'\t' read -r p r lbl sum; do
    [ -n "$p" ] && printf '  park    %s -> %s/%s  (%s against %s)\n' "$p" "$PENDING" "$r" "$sum" "$lbl"
  done
  if [ -n "$P_CONFLICT" ]; then
    section "Edited copies LEFT IN PLACE (a different file already sits at the parked path; resolve by hand):"
    printf '%s' "$P_CONFLICT" | while IFS=$'\t' read -r p r; do [ -n "$p" ] && printf '  conflict  %s  vs %s/%s\n' "$p" "$PENDING" "$r"; done
  fi
  section ".githooks stubs (one line: run the resolver): $(count "$P_STUB")"
  printf '%s' "$P_STUB" | while IFS=$'\t' read -r h why; do [ -n "$h" ] && printf '  stub    .githooks/%s  (%s)\n' "$h" "$why"; done
  [ -z "$P_BOOT" ] || printf '  %s\n' "$P_BOOT"
  section "package.json keys rewritten or removed: $(count "$P_PKG")"
  printf '%s' "$P_PKG" | while IFS=$'\t' read -r k o n; do
    [ -n "$k" ] || continue
    if [ -n "$n" ]; then printf '  rewrite %s: %s  ->  %s\n' "$k" "$o" "$n"; else printf '  remove  %s: %s  (script retired by the hub)\n' "$k" "$o"; fi
  done
  section "Settings hook entries removed (the plugin registers these): $(count "$P_SET_RM")"
  printf '%s' "$P_SET_RM" | while IFS=$'\t' read -r f e m s; do [ -n "$f" ] && printf '  remove  %s  %s [%s]  %s\n' "$f" "$e" "$m" "$s"; done
  section "Settings hook entries kept (the workspace's own): $(count "$P_SET_KEEP")"
  printf '%s' "$P_SET_KEEP" | while IFS=$'\t' read -r f e m c; do [ -n "$f" ] && printf '  keep    %s  %s [%s]  %s\n' "$f" "$e" "$m" "$c"; done
  section "workspace.sh helpers stripped (an unedited shipped version; the plugin's workspace-lib.sh defines them): $(count "$P_STRIP")"
  printf '%s' "$P_STRIP" | while IFS=$'\t' read -r n d s e; do [ -n "$n" ] && printf '  strip   %s  (lines %s-%s)\n' "$n" "$d" "$e"; done
  section "Functions and files kept for the operator: $(count "$P_FKEEP")"
  printf '%s' "$P_FKEEP" | while IFS=$'\t' read -r n why; do [ -n "$n" ] && printf '  keep    %s  (%s)\n' "$n" "$why"; done
  if [ -n "$P_CALLERS" ]; then
    section "Workspace scripts that call a stripped helper (they must source the plugin's workspace-lib.sh, not workspace.sh alone):"
    printf '%s' "$P_CALLERS" | while IFS=$'\t' read -r f h; do [ -n "$f" ] && printf '  check   %s  (%s)\n' "$f" "$h"; done
  fi
  section "Other cleanups: $(count "$P_CLEAN")"
  printf '%s' "$P_CLEAN" | while IFS=$'\t' read -r p why; do [ -n "$p" ] && printf '  remove  %s  (%s)\n' "$p" "$why"; done
  section "Workspace-owned files under the scanned paths, untouched: $(count "$P_OWNED")"
  printf '%s' "$P_OWNED" | while IFS= read -r p; do [ -n "$p" ] && printf '  keep    %s\n' "$p"; done
  return 0
}
# shipped_version <installed> <key>: the first hub release that shipped these bytes, when the hub
# is a clone; "a shipped version" otherwise.
shipped_version() {
  local h c cand v=""
  if git -C "$HUB" rev-parse --git-dir >/dev/null 2>&1; then
    h="$(git hash-object "$1" 2>/dev/null)"
    for cand in "templates/$(rel_of "$1")" "templates/${2#scripts/}" "templates/hooks/${2#scripts/}"; do
      c="$(git -C "$HUB" log --format=%H --find-object="$h" HEAD --tags='v[0-9]*' -- "$cand" 2>/dev/null | tail -1)"
      [ -n "$c" ] || continue
      v="$(git -C "$HUB" tag --contains "$c" --sort=version:refname 2>/dev/null | awk '/^v[0-9]/ && !f { print; f = 1 }')"
      [ -n "$v" ] && break
    done
  fi
  printf '%s' "${v:-a shipped version}"
}

report

if [ "$MODE" = dry ]; then
  printf '\nDry run: nothing written. Run without --dry-run to apply.\n'
  exit 0
fi

# ── Apply ────────────────────────────────────────────────────────────────────────────────────────
printf '%s' "$P_PARK" | while IFS=$'\t' read -r p r _; do
  [ -n "$p" ] || continue
  mkdir -p "$(dirname "$PENDING/$r")"
  if [ -e "$PENDING/$r" ]; then rm -f "$p"; else mv "$p" "$PENDING/$r"; fi
done
printf '%s' "$P_DELETE" | while IFS= read -r p; do [ -n "$p" ] && rm -f -- "$p"; done
printf '%s' "$P_CLEAN" | while IFS=$'\t' read -r p _; do [ -n "$p" ] && rm -rf -- "${p%/}"; done

if [ -n "$P_STUB" ]; then
  mkdir -p .githooks
  printf '%s' "$P_STUB" | while IFS=$'\t' read -r h _; do
    [ -n "$h" ] || continue
    stub_text "$h" > ".githooks/$h"; chmod +x ".githooks/$h"
  done
fi
if [ -n "$P_BOOT" ]; then
  mkdir -p scripts/lib
  cp "$T/lib/hub-resolve.sh" scripts/lib/hub-resolve.sh
fi

if [ -n "$P_PKG" ]; then
  ch='{}'
  while IFS=$'\t' read -r k _ n; do
    [ -n "$k" ] || continue
    if [ -n "$n" ]; then ch="$(jq -n --argjson c "$ch" --arg k "$k" --arg v "$n" '$c + {($k): $v}')"
    else ch="$(jq -n --argjson c "$ch" --arg k "$k" '$c + {($k): null}')"; fi
  done <<< "$P_PKG"
  jq --argjson ch "$ch" '.scripts |= reduce ($ch | to_entries[]) as $e (.;
      if $e.value == null then del(.[$e.key]) else .[$e.key] = $e.value end)' package.json > "$TMPD/pkg"
  mv "$TMPD/pkg" package.json
fi

for sf in .claude/settings.json .claude/settings.local.json; do
  [ -f "$sf" ] || continue
  case $'\n'"$(printf '%s' "$P_SET_RM" | cut -f1)"$'\n' in *$'\n'"$sf"$'\n'*) ;; *) continue ;; esac
  jq --arg re "$HOOK_RE" '
    if (.hooks | type) == "object" then
      .hooks |= (with_entries(.value |= (if type == "array" then
          map(if (.hooks | type) == "array" then .hooks |= map(select(((.command? // "") | test($re)) | not)) else . end)
          | map(select(((.hooks | type) != "array") or ((.hooks | length) > 0)))
        else . end))
        | with_entries(select(((.value | type) != "array") or ((.value | length) > 0))))
      | if (.hooks | length) == 0 then del(.hooks) else . end
    else . end' "$sf" > "$TMPD/set"
  mv "$TMPD/set" "$sf"
done

if [ -n "$P_STRIP" ]; then
  ranges="$(printf '%s' "$P_STRIP" | awk -F'\t' 'NF { printf "%s-%s ", $2, $4 }')"
  awk -v r="$ranges" '
    BEGIN { n = split(r, R, " "); for (i = 1; i <= n; i++) { split(R[i], b, "-"); lo[i] = b[1]; hi[i] = b[2] } }
    {
      for (i = 1; i <= n; i++) if (NR >= lo[i] && NR <= hi[i]) { skipblank = (NR == hi[i]); next }
      if (skipblank && $0 ~ /^[ \t]*$/) { skipblank = 0; next }
      skipblank = 0; print
    }' "$WSF" > "$TMPD/wsf"
  cat "$TMPD/wsf" > "$WSF"
fi

for d in scripts .claude/commands .claude/agents; do
  [ -d "$d" ] && { find "$d" -mindepth 1 -depth -type d -empty -delete 2>/dev/null || true; }
done
rmdir .claude/commands .claude/agents 2>/dev/null || true

mkdir -p .shiploop
{
  printf '%s\n' "$HUB_V"
  printf '# Written by the plugin'"'"'s templates/migration/migrate.sh: this workspace holds no copied mechanism\n'
  printf '# files; the plugin serves them. First line: the hub version the migration ran from.\n'
  printf 'date: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'deleted: %s\n' "$(count "$P_DELETE")"
  printf 'parked: %s\n' "$(count "$P_PARK")"
  printf 'stubs: %s\n' "$(count "$P_STUB")"
  printf 'npm-keys: %s\n' "$(count "$P_PKG")"
  printf 'settings-hooks-removed: %s\n' "$(count "$P_SET_RM")"
  printf 'helpers-stripped: %s\n' "$(count "$P_STRIP")"
  printf 'cleanups: %s\n' "$(count "$P_CLEAN")"
  if [ -s "$DIFFS" ]; then
    printf '\n## Parked in %s/: each one against its closest shipped version\n\n' "$PENDING"
    cat "$DIFFS"
  fi
} > "$RECORD"

printf '\n── migrate: done. Record: %s/%s ──\n' "$WS" "$RECORD"
if [ -n "$P_PARK" ]; then
  printf 'Parked files are NOT served. For each one, read its diff in %s, then either move it to\n' "$RECORD"
  printf '.shiploop/overrides/<path> (it is served from then on) or delete it (the plugin'"'"'s file runs):\n'
  printf '  mkdir -p "$(dirname .shiploop/overrides/<path>)" && mv %s/<path> .shiploop/overrides/<path>\n' "$PENDING"
  printf '  rm %s/<path>\n' "$PENDING"
fi
exit 0
