#!/usr/bin/env bash
# The model-router mod (hooks/model-router.js): an agent.spawn hook that hands a shiploop spawn the
# active model profile's model for its role, and passes every other spawn through untouched.
#
# A Node stub loads the hooks module the way Claude Code does (it imports the file and calls the
# exported register), then fires agent.spawn with a stand-in mods API and asserts the model the
# hook handed on. It is a STAND-IN for the engine: the same routing is also proven against Claude
# Code's own test kit by hooks/model-router.test.ts (claude plugin test), which this test runs too
# when the claude CLI is on PATH.
#
#   1. under SHIPLOOP_MODEL_PROFILE=glm each shiploop role gets its profile model, capped at the
#      session's model, and the two retry types get theirs uncapped;
#   2. the profile model replaces a model the call passed;
#   3. a type the profile holds no role for gets the session's model; an agent this plugin
#      provides arrives namespaced (<plugin>:<type>) and the type behind its own plugin's prefix is
#      the role, while another plugin's namespaced type is not; a `Model: <id>` first prompt line
#      naming a family model is the advisor's own choice and is uncapped; a session outside the
#      family keeps role routing and passes other types through;
#   4. no profile, an unreadable profile, a profile name that is not a plain name, a resumed run,
#      a fork and a workflow agent each pass through;
#   5. the workspace's copy of the profile is read before the one the plugin ships;
#   6. the shipped profiles are well formed, and the mod and govern::model_profile_get (the govern
#      scripts' reader for the same file) agree on every value in them;
#   7. no Claude model name configures another family;
#   9. the Workflow hook rewrites the shipped research workflow's models to the session's own.
#
# This is a HUB-CONTEXT test: the mod and the profiles are hub files under hooks/ and
# templates/lib/, not a mechanism a scaffolded workspace installs, so it exits 77 outside a hub
# checkout and is listed in tools/hub-context-tests.txt.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

HUB="$(cd "$DIR/../../.." && pwd)"
MOD="$HUB/hooks/model-router.js"
PROFILES="$HUB/templates/lib/model-profiles"
[ -f "$MOD" ] && [ -d "$PROFILES" ] || { echo "SKIP: not running from a hub checkout ($HUB)"; exit 77; }
command -v node >/dev/null 2>&1 || { echo "SKIP: node required to load the hooks module"; exit 77; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq required"; exit 77; }

# ── 1 to 5: the stub ───────────────────────────────────────────────────────────────────────────
STUB="$(mktemp "$TMPDIR/model-router-stub.XXXXXX.mjs")"
trap 'rm -f "$STUB"' EXIT
cat > "$STUB" <<'EOF'
// argv: 2 = path to the hooks module. Prints one "name<TAB>value" line per case.
import { readFileSync } from 'node:fs'
const src = readFileSync(process.argv[2], 'utf8')
const mod = await import('data:text/javascript,' + encodeURIComponent(src))

const hook = (handlers) => handlers['agent.spawn']
const fire = async (h, env, event, files = {}, cwd = '/ws') => {
  const reads = []
  const next = async (e) => ({ model: e === event ? undefined : e.model, same: e === event })
  const $ = {
    env: { get: async (name) => env[name] },
    session: { cwd: async () => cwd },
    fs: { read: async (path) => { reads.push(path); if (!(path in files)) throw new Error('ENOENT ' + path); return files[path] } },
    plugin: { name: 'shiploop', root: '/plugin' },
  }
  return { ...(await h($, event, next)), reads }
}
const register = () => { const handlers = {}; mod.register((name, m, fn) => { handlers[name] = typeof m === 'function' ? m : fn }); return handlers }

const GLM = ['ROLE_worker="glm-5.3-flash[1m]"', 'ROLE_worker_retry="glm-5.4[1m]"', 'ROLE_investigator="glm-5.4[1m]"',
  'ROLE_investigator_retry="glm-5.4[1m]"', 'ROLE_lookup="glm-5.3-flash[1m]"',
  'PICKER="glm-5.4[1m]|glm-5.3[1m]|glm-5.3-flash[1m]"',
  'TIER_ORDER="advisor worker_retry investigator_retry investigator worker lookup"'].join('\n')
const WS = '/ws/scripts/lib/model-profiles/glm.conf'
const PLUGIN = '/plugin/templates/lib/model-profiles/glm.conf'
const spawn = (type, extra = {}) => ({ tool_use_id: 't', prompt: 'Resolve #7.', description: 'd', subagentType: type,
  provider: { plugin: 'engine', tier: 'core' }, parentModel: 'glm-5.4[1m]', background: false, fork: false, ...extra })
const out = (name, v) => console.log(name + '\t' + v)
const model = (r) => (r.same ? 'passthrough' : String(r.model))

const handlers = register()
if (Object.keys(handlers).join(',') !== 'agent.spawn,tool.call') { out('registered', Object.keys(handlers).join(',')); }
const h = hook(handlers)
const G = { SHIPLOOP_MODEL_PROFILE: 'glm' }
const run = (type, extra, files = { [WS]: GLM }, env = G) => fire(h, env, spawn(type, extra), files)
const FLASH = 'glm-5.3-flash[1m]', G54 = 'glm-5.4[1m]', G53 = 'glm-5.3[1m]'
for (const [label, parent] of [['flash', FLASH], ['g54', G54], ['g53', G53], ['outside', 'opus']]) {
  for (const type of ['worker', 'worker-retry', 'investigator', 'investigator-retry', 'lookup', 'general-purpose', 'Explore', 'shiploop:lookup', 'shiploop:worker', 'shiploop:worker-retry', 'other-plugin:lookup'])
    out('parent.' + label + '.' + type, model(await run(type, { parentModel: parent })))
}
out('role.worker', model(await run('worker')))
out('call-model-replaced', model(await run('worker', { model: 'opus' })))
out('call-model-ignored.general-purpose', model(await run('general-purpose', { parentModel: FLASH, model: 'sonnet' })))
out('notype.sonnet', model(await run(undefined, { parentModel: FLASH, model: 'sonnet' })))
out('unknown.teammate', model(await run('teammate', { parentModel: FLASH, isTeammate: true })))
out('outside.general-purpose.sonnet', model(await run('general-purpose', { parentModel: 'opus', model: 'sonnet' })))
out('named.worker', model(await run('worker', { parentModel: FLASH, prompt: 'Model: glm-5.4[1m]\nResolve #7.' })))
out('named.investigator', model(await run('investigator', { parentModel: FLASH, prompt: 'Model: glm-5.3[1m]\nlook' })))
out('named.bare-suffix', model(await run('general-purpose', { parentModel: FLASH, prompt: ' Model: glm-5.4 \nlook' })))
out('named.outside-family', model(await run('worker', { parentModel: FLASH, prompt: 'Model: opus\nResolve #7.' })))
out('named.not-first-line', model(await run('worker', { parentModel: FLASH, prompt: 'Resolve #7.\nModel: glm-5.4[1m]' })))
out('named.outside-parent', model(await run('worker', { parentModel: 'opus', prompt: 'Model: glm-5.3[1m]\nResolve #7.' })))
out('workflow-agent', model(await run('workflow-subagent', { parentModel: FLASH, model: 'sonnet', workflow: { runId: 'r', agentIndex: 0 } })))
out('fork.worker', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker', { fork: true }), { [WS]: GLM })))
out('noprofile.worker', model(await fire(h, {}, spawn('worker'), { [WS]: GLM })))
out('noprofile.empty', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: '' }, spawn('worker'), { [WS]: GLM })))
out('unreadable.worker', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker'))))
out('unplainname.worker', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: '../../etc/passwd' }, spawn('worker'), { [WS]: GLM })))
out('resumed.worker', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker', { resume: { agentId: 'a1' } }), { [WS]: GLM })))
out('emptyrole.worker', model(await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker'), { [WS]: 'ROLE_worker=""' })))
const w = await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker'), { [WS]: GLM, [PLUGIN]: 'ROLE_worker="from-plugin"' })
out('workspace-copy-first', model(w) + ' reads=' + w.reads.join(','))
const p = await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('worker'), { [PLUGIN]: 'ROLE_worker="from-plugin"' })
out('plugin-copy-fallback', model(p) + ' reads=' + p.reads.join(','))
const bare = await fire(h, { SHIPLOOP_MODEL_PROFILE: 'glm' }, spawn('lookup'), { [WS]: '# c\n\nROLE_lookup=glm-5.3-flash[1m]\nROLE_lookup_x = "y"\nnot an assignment\n' })
out('unquoted-value', model(bare))

// 9. the Workflow hook. The stand-in `next` hands back the event it was given.
const wfHook = handlers['tool.call']
const wfFire = async (env, e, files = { [WS]: GLM }) => {
  const $ = { env: { get: async (n) => env[n] }, session: { cwd: async () => '/ws' },
    fs: { read: async (p) => { if (!(p in files)) throw new Error('ENOENT'); return files[p] } }, plugin: { name: 'shiploop', root: '/plugin' } }
  const r = await wfHook($, e, async (x) => x)
  return r === e ? 'passthrough' : JSON.stringify(r.args)
}
const wf = (name, args) => ({ tool: 'Workflow', name, ...(args === undefined ? {} : { args }) })
out('wf.string', await wfFire(G, wf('deep-research-tiered', 'why')))
out('wf.models', await wfFire(G, wf('deep-research-tiered', { question: 'q', models: { fetch: 'haiku', verify: G54, search: null, scope: 'sonnet' } })))
out('wf.noargs', await wfFire(G, wf('deep-research-tiered')))
out('wf.other', await wfFire(G, wf('other-workflow', 'q')))
out('wf.noprofile', await wfFire({}, wf('deep-research-tiered', 'q')))
out('wf.unreadable', await wfFire(G, wf('deep-research-tiered', 'q'), {}))
out('wf.array', await wfFire(G, wf('deep-research-tiered', ['q'])))

// 6. the JS reader, for the parity check: argv: 3 = profile path. Prints KEY<TAB>value per line.
const parse = (src.match(/function parseProfile\(text\) \{[\s\S]*?\n\}/) || [''])[0]
const parseProfile = new Function('return (' + parse + ')')()
const profile = parseProfile(readFileSync(process.argv[3], 'utf8'))
for (const [k, v] of Object.entries(profile)) console.log('value\t' + k + '\t' + v)
EOF

# The two locations the stub sees a profile in, mirroring the paths inside its stand-in API.
WS='/ws/scripts/lib/model-profiles/glm.conf'
run_stub() { node "$STUB" "$MOD" "${2:-$PROFILES/glm.conf}" 2>&1; }
got="$(run_stub)"
field() { printf '%s\n' "$got" | awk -F'\t' -v n="$1" '$1 == n { print $2; exit }'; }

assert_eq "$(field registered)" "" "0. the module registers exactly two hooks: agent.spawn and tool.call"
# parent matrix: <parent>.<type>
pm() { assert_eq "$(field "parent.$1.$2")" "$3" "$4"; }
F="glm-5.3-flash[1m]"; G54="glm-5.4[1m]"; G53="glm-5.3[1m]"
pm flash worker "$F" "1. a Flash session: worker runs on Flash"
pm flash investigator "$F" "1. a Flash session: investigator is capped at Flash"
pm flash lookup "$F" "1. a Flash session: lookup runs on Flash, [1m] suffix intact"
pm flash worker-retry "$G54" "1. a Flash session: worker-retry is uncapped and runs on glm-5.4"
pm flash investigator-retry "$G54" "1. a Flash session: investigator-retry is uncapped and runs on glm-5.4"
pm flash general-purpose "$F" "3. a Flash session: a type with no role takes the session's model"
pm flash Explore "$F" "3. a Flash session: a built-in type takes the session's model"
pm flash shiploop:lookup "$F" "3. an agent this plugin provides arrives as <plugin>:<type>: the type behind the prefix is the role"
pm flash shiploop:worker "$F" "3. shiploop:worker, the plugin-served worker, is the worker role"
pm flash shiploop:worker-retry "$G54" "3. shiploop:worker-retry is the worker-retry role, uncapped"
pm flash other-plugin:lookup "$F" "3. a type namespaced by another plugin is not a shiploop role: it takes the session's model"
pm g54 worker "$F" "1. a glm-5.4 session: worker runs on Flash"
pm g54 investigator "$G54" "1. a glm-5.4 session: investigator runs on glm-5.4"
pm g54 worker-retry "$G54" "1. a glm-5.4 session: worker-retry runs on glm-5.4"
pm g54 general-purpose "$G54" "3. a glm-5.4 session: general-purpose takes glm-5.4"
pm g53 investigator "$G53" "1. a glm-5.3 session: investigator is capped at glm-5.3"
pm g53 worker "$F" "1. a glm-5.3 session: worker runs on Flash"
pm outside worker "$F" "3. a session outside the family: worker keeps its role model"
pm outside investigator "$G54" "3. a session outside the family: investigator keeps its role model, uncapped"
pm outside worker-retry "$G54" "3. a session outside the family: worker-retry keeps its role model"
pm outside general-purpose "passthrough" "3. a session outside the family: a type with no role passes through"
pm outside other-plugin:lookup "passthrough" "3. a session outside the family: another plugin's type passes through"
assert_eq "$(field role.worker)" "$F" "1. worker gets the profile's ROLE_worker under the default glm-5.4 parent"
assert_eq "$(field call-model-replaced)" "$F" "2. the profile model replaces a model the call passed"
assert_eq "$(field call-model-ignored.general-purpose)" "$F" "3. a model the call passed to a type with no role is ignored"
assert_eq "$(field notype.sonnet)" "$F" "3. a spawn with no type takes the session's model"
assert_eq "$(field unknown.teammate)" "$F" "3. a teammate spawn takes the session's model"
assert_eq "$(field outside.general-purpose.sonnet)" "passthrough" "3. outside the family the call's own model is left alone"
assert_eq "$(field named.worker)" "$G54" "3. a Model line naming glm-5.4 raises a worker from a Flash session"
assert_eq "$(field named.investigator)" "$G53" "3. a Model line naming glm-5.3 gives an investigator glm-5.3"
assert_eq "$(field named.bare-suffix)" "$G54" "3. a Model line without the [1m] suffix resolves to the PICKER entry"
assert_eq "$(field named.outside-family)" "$F" "3. a Model line naming a model outside the family is ignored"
assert_eq "$(field named.not-first-line)" "$F" "3. a Model line that is not the first line is ignored"
assert_eq "$(field named.outside-parent)" "$G53" "3. a Model line applies even when the session is outside the family"
assert_eq "$(field workflow-agent)" "passthrough" "4. a workflow agent passes through: the engine ignores a model set for it"
assert_eq "$(field fork.worker)" "passthrough" "4. a fork always inherits: passes through"
assert_eq "$(field noprofile.worker)" "passthrough" "4. SHIPLOOP_MODEL_PROFILE unset: passes through"
assert_eq "$(field noprofile.empty)" "passthrough" "4. SHIPLOOP_MODEL_PROFILE empty: passes through"
assert_eq "$(field unreadable.worker)" "passthrough" "4. a profile no location holds: passes through"
assert_eq "$(field unplainname.worker)" "passthrough" "4. a profile name with a path separator: passes through"
assert_eq "$(field resumed.worker)" "passthrough" "4. a resumed run: passes through"
assert_eq "$(field emptyrole.worker)" "passthrough" "4. an empty role value: passes through"
assert_eq "$(field workspace-copy-first)" "glm-5.3-flash[1m] reads=$WS" \
  "5. the workspace copy is read and nothing else is"
assert_eq "$(field plugin-copy-fallback)" "from-plugin reads=$WS,/plugin/templates/lib/model-profiles/glm.conf" \
  "5. with no workspace copy the plugin's own templates/lib/model-profiles/ copy is read"
assert_eq "$(field unquoted-value)" "glm-5.3-flash[1m]" "5. an unquoted value parses; comments and non-assignments are skipped"

# ── 6. the shipped profiles ────────────────────────────────────────────────────────────────────
role_keys() { sed -n -E 's/^(ROLE_[A-Za-z0-9_]+)=.*/\1/p' "$1" | sort; }
for pf in "$PROFILES"/*.conf; do
  name="$(basename "$pf" .conf)"
  [ -f "$pf" ] || continue
  assert_contains "$(cat "$pf")" "FAMILY=$name" "6. $name.conf names its own family"
  for key in SESSION_MODEL PICKER TIER_ORDER; do
    assert_eq "$(grep -c "^${key}=" "$pf" | tr -d ' ')" "1" "6. $name.conf defines $key exactly once"
  done
  # Every role on the tier ladder has a model, and every model is ranked: the two lists name the
  # same roles, or a role could be spawned unranked and the "never above your own tier" ceiling
  # could not place it.
  ladder="$(sed -n -E 's/^TIER_ORDER="?([^"]*)"?$/\1/p' "$pf")"
  assert_eq "$(for r in $ladder; do echo "ROLE_$r"; done | sort | tr '\n' ' ')" "$(role_keys "$pf" | tr '\n' ' ')" \
    "6. $name.conf: TIER_ORDER and the ROLE_ keys name the same roles"
  for r in worker worker-retry investigator investigator-retry lookup; do
    assert_eq "$(role_keys "$pf" | grep -c "^ROLE_${r//-/_}\$")" "1" "6. $name.conf defines a model for the $r role"
  done
  # Walking the ladder highest first, no role's model sits above the previous role's on PICKER, and
  # every role's model is on PICKER: the cap the router applies reads the same order.
  picker="$(sed -n -E 's/^PICKER="?([^"]*)"?$/\1/p' "$pf")"
  pos() { # model -> its 0-based PICKER position, or 99
    local i=0 m
    IFS='|' read -r -a _pk <<< "$picker"
    for m in "${_pk[@]}"; do [ "$m" = "$1" ] && { echo "$i"; return; }; i=$((i + 1)); done
    echo 99
  }
  prev=0; ladder_ok=1
  for r in $ladder; do
    rm_="$(sed -n -E "s/^ROLE_${r}=\"?([^\"]*)\"?\$/\1/p" "$pf")"
    at="$(pos "$rm_")"
    { [ "$at" -lt 99 ] && [ "$at" -ge "$prev" ]; } || { ladder_ok=0; echo "       $r=$rm_ sits at PICKER position $at after $prev"; }
    [ "$at" -lt 99 ] && prev="$at"
  done
  assert_eq "$ladder_ok" "1" "6. $name.conf: each role's model sits at the same or a lower PICKER position than the previous role's"
done
assert_eq "$(sed -n -E 's/^TIER_ORDER="?([^"]*)"?$/\1/p' "$PROFILES/glm.conf")" \
  "$(sed -n -E 's/^TIER_ORDER="?([^"]*)"?$/\1/p' "$PROFILES/claude.conf")" "6. both shipped families rank the same roles"
assert_eq "$(grep -ciE 'claude-(opus|sonnet|haiku|fable)|(^|[^a-z])(opus|sonnet|haiku|fable)([^a-z]|$)' "$PROFILES/glm.conf")" "0" \
  "7. no Claude model name or alias appears in the GLM profile"

# ── 6b. parity: the mod's reader and the govern scripts' reader agree on every value ───────────
# govern::model_profile_get is what dispatch-packet.sh, the model ceiling and the guard read the
# profile with; the mod reads the same file with its own parser. One value read two ways is one
# place the two sides of a dispatch could disagree about which model a role runs on.
mkdir -p "$TMPDIR/ws" && mk_ws_stub "$TMPDIR/ws"
. "$DIR/../lib/common.sh" 2>/dev/null
command -v govern::model_profile_get >/dev/null 2>&1 || { echo "FAIL - govern::model_profile_get is not defined in lib/common.sh"; assert_done; }
pf="$PROFILES/glm.conf"
SHIPLOOP_MODEL_PROFILE=glm GOVERN_MODEL_PROFILE_DIR="$PROFILES" got="$(run_stub x "$pf")"
pf_line="$(printf '%s\n' "$got" | awk -F'\t' '$1 == "value" { print $2 }')"
[ -n "$pf_line" ] || { echo "FAIL - the stub printed no parsed values for $pf"; assert_done; }
n_vals=0; n_bad=0
while IFS=$'\t' read -r _ key jsval; do
  [ -n "${key:-}" ] || continue
  n_vals=$((n_vals + 1))
  bval="$(SHIPLOOP_MODEL_PROFILE=glm GOVERN_MODEL_PROFILE_DIR="$PROFILES" govern::model_profile_get "$key" 2>/dev/null)"
  [ "$jsval" = "$bval" ] || { n_bad=$((n_bad + 1)); echo "       $key: mod=[$jsval] bash=[$bval]"; }
done <<< "$(printf '%s\n' "$got" | awk -F'\t' '$1 == "value"')"
pf="$PROFILES/claude.conf"
got="$(run_stub x "$pf")"
while IFS=$'\t' read -r _ key jsval; do
  [ -n "${key:-}" ] || continue
  n_vals=$((n_vals + 1))
  bval="$(SHIPLOOP_MODEL_PROFILE=claude GOVERN_MODEL_PROFILE_DIR="$PROFILES" govern::model_profile_get "$key" 2>/dev/null)"
  [ "$jsval" = "$bval" ] || { n_bad=$((n_bad + 1)); echo "       $key: mod=[$jsval] bash=[$bval]"; }
done <<< "$(printf '%s\n' "$got" | awk -F'\t' '$1 == "value"')"
assert_eq "$n_vals" "25" "6b. both shipped profiles were read (15 keys in glm.conf, 10 in claude.conf)"
assert_eq "$n_bad" "0" "6b. the mod and govern::model_profile_get agree on every value in both profiles"

# ── 9. the Workflow hook ───────────────────────────────────────────────────────────────────────
INH='{"scope":"inherit","search":"inherit","fetch":"inherit","verify":"inherit","synthesize":"inherit"}'
assert_eq "$(field wf.string)" "{\"question\":\"why\",\"models\":$INH}" "9. string args become {question, models} with every stage on the session's model"
assert_eq "$(field wf.models)" '{"question":"q","models":{"scope":"inherit","search":"inherit","fetch":"inherit","verify":"glm-5.4[1m]","synthesize":"inherit"}}' \
  "9. a family model a stage names is kept, an alias or null becomes inherit"
assert_eq "$(field wf.noargs)" "passthrough" "9. a call with no args is left alone"
assert_eq "$(field wf.other)" "passthrough" "9. another workflow is untouched"
assert_eq "$(field wf.noprofile)" "passthrough" "9. no profile: untouched"
assert_eq "$(field wf.unreadable)" "passthrough" "9. an unreadable profile: untouched"
assert_eq "$(field wf.array)" "passthrough" "9. args that are neither a string nor an object: untouched"

# ── the real engine, when the claude CLI is here ──────────────────────────────────────────────
# The kit loads the module through Claude Code's own loader and static analysis, which the stub
# above cannot: a call the loader would refuse (a computed env name, an event name that is not a
# literal) passes the stub and never runs in a session. Optional: CI has no claude CLI.
if command -v claude >/dev/null 2>&1; then
  vout="$(cd "$HUB" && claude plugin validate . 2>&1)"; vrc=$?
  assert_eq "$vrc" "0" "8. claude plugin validate accepts the plugin (CLI present)"
  assert_contains "$vout" "./model-router.js hooks: agent.spawn" "8. the validator sees the agent.spawn hook"
  assert_contains "$vout" "tool.call" "8. the validator sees the tool.call hook"
  assert_contains "$vout" "env reads: SHIPLOOP_MODEL_PROFILE" "8. the validator sees the one variable the mod reads"
  tout="$(cd "$HUB" && claude plugin test 2>&1)"; trc=$?
  assert_eq "$trc" "0" "8. claude plugin test passes against Claude Code's own engine"
  assert_contains "$tout" " 0 fail" "8. the kit reports no failing test"
else
  echo "info - claude CLI not on PATH: skipping claude plugin validate/test (hooks/model-router.test.ts)"
fi

assert_done
