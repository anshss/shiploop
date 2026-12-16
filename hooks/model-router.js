// shiploop's model router.
//
// shiploop names the subagents it spawns by TYPE (worker, worker-retry, investigator,
// investigator-retry, lookup) and never passes `model` on the spawn, because the Agent tool's model
// parameter takes only Claude's slot aliases and cannot carry another family's id. This hook sits
// after that point. It reads the active model profile (SHIPLOOP_MODEL_PROFILE names the family)
// and the model of the session that is spawning (the event's parentModel), and decides the spawn's
// model itself; it never reads the model the call passed. The first rule that matches wins:
//
//   1. A prompt whose first line is `Model: <id>`, with <id> one of the profile's PICKER models, is
//      the advisor naming a family model on purpose: the spawn gets that model, uncapped.
//   2. A retry type (a role whose name ends in -retry) gets its ROLE_ model, uncapped.
//   3. Any other role type gets its ROLE_ model, capped at the session's own model: a role model
//      that ranks above the parent is replaced by the parent. The router has no channel to the
//      advisor; templates/hooks/child-usage-line.sh reports the lowering in the child's usage line.
//   4. Any other type (general-purpose, Explore, a custom agent, no type at all) gets the parent's
//      model, whatever its definition or the call said.
//
// A workflow agent (subagentType `workflow-subagent`) is outside all of this and passes through:
// the engine runs it on its script's own `model` option and reports a model set here as ignored.
//
// A rank is a model's position on the profile's PICKER, highest first, compared without the [1m]
// context suffix. When the parent is not on the PICKER the profile and the session disagree, so
// there is no position to cap against: a `Model:` line still applies, a role or retry type gets its ROLE_
// model uncapped, and any other type goes through unchanged.
//
// A second hook rewrites the model choices of the shipped research workflow's arguments, because a
// workflow agent runs on its script's own `model` option and the spawn hook cannot change that.
//
// Passthrough is the contract on failure. With the variable unset, with a profile file that cannot
// be read, or after any error inside a hook, the event goes on exactly as it arrived and the
// subagent resolves its model by Claude Code's own rule: the call's model, then the definition's,
// then the parent's. A failure inside this hook can therefore never cost a spawn more than its
// routing, which is why every read is caught and falls through.

// A profile file is KEY=value lines. A value may sit in double quotes (a model id can hold
// characters a shell would otherwise read, such as the [1m] context suffix), # starts a comment,
// and a line that is not an assignment is skipped. The govern scripts parse the same file with
// the same three rules, so the two readers can never disagree about a value.
function parseProfile(text) {
  const profile = {}
  for (const line of String(text).split('\n')) {
    const match = /^[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(.*)$/.exec(line)
    if (!match) continue
    const value = match[2].trim()
    profile[match[1]] = value.startsWith('"') && value.endsWith('"') && value.length >= 2
      ? value.slice(1, -1)
      : value
  }
  return profile
}

// The role a spawn's agent type names, or "" when it names none.
//
// A workspace installs shiploop's agent definitions at .claude/agents/, and the type arrives bare
// (`worker`, `worker-retry`). An agent a PLUGIN provides arrives namespaced, `<plugin>:<type>`, and
// when this plugin is the one providing it the type behind the prefix is still the role. A type
// namespaced by any other plugin is some other plugin's agent, whatever it is called, and is not a
// shiploop role.
function roleName(subagentType, ownPlugin) {
  const type = String(subagentType ?? '')
  const colon = type.indexOf(':')
  if (colon < 0) return type
  return type.slice(0, colon) === ownPlugin ? type.slice(colon + 1) : ''
}

// The profile key that holds a role's model: the role with every non-identifier character taken
// as an underscore, so `worker-retry` reads ROLE_worker_retry.
function roleKey(role) {
  return 'ROLE_' + role.replace(/[^A-Za-z0-9_]/g, '_')
}

// The active profile as a plain object, or null when none applies.
//
// The file is looked up first in the session's workspace (scripts/lib/model-profiles/, where
// /shiploop:update installs it beside the govern scripts that read the same file) and then among
// the profiles this plugin itself ships. A name with a path separator or a space in it is not a
// profile name and reads as none.
async function activeProfile($) {
  const name = await $.env.get('SHIPLOOP_MODEL_PROFILE')
  if (!name || !/^[A-Za-z0-9_.-]+$/.test(name)) return null
  const file = '/model-profiles/' + name + '.conf'
  const candidates = [
    (await $.session.cwd()) + '/scripts/lib' + file,
    $.plugin.root + '/templates/lib' + file,
  ]
  for (const path of candidates) {
    try {
      return parseProfile(await $.fs.read(path))
    } catch {
      // Unreadable here: the next location may hold it, and none holding it means passthrough.
    }
  }
  return null
}

// A model id without its [1m] context-window suffix: the suffix selects a window and is dropped on
// the wire, so two spellings of one model compare equal here.
function bare(id) {
  return String(id ?? '').trim().replace(/\[[^\]]*\]$/, '')
}

// The profile's PICKER models, highest first, as written (suffix included).
function pickerModels(profile) {
  return String(profile.PICKER ?? '').split('|').map((m) => m.trim()).filter(Boolean)
}

// The PICKER position of a model, or -1 when the profile does not place it. Lower is higher.
function pickerRank(profile, id) {
  const want = bare(id)
  if (!want) return -1
  return pickerModels(profile).findIndex((m) => bare(m) === want)
}

// The PICKER entry a model names, suffix included, or '' when it is not a family model.
function pickerEntry(profile, id) {
  const at = pickerRank(profile, id)
  return at < 0 ? '' : pickerModels(profile)[at]
}

// The family model the advisor named on the prompt's first line, or ''. Only a PICKER model counts:
// a `Model:` line naming anything else is ignored, so an alias can never reach the endpoint by it.
function namedModel(profile, prompt) {
  const first = String(prompt ?? '').split('\n')[0].trim()
  const match = /^Model:[ \t]*(\S+)$/.exec(first)
  return match ? pickerEntry(profile, match[1]) : ''
}

// Claude Code calls this once when the mod loads.
export function register(on) {
  // Runs when a subagent or a teammate is about to start
  on('agent.spawn', async ($, e, next) => {
    let profile
    try {
      profile = await activeProfile($)
    } catch {
      return next(e)
    }
    if (!profile) return next(e)
    // A resumed run keeps the model it started on; a change here would be ignored anyway, and a
    // retry is meant to be a fresh retry spawn, never a resumed worker.
    if (e.resume) return next(e)
    if (e.fork) return next(e)
    const parent = pickerEntry(profile, e.parentModel)

    if (e.subagentType === 'workflow-subagent') return next(e)

    const named = namedModel(profile, e.prompt)
    if (named) return next({ ...e, model: named })

    const role = roleName(e.subagentType, $.plugin.name)
    const roleModel = role ? profile[roleKey(role)] : ''
    if (roleModel) {
      // A retry is the one raise the profile itself makes: it runs on its own model whatever the
      // session is. Every other role stops at the session's own position.
      if (role.endsWith('-retry') || !parent) return next({ ...e, model: roleModel })
      const above = pickerRank(profile, roleModel) >= 0 && pickerRank(profile, roleModel) < pickerRank(profile, parent)
      return next({ ...e, model: above ? parent : roleModel })
    }

    if (!parent) return next(e)
    return next({ ...e, model: parent })
  })

  // Runs before a Workflow tool call executes, and may rewrite its arguments.
  on('tool.call', { tool: 'Workflow' }, async ($, e, next) => {
    try {
      if (e.name !== 'deep-research-tiered') return next(e)
      const profile = await activeProfile($)
      if (!profile) return next(e)
      // No arguments at all: the workflow refuses a call with no question, so there is nothing to route.
      if (e.args === undefined || e.args === null) return next(e)
      const args = typeof e.args === 'string' ? { question: e.args } : e.args
      if (typeof args !== 'object' || Array.isArray(args)) return next(e)
      // Every stage keeps a family model it names and otherwise runs on the session's model:
      // `inherit` is how the script says "pin nothing".
      const asked = args.models && typeof args.models === 'object' ? args.models : {}
      const models = {}
      for (const stage of ['scope', 'search', 'fetch', 'verify', 'synthesize']) {
        models[stage] = pickerEntry(profile, asked[stage]) || 'inherit'
      }
      return next({ ...e, args: { ...args, models } })
    } catch {
      return next(e)
    }
  })
}
