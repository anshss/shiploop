#!/usr/bin/env bash
# The override lifecycle: <workspace>/.shiploop/overrides/<path> against the plugin's file.
#
# Contract:
#   1. An override identical to the plugin's file is removed (with its recorded baseline) and the
#      removal is reported at SessionStart.
#   2. An override that differs, upstream unchanged, is reported as unpushed; the plugin's file is
#      recorded as its baseline the first time it is seen.
#   3. Once the plugin's file changes, the same override is reported as shadowing a newer upstream
#      version; deleting its baseline re-baselines it back to unpushed.
#   4. An override for a file the plugin lacks is unpushed.
#   5. A workspace with no overrides prints nothing about them.
#   6. The report comes out of the plugin-served hook AND the workspace's own copy of it.
#   7. --dry changes nothing.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/templates/lib/hub-resolve.sh" ] && [ -f "$HUB/templates/hooks/check-main-on-main.sh" ] || {
  echo "SKIP: not a hub checkout ($HUB); runs in the hub-context-tests job"; exit 77; }
unset CLAUDE_PLUGIN_ROOT SHIPLOOP_PLUGIN_ROOT GOVERN_WS_ROOT CLAUDE_PROJECT_DIR 2>/dev/null || true

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"

assert_not_contains() { # haystack needle message
  if grep -qF "$2" <<<"$1"; then
    printf 'FAIL - %s\n       [%s] unexpectedly found\n' "$3" "$2"; ASSERT_FAILS=$((ASSERT_FAILS+1))
  else printf 'ok   - %s\n' "$3"; fi
}

# A stand-in plugin: the hub's hooks and lib, plus one mechanism file the overrides shadow.
P="$T/plugin"; mkdir -p "$P/templates/govern"
cp -R "$HUB/templates/hooks" "$HUB/templates/lib" "$P/templates/"
printf 'echo v1\n' > "$P/templates/govern/x.sh"

W="$T/ws"; mkdir -p "$W/scripts/lib" "$W/.shiploop/overrides/govern"
cp "$HUB/templates/lib/workspace-lib.sh" "$HUB/templates/lib/hub-resolve.sh" "$W/scripts/lib/"
printf '#!/usr/bin/env bash\nMETA_NAME=t\nREPOS=()\n' > "$W/scripts/lib/workspace.sh"
git -C "$W" init -q -b main; git -C "$W" config user.email t@t; git -C "$W" config user.name t
git -C "$W" add -A; git -C "$W" commit -qm init

plugin_hook() { ( cd "$W" && SHIPLOOP_PLUGIN_ROOT="$P" bash "$P/templates/lib/hub-resolve.sh" --hook hooks/check-main-on-main.sh 2>&1 ); }
OV="$W/.shiploop/overrides/govern/x.sh"; BASE="$W/.shiploop/override-base/govern/x.sh"

# 5. no overrides
rmdir "$W/.shiploop/overrides/govern"
out="$(plugin_hook)"
assert_not_contains "$out" "override" "5. no overrides: nothing reported"
mkdir -p "$W/.shiploop/overrides/govern"

# 7. --dry changes nothing
printf 'echo v1\n' > "$OV"
. "$P/templates/lib/hub-resolve.sh"
out="$(shiploop_overrides_reconcile "$W" "$P" --dry)"
assert_contains "$out" "removed	govern/x.sh" "7. --dry reports an identical override"
assert_eq "$([ -f "$OV" ] && echo kept || echo gone)" "kept" "7. --dry keeps it"

# 1. identical → removed
out="$(plugin_hook)"
assert_contains "$out" "override removed, identical to the plugin file now: govern/x.sh" "1. the removal is reported"
assert_eq "$([ -f "$OV" ] && echo kept || echo gone)" "gone" "1. the identical override is deleted"

# 2. differs, upstream unchanged → unpushed + baseline
mkdir -p "$W/.shiploop/overrides/govern"
printf 'echo v1\necho local\n' > "$OV"
out="$(plugin_hook)"
assert_contains "$out" "unpushed override: govern/x.sh" "2. a differing override is unpushed"
assert_eq "$(cat "$BASE" 2>/dev/null)" "echo v1" "2. the plugin's file is recorded as its baseline"
out="$(plugin_hook)"
assert_contains "$out" "unpushed override: govern/x.sh" "2. still unpushed on the next session"

# 3. upstream changes → shadow
printf 'echo v2\n' > "$P/templates/govern/x.sh"
out="$(plugin_hook)"
assert_contains "$out" "override shadows a newer upstream version: govern/x.sh" "3. upstream moved → shadow reported"
assert_eq "$([ -f "$OV" ] && echo kept || echo gone)" "kept" "3. a shadowing override is never deleted"
rm -f "$BASE"
out="$(plugin_hook)"
assert_contains "$out" "unpushed override: govern/x.sh" "3. deleting the baseline re-baselines"

# 6. the workspace's own copy of the hook
cp "$HUB/templates/hooks/check-main-on-main.sh" "$W/scripts/check-main-on-main.sh"
printf 'echo v3\n' > "$P/templates/govern/x.sh"
out="$( cd "$W" && SHIPLOOP_PLUGIN_ROOT="$P" bash "$W/scripts/check-main-on-main.sh" 2>&1 )"
assert_contains "$out" "override shadows a newer upstream version: govern/x.sh" "6. the workspace copy of the hook reports it too"

# 1b. the plugin ships the override's content → removed, baseline gone
cp "$OV" "$P/templates/govern/x.sh"
out="$(plugin_hook)"
assert_contains "$out" "override removed" "1b. shipped upstream → removed"
assert_eq "$([ -f "$BASE" ] && echo kept || echo gone)" "gone" "1b. its baseline goes with it"
assert_eq "$([ -d "$W/.shiploop/overrides/govern" ] && echo kept || echo gone)" "gone" "1b. the emptied directory goes too"

# 4. a file the plugin lacks
mkdir -p "$W/.shiploop/overrides/govern"; printf 'echo new\n' > "$W/.shiploop/overrides/govern/new.sh"
out="$(plugin_hook)"
assert_contains "$out" "unpushed override: govern/new.sh" "4. an override for a file the plugin lacks is unpushed"

# 8. a file added to the plugin after the overlay exists is served; overlays go only when unused
ago() { date -v-"$1"H +%Y%m%d%H%M 2>/dev/null || date -d "$1 hours ago" +%Y%m%d%H%M; }
stale() { [ -z "$(find "$1/" -maxdepth 0 -mmin +60 2>/dev/null)" ] && echo fresh || echo stale; }
first="$(shiploop_templates_root "$W" "$P")"
first_dir="$(readlink "$first")"
assert_eq "$([ -n "$first_dir" ] && echo overlay || echo none)" "overlay" "8. fixture: the workspace is served from an overlay"
mkdir -p "$P/templates/govern/test"; printf 'x\n' > "$P/templates/govern/test/t.sh"
assert_eq "$(shiploop_templates_root "$W" "$P")" "$first" "8. a plugin test file does not rebuild the overlay"
printf 'echo added\n' > "$P/templates/govern/added.sh"
r="$(SHIPLOOP_PLUGIN_ROOT="$P" shiploop_resolve "$W" govern/added.sh)"
assert_eq "$(bash "$r" 2>&1)" "added" "8. a file added to the plugin after the overlay exists resolves"
assert_eq "$([ -d "$first_dir" ] && echo kept || echo gone)" "kept" "8. a build keeps the older overlay while it was used within a day"
second="$(shiploop_templates_root "$W" "$P")"
touch -t "$(ago 2)" "$second/"
shiploop_templates_root "$W" "$P" >/dev/null
assert_eq "$(stale "$second")" "fresh" "8. use refreshes a time stamp over an hour old"
touch -t "$(ago 2)" "$first_dir"
touch -t "$(ago 3)" "$second/"
printf 'echo more\n' > "$P/templates/govern/more.sh"
shiploop_templates_root "$W" "$P" >/dev/null
assert_eq "$([ -d "$first_dir" ] && [ -d "$second" ] && echo kept || echo gone)" "kept" "8. overlays hours old stay"
touch -t "$(ago 30)" "$first_dir"
printf 'echo most\n' > "$P/templates/govern/most.sh"
third="$(shiploop_templates_root "$W" "$P")"
assert_eq "$([ -e "$first_dir" ] || [ -L "$first" ] && echo kept || echo gone)" "gone" "8. an overlay unused for a day is removed with its link"
assert_eq "$([ -d "$second" ] && echo kept || echo gone)" "kept" "8. a younger one is kept"
third_dir="$(readlink "$third")"; rm -rf "$third_dir"
again="$(shiploop_templates_root "$W" "$P")"
assert_eq "$([ -f "$again/govern/most.sh" ] && echo served || echo broken)" "served" "8. a link whose folder is gone is rebuilt"

# 9. a baseline whose override is gone is dropped
mkdir -p "$W/.shiploop/override-base/govern"; printf 'echo old\n' > "$W/.shiploop/override-base/govern/orphan.sh"
shiploop_overrides_reconcile "$W" "$P" --dry >/dev/null
assert_eq "$([ -f "$W/.shiploop/override-base/govern/orphan.sh" ] && echo kept || echo gone)" "kept" "9. --dry keeps an orphan baseline"
plugin_hook >/dev/null
assert_eq "$([ -f "$W/.shiploop/override-base/govern/orphan.sh" ] && echo kept || echo gone)" "gone" "9. a baseline with no override is dropped"
rm -rf "$W/.shiploop/overrides"; mkdir -p "$W/.shiploop/override-base/govern"
printf 'echo old\n' > "$W/.shiploop/override-base/govern/orphan.sh"
plugin_hook >/dev/null
assert_eq "$([ -f "$W/.shiploop/override-base/govern/orphan.sh" ] && echo kept || echo gone)" "gone" "9. also when the whole overrides folder is gone"

assert_done
