#!/usr/bin/env bash
# The plugin serves shiploop's hooks and scripts through templates/lib/hub-resolve.sh.
#
# Contract:
#   1. hooks/hooks.json registers all 21 shiploop hooks, every one through `hub-resolve.sh --hook`,
#      and a scaffolded settings.json registers none; every hook the plugin serves is one the
#      migration (templates/migration/migrate.sh) strips from a copy-era settings.json.
#   2. Outside a shiploop workspace every plugin hook exits 0 with no output.
#   3. In a workspace whose settings.json still registers a hook's copy (as scaffolds through 1.20.53
#      did), the plugin's
#      hook stays silent; once the entry is gone, the plugin's hook runs, from the plugin (the
#      workspace copy deleted).
#   4. An override (<ws>/.shiploop/overrides/<path>) takes precedence over the plugin file, for a
#      hook and for an npm script, and an overridden script finds the plugin's other files beside it.
#   5. SHIPLOOP_PLUGIN_ROOT points a workspace at another hub checkout (a hub worktree), for hooks
#      and npm scripts; a value that is not a hub checkout is refused.
#   6. With a config-only workspace.sh and no copied mechanism files, `npm run dev` and the govern
#      and worktree scripts find every helper in the plugin's workspace-lib.sh.
#   7. With no plugin resolvable, an npm script runs the workspace's copy while it has one, and
#      refuses by name when it has none.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
[ -f "$HUB/hooks/hooks.json" ] && [ -f "$HUB/scaffold.sh" ] && [ -f "$HUB/templates/lib/hub-resolve.sh" ] || {
  echo "SKIP: not a hub checkout ($HUB); runs in the hub-context-tests job"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required"; exit 77; }
unset CLAUDE_PLUGIN_ROOT SHIPLOOP_PLUGIN_ROOT GOVERN_WS_ROOT CLAUDE_PROJECT_DIR 2>/dev/null || true

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"

# ── a scaffolded workspace ──────────────────────────────────────────────────────────────────
WS="$T/ws"; mkdir -p "$WS"
for r in api web; do
  mkdir "$WS/$r"
  ( cd "$WS/$r" && git init -q && git config user.email t@t && git config user.name t \
      && printf '{"name":"%s","scripts":{"dev":"echo dev"}}\n' "$r" > package.json \
      && git add -A && git commit -qm init )
done
bash "$HUB/scaffold.sh" --workspace-dir "$WS" --pm npm --org acme \
  --repos "api:3080:printenv API_PORT,web:3000:echo web-dev" --merge-allowlist "api" \
  --worktree-base "$T/ws.wt" --git-init --yes >"$T/scaffold.log" 2>&1
[ -f "$WS/scripts/lib/workspace.sh" ] && [ -f "$WS/.claude/settings.json" ] || {
  cat "$T/scaffold.log"; echo "FAIL: scaffold did not produce a workspace"; exit 1; }

# hookcmd <event> <path> -> the hooks.json command for that hook
hookcmd() {
  jq -r --arg e "$1" --arg p "$2" '.hooks[$e][].hooks[] | .command | select(test("--hook " + $p + "( |$)"))' "$HUB/hooks/hooks.json" | sed -n '1p'
}
# runhook <dir> <command> [env...] -> stdout; stdin is a Stop-shaped payload naming $TR
runhook() {
  local d="$1" c="$2"; shift 2
  printf '{"hook_event_name":"Stop","session_id":"plugin-serving","cwd":"%s","transcript_path":"%s","stop_hook_active":false}' "$d" "${TR:-/nonexistent}" \
    | ( cd "$d" && env CLAUDE_PLUGIN_ROOT="$HUB" "$@" bash -c "$c" 2>/dev/null )
}

# ── 1. hooks.json is the one registration ───────────────────────────────────────────────────
norm_plugin="$(jq -r '.hooks | to_entries[] | .key as $e | .value[] | .matcher as $m | .hooks[]
  | [$e, $m, (.command | capture("--hook (?<p>[^ ]+)").p | sub("^hooks/"; "")), (.timeout|tostring), (if (.command|test("\\|\\| true$")) then "wrapped" else "bare" end)] | @tsv' \
  "$HUB/hooks/hooks.json" | LC_ALL=C sort)"
assert_eq "$(printf '%s\n' "$norm_plugin" | wc -l | tr -d ' ')" "21" "1. hooks.json registers 21 hook entries"
assert_eq "$(jq -r '.hooks // {} | length' "$WS/.claude/settings.json")" "0" "1. a scaffolded settings.json registers no hook entry"
our="$(sed -n "s/^OUR_HOOKS='\(.*\)'\$/\1/p" "$HUB/templates/migration/migrate.sh")"
unstripped=""
while IFS=$'\t' read -r _e _m script _t _w; do
  case "|$our|" in *"|${script%.sh}|"*) ;; *) unstripped="$unstripped $script" ;; esac
done <<< "$norm_plugin"
assert_eq "$unstripped" "" "1. every hook the plugin serves is one the migration strips from a copy-era settings.json"
assert_eq "$(jq -r '[.hooks[][].hooks[].command | select(test("hub-resolve.sh\" --hook ") | not)] | length' "$HUB/hooks/hooks.json")" "0" \
  "1. every plugin hook runs through hub-resolve.sh --hook"
assert_contains "$(jq -c '.modules' "$HUB/hooks/hooks.json")" "model-router.js" "1. the router module still sits beside the hooks"

# ── 2. outside a workspace: every plugin hook is silent and exits 0 ──────────────────────────
OUT="$T/elsewhere/deep"; mkdir -p "$OUT"
loud=""
while IFS= read -r c; do
  o="$(runhook "$OUT" "$c")"; rc=$?
  [ -z "$o" ] && [ "$rc" = 0 ] || loud="$loud [$c rc=$rc out=${o:0:80}]"
done < <(jq -r '.hooks[][].hooks[].command' "$HUB/hooks/hooks.json")
assert_eq "$loud" "" "2. outside a shiploop workspace every one of the 21 hooks exits 0 with no output"

# ── 3. defer while settings register the copy; run from the plugin once they do not ──────────
cat >> "$WS/learnings.md" <<'EOF'

### 2026-12-16 — plugin-serving probe entry
The digest prints this line when the hook runs.
EOF
LD="$(hookcmd SessionStart hooks/learnings-digest.sh)"
SW="$(hookcmd Stop hooks/ticket-sweep-reminder.sh)"
# A copy-era workspace: the two hooks copied in and registered by workspace path, as scaffolds
# through 1.20.53 wrote them.
cp "$HUB/templates/hooks/learnings-digest.sh" "$HUB/templates/hooks/ticket-sweep-reminder.sh" "$WS/scripts/"
mkdir -p "$WS/scripts/govern/lib"
cp "$HUB/templates/govern/lib/tickets.sh" "$HUB/templates/govern/lib/common.sh" "$WS/scripts/govern/lib/"
cp "$HUB/templates/govern/lint-tickets.sh" "$WS/scripts/govern/"
for l in workspace-lib session-state run-probe; do cp "$HUB/templates/lib/$l.sh" "$WS/scripts/lib/"; done
jq --arg ld "bash $WS/scripts/learnings-digest.sh 2>/dev/null || true" --arg sw "bash $WS/scripts/ticket-sweep-reminder.sh" \
  '.hooks = {SessionStart: [{matcher: "*", hooks: [{type: "command", command: $ld, timeout: 10}]}],
             Stop: [{matcher: "*", hooks: [{type: "command", command: $sw, timeout: 15}]}]}' \
  "$WS/.claude/settings.json" > "$T/s.json" && mv "$T/s.json" "$WS/.claude/settings.json"
assert_contains "$LD" "learnings-digest.sh" "3. fixture: hooks.json names the digest hook"
assert_eq "$(runhook "$WS/api" "$LD")" "" "3. settings.json still registers learnings-digest.sh: the plugin's copy stays silent"

# The Stop hook: a worker this session spawned reported resolved while its ticket is still headed.
printf '\n## #99 — plugin-serving placeholder\n\n**Done when:** x\n' >> "$WS/queue/tickets.md"
mkdir -p "$WS/governor/reports"; printf '{"status":"resolved"}' > "$WS/governor/reports/99.json"
TR="$T/tr.jsonl"
python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"worker","prompt":"Resolve #99. Read your packet at /x/.dispatch-packet.md first."}}]}}))' > "$TR"
assert_eq "$(runhook "$WS" "$SW")" "" "3. settings.json still registers ticket-sweep-reminder.sh: the plugin's Stop hook stays silent"
assert_contains "$(printf '{"session_id":"x","transcript_path":"%s","stop_hook_active":false}' "$TR" | (cd "$WS" && bash scripts/ticket-sweep-reminder.sh 2>/dev/null))" "#99" \
  "3. fixture: the workspace's registered copy is the one that reports"

# Migrate by hand: drop the hook entries (the rest of settings.json stays) and the hook copies.
jq 'del(.hooks)' "$WS/.claude/settings.json" > "$T/s.json" && mv "$T/s.json" "$WS/.claude/settings.json"
assert_contains "$(jq -r '.env | keys | join(",")' "$WS/.claude/settings.json")" "BASH_DEFAULT_TIMEOUT_MS" "3. fixture: the workspace config in settings.json stays"
rm -f "$WS"/scripts/learnings-digest.sh "$WS"/scripts/ticket-sweep-reminder.sh
assert_contains "$(runhook "$WS/api" "$LD")" "plugin-serving probe entry" "3. with no settings entry and no copy, the digest hook runs from the plugin"
assert_contains "$(runhook "$WS" "$SW")" "#99: worker reported resolved" "3. with no settings entry, the Stop hook runs from the plugin and its block decision survives"
# A worktree of the workspace acts on the main checkout, as the absolute settings paths did.
( cd "$WS" && git add -A >/dev/null 2>&1 && git commit -qm fixture >/dev/null 2>&1; git worktree add -q "$T/ws-wt1" >/dev/null 2>&1 )
if [ -f "$T/ws-wt1/scripts/lib/workspace.sh" ]; then
  echo "### 2026-12-16 — worktree-only entry" >> "$T/ws-wt1/learnings.md"
  o="$(runhook "$T/ws-wt1" "$LD")"
  assert_contains "$o" "plugin-serving probe entry" "3. from a worktree, the hook reads the main checkout"
  assert_not_contains "$o" "worktree-only entry" "3. from a worktree, the worktree's own copy of the data is not read"
fi

# ── 4. overrides ─────────────────────────────────────────────────────────────────────────────
mkdir -p "$WS/.shiploop/overrides/hooks"
printf '#!/usr/bin/env bash\necho OVERRIDE-HOOK-MARK\n' > "$WS/.shiploop/overrides/hooks/learnings-digest.sh"
assert_eq "$(runhook "$WS" "$LD")" "OVERRIDE-HOOK-MARK" "4. a hook override runs instead of the plugin's hook"
mkdir -p "$WS/.shiploop/overrides/govern"
cat > "$WS/.shiploop/overrides/govern/verify-filter.sh" <<'EOF'
#!/usr/bin/env bash
# An overridden script still finds the plugin's other files beside it.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$here/lib/tickets.sh" ] && echo "OVERRIDE-RUN-MARK siblings=ok ws=$GOVERN_WS_ROOT" || echo "OVERRIDE-RUN-MARK siblings=missing"
EOF
o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run govern/verify-filter.sh 2>&1)"
assert_contains "$o" "OVERRIDE-RUN-MARK siblings=ok ws=$WS" "4. an npm-script override runs, sees the plugin's govern/lib beside it, and is told the workspace"
rm -rf "$WS/.shiploop"
o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run govern/verify-filter.sh -- true 2>&1)"; rc=$?
assert_eq "$rc" "0" "4. without the override the plugin's verify-filter runs (negative control)"
assert_not_contains "$o" "OVERRIDE-RUN-MARK" "4. without the override nothing of it remains"

# ── 5. SHIPLOOP_PLUGIN_ROOT points the workspace at a hub worktree ───────────────────────────
HW="$T/hubwt"; mkdir -p "$HW"
cp -R "$HUB/templates" "$HUB/hooks" "$HUB/.claude-plugin" "$HUB/VERSION" "$HW/"
printf '#!/usr/bin/env bash\necho HUB-WORKTREE-HOOK\n' > "$HW/templates/hooks/learnings-digest.sh"
printf '#!/usr/bin/env bash\necho HUB-WORKTREE-RUN "$@"\n' > "$HW/templates/govern/status.sh"
assert_eq "$(runhook "$WS" "$LD" SHIPLOOP_PLUGIN_ROOT="$HW")" "HUB-WORKTREE-HOOK" "5. SHIPLOOP_PLUGIN_ROOT wins over the live plugin root for a hook"
assert_eq "$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HW" bash scripts/lib/hub-resolve.sh --run govern/status.sh a b 2>&1)" "HUB-WORKTREE-RUN a b" \
  "5. SHIPLOOP_PLUGIN_ROOT serves an npm script from the hub worktree, arguments intact"
if command -v npm >/dev/null 2>&1; then
  o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HW" npm run --silent govern:status 2>&1)"
  assert_eq "$o" "HUB-WORKTREE-RUN" "5. npm run govern:status goes through the bootstrap to the hub worktree"
fi
o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$T/nothere" bash scripts/lib/hub-resolve.sh --run govern/status.sh 2>&1)"; rc=$?
assert_eq "$rc" "1" "5. a SHIPLOOP_PLUGIN_ROOT that is not a hub checkout is refused"
assert_contains "$o" "SHIPLOOP_PLUGIN_ROOT" "5. the refusal names the variable"

# ── 6. config-only workspace.sh, no copied mechanism files ──────────────────────────────────
assert_eq "$(grep -c '^wsp_\|^declare -F wsp_' "$WS/scripts/lib/workspace.sh")" "0" "6. a fresh scaffold writes a config-only workspace.sh"
rm -rf "$WS/scripts/govern" "$WS/scripts/worktree" "$WS/scripts/dev.sh" "$WS/scripts/doctor.sh" "$WS/scripts/sync.sh"
for f in "$WS"/scripts/lib/*.sh; do case "$f" in */workspace.sh|*/hub-resolve.sh) ;; *) rm -f "$f" ;; esac; done
o="$(cd "$WS" && GOVERN_WS_ROOT="$WS" SHIPLOOP_PLUGIN_ROOT="$HUB" bash -c 'source "$1/templates/govern/lib/common.sh"; for f in wsp_repo_index wsp_repo_port wsp_repo_portvar wsp_repo_cmd wsp_repos_csv wsp_is_merge_repo wsp_is_local_first_repo wsp_repo_slug wsp_repo_localdir; do declare -F "$f" >/dev/null || echo "missing $f"; done; echo "port=$(wsp_repo_port api 2) var=$(wsp_repo_portvar api) csv=$(wsp_repos_csv) slug=$(wsp_repo_slug api) merge=$(wsp_is_merge_repo api && echo y)"' _ "$HUB" 2>&1)"
assert_not_contains "$o" "missing" "6. the plugin's common.sh finds all nine helpers for a config-only workspace.sh"
assert_contains "$o" "port=3100 var=API_PORT csv=api,web slug=acme/api merge=y" "6. the helpers read the workspace's config"
if command -v npm >/dev/null 2>&1; then
  ( cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HUB" npm run --silent dev >"$T/dev.out" 2>&1 ); rc=$?
  assert_eq "$rc" "0" "6. npm run dev succeeds through the bootstrap with no copied scripts"
  assert_contains "$(cat "$WS/logs/api.log" 2>/dev/null)" "3080" "6. dev.sh exported the helper-derived port var (wsp_repo_portvar) from the plugin lib"
fi
o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run worktree/status.sh 2>&1)"; rc=$?
assert_eq "$rc" "0" "6. worktree:status runs from the plugin with a config-only workspace.sh"
o="$(cd "$WS" && SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --run govern/status.sh 2>&1)"; rc=$?
assert_eq "$rc" "0" "6. govern:status runs from the plugin with a config-only workspace.sh"
assert_not_contains "$o" "command not found" "6. govern:status hits no undefined helper"

# ── 7. no plugin resolvable ─────────────────────────────────────────────────────────────────
W7="$T/ws7"; mkdir -p "$W7/scripts/lib" "$W7/scripts/govern"
cp "$HUB/templates/lib/hub-resolve.sh" "$W7/scripts/lib/hub-resolve.sh"
: > "$W7/scripts/lib/workspace.sh"
printf '#!/usr/bin/env bash\necho WORKSPACE-COPY-MARK\n' > "$W7/scripts/govern/status.sh"
assert_eq "$(cd "$W7" && bash scripts/lib/hub-resolve.sh --run govern/status.sh 2>&1)" "WORKSPACE-COPY-MARK" \
  "7. with no plugin resolvable, an npm script runs the workspace's copy"
rm -f "$W7/scripts/govern/status.sh"
o="$(cd "$W7" && bash scripts/lib/hub-resolve.sh --run govern/status.sh 2>&1)"; rc=$?
assert_eq "$rc" "1" "7. with no plugin and no copy, the bootstrap refuses"
assert_contains "$o" "no shiploop plugin found" "7. the refusal says what is missing"

# ── 8. only a hook command silences a plugin hook ───────────────────────────────────────────
jq --arg c "Bash(bash $WS/scripts/learnings-digest.sh:*)" '.permissions.allow = ((.permissions.allow // []) + [$c])' \
  "$WS/.claude/settings.json" > "$T/s.json" && mv "$T/s.json" "$WS/.claude/settings.json"
assert_contains "$(runhook "$WS" "$LD")" "plugin-serving probe entry" "8. a permission rule naming the hook file does not silence the hook"
cp "$WS/.claude/settings.json" "$T/settings.good"
printf '{ "broken": "bash %s/scripts/learnings-digest.sh"\n' "$WS" > "$WS/.claude/settings.json"
assert_eq "$(runhook "$WS" "$LD")" "" "8. in a file that is not valid JSON any mention of the path still counts"
cp "$T/settings.good" "$WS/.claude/settings.json"

# ── 9. a hook's output and exit code pass through; a crash is logged ────────────────────────
# Back to settings naming no hook file.
jq 'del(.permissions.allow[] | select(test("learnings-digest")))' "$T/settings.good" > "$WS/.claude/settings.json"
LOG="$WS/governor/hook-errors.log"; rm -f "$LOG"
mkdir -p "$WS/.shiploop/overrides/hooks"
OVH="$WS/.shiploop/overrides/hooks/learnings-digest.sh"
RUN() { ( cd "$WS" && printf '{"k":"stdin-mark"}' | SHIPLOOP_PLUGIN_ROOT="$HUB" bash scripts/lib/hub-resolve.sh --hook hooks/learnings-digest.sh "$@" 2>"$T/err" ); }
lines() { [ -f "$LOG" ] && wc -l < "$LOG" | tr -d ' ' || echo 0; }
printf 'cat; echo; echo "arg=$1"; echo why >&2; exit 2\n' > "$OVH"
o="$(RUN a1)"; rc=$?
assert_eq "$rc" "2" "9. a blocking hook's exit code passes through"
assert_eq "$o" '{"k":"stdin-mark"}
arg=a1' "9. its stdin, arguments and stdout are unchanged"
assert_eq "$(cat "$T/err")" "why" "9. its stderr passes through"
assert_eq "$(lines)" "0" "9. exit 2 is not logged"
printf 'printf %%s "{\\"decision\\":\\"block\\"}"\n' > "$OVH"
o="$(RUN)"; rc=$?
assert_eq "$rc:$o" '0:{"decision":"block"}' "9. a blocking decision on stdout passes through"
assert_eq "$(lines)" "0" "9. a clean exit is not logged"
printf 'echo first >&2; echo "last words" >&2; exit 7\n' > "$OVH"
RUN >/dev/null; rc=$?
assert_eq "$rc" "7" "9. a crashing hook's exit code passes through"
assert_eq "$(lines)" "1" "9. a crash writes one line"
assert_eq "$(cut -f2-4 "$LOG")" "hooks/learnings-digest.sh	7	last words" "9. the line names the hook, the code and the last stderr line"
assert_eq "$(cut -f1 "$LOG" | grep -c '^[0-9-]*T[0-9:]*Z$')" "1" "9. and the time"
printf 'kill -TERM $$\n' > "$OVH"
RUN >/dev/null; rc=$?
assert_eq "$rc" "143" "9. a hook killed by a signal keeps the signal's code"
assert_eq "$(lines)" "2" "9. and is logged"
printf 'kill -TERM $PPID; echo done\n' > "$OVH"
o="$(RUN)"; rc=$?
assert_eq "$rc:$o" "143:done" "9. a signal the runner sees is reported after the hook ends"
assert_eq "$(lines)" "3" "9. and logged"
for i in $(seq 1 205); do printf 'x\ty\t1\t%s\n' "$i"; done > "$LOG"
printf 'exit 1\n' > "$OVH"
RUN >/dev/null
assert_eq "$(lines)" "200" "9. the log keeps 200 lines"
assert_eq "$(tail -n 1 "$LOG" | cut -f2,3)" "hooks/learnings-digest.sh	1" "9. the newest is last"
rm -rf "$WS/.shiploop" "$LOG"

assert_done
