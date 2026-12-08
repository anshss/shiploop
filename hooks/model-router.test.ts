// The model router's spawn routing, fired through Claude Code's own test kit (claude plugin test):
// each test fires agent.spawn the way a real session does and reads back the model the spawn was
// handed. No session, sign-in or network is involved.
import { expect, mock, test } from 'claude-code/testing'

const PROFILE = [
  'FAMILY=glm',
  '# a comment line is skipped',
  'ROLE_advisor="glm-5.4[1m]"',
  'ROLE_worker="glm-5.3-flash[1m]"',
  'ROLE_worker_retry="glm-5.4[1m]"',
  'ROLE_investigator="glm-5.4[1m]"',
  'ROLE_investigator_retry="glm-5.4[1m]"',
  'ROLE_lookup="glm-5.3-flash[1m]"',
  'PICKER="glm-5.4[1m]|glm-5.3[1m]|glm-5.3-flash[1m]"',
  'TIER_ORDER="advisor worker_retry investigator_retry investigator worker lookup"',
].join('\n')

const CLAUDE_PROFILE = [
  'FAMILY=claude',
  'ROLE_worker="claude-sonnet-5-5"',
  'PICKER="claude-opus-5-5|claude-sonnet-5-5|claude-haiku-5-5"',
].join('\n')

const FLASH = 'glm-5.3-flash[1m]'
const G54 = 'glm-5.4[1m]'
const G53 = 'glm-5.3[1m]'

// What the engine stub reports for a spawn the router left alone: the event still carries no
// model, so Claude Code's own resolution (the definition's, then the parent's) would decide.
const INHERITED = 'inherited'

// Stands in for Claude Code at the end of the chain and reports the model the spawn arrived with.
function engineAnswers(on: (name: string, handler: unknown) => void) {
  on('session.cwd', () => ({ value: '/work' }))
  on('agent.spawn', (_$: unknown, e: { model?: string }) => ({ model: e.model ?? INHERITED }))
}

function spawn($: { agent: { spawn: (e: object) => Promise<{ model?: string }> } }, subagentType: string, extra: object = {}) {
  return $.agent.spawn({
    tool_use_id: 'toolu_1',
    prompt: 'Resolve #7.',
    description: 'dispatch',
    subagentType,
    provider: { plugin: 'engine', tier: 'core' },
    parentModel: 'glm-5.4[1m]',
    background: false,
    fork: false,
    ...extra,
  })
}

test('a shiploop role gets the profile model for that role', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', (_$: unknown, e: { path: string }) => ({
    value: e.path.endsWith('/scripts/lib/model-profiles/glm.conf') ? PROFILE : '',
  }))
  engineAnswers(on)

  expect((await spawn($, 'worker')).model).toBe('glm-5.3-flash[1m]')
  expect((await spawn($, 'worker-retry')).model).toBe('glm-5.4[1m]')
  expect((await spawn($, 'investigator')).model).toBe('glm-5.4[1m]')
  expect((await spawn($, 'lookup')).model).toBe('glm-5.3-flash[1m]')
})

test('the profile model replaces whatever model the call passed', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  expect((await spawn($, 'worker', { model: 'opus' })).model).toBe('glm-5.3-flash[1m]')
})

test('a spawn with no role takes the session model, whatever the call or its definition said', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  const flash = { parentModel: FLASH }
  expect((await spawn($, 'general-purpose', { ...flash, model: 'sonnet' })).model).toBe(FLASH)
  expect((await spawn($, 'general-purpose', { ...flash, model: 'opus' })).model).toBe(FLASH)
  expect((await spawn($, 'Explore', flash)).model).toBe(FLASH)
  expect((await spawn($, '', { ...flash, model: 'sonnet' })).model).toBe(FLASH)
  expect((await spawn($, 'general-purpose', { parentModel: G54, model: 'haiku' })).model).toBe(G54)
  // A plugin-provided agent arrives namespaced; behind this plugin's own prefix it is the role,
  // and behind any other plugin's prefix it is not.
  expect((await spawn($, 'shiploop:lookup', flash)).model).toBe(FLASH)
  expect((await spawn($, 'other-plugin:investigator', flash)).model).toBe(FLASH)
})

test('a role type is capped at the session model, a retry type is not', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  const flash = { parentModel: FLASH }
  expect((await spawn($, 'worker', flash)).model).toBe(FLASH)
  expect((await spawn($, 'investigator', flash)).model).toBe(FLASH)
  expect((await spawn($, 'lookup', flash)).model).toBe(FLASH)
  expect((await spawn($, 'worker-retry', flash)).model).toBe(G54)
  expect((await spawn($, 'investigator-retry', flash)).model).toBe(G54)

  expect((await spawn($, 'worker', { parentModel: G54 })).model).toBe(FLASH)
  expect((await spawn($, 'investigator', { parentModel: G54 })).model).toBe(G54)
  expect((await spawn($, 'worker', { parentModel: G53 })).model).toBe(FLASH)
  expect((await spawn($, 'investigator', { parentModel: G53 })).model).toBe(G53)
})

test('a Model line naming a family model is the advisor choosing, and nothing caps it', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  const flash = { parentModel: FLASH }
  expect((await spawn($, 'worker', { ...flash, prompt: 'Model: glm-5.4[1m]\nResolve #7.' })).model).toBe(G54)
  expect((await spawn($, 'investigator', { ...flash, prompt: 'Model: glm-5.3[1m]\nlook' })).model).toBe(G53)
  expect((await spawn($, 'general-purpose', { ...flash, prompt: '  Model: glm-5.4  \nlook' })).model).toBe(G54)
  // Anything outside the family is ignored and the ordinary rules apply.
  expect((await spawn($, 'worker', { ...flash, prompt: 'Model: opus\nResolve #7.' })).model).toBe(FLASH)
  // Only the first line counts.
  expect((await spawn($, 'worker', { ...flash, prompt: 'Resolve #7.\nModel: glm-5.4[1m]' })).model).toBe(FLASH)
})

test('a session outside the family keeps role routing and passes other types through', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  const outside = { parentModel: 'opus' }
  expect((await spawn($, 'worker', outside)).model).toBe(FLASH)
  expect((await spawn($, 'investigator', outside)).model).toBe(G54)
  expect((await spawn($, 'worker-retry', outside)).model).toBe(G54)
  expect((await spawn($, 'worker', { ...outside, prompt: 'Model: glm-5.3[1m]\nResolve #7.' })).model).toBe(G53)
  expect((await spawn($, 'general-purpose', { ...outside, model: 'sonnet' })).model).toBe('sonnet')
})

test('a workflow agent is left to its script: the engine ignores a model set for it', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  const wf = { parentModel: FLASH, workflow: { runId: 'r', agentIndex: 0 } }
  expect((await spawn($, 'workflow-subagent', { ...wf, model: 'sonnet' })).model).toBe('sonnet')
  expect((await spawn($, 'workflow-subagent', wf)).model).toBe(INHERITED)
})

test('under the claude profile a cheaper child is chosen by naming the model', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'claude' })
  on('fs.read', () => ({ value: CLAUDE_PROFILE }))
  engineAnswers(on)

  const opus = { parentModel: 'claude-opus-5-5' }
  expect((await spawn($, 'general-purpose', { ...opus, model: 'haiku' })).model).toBe('claude-opus-5-5')
  expect((await spawn($, 'general-purpose', { ...opus, prompt: 'Model: claude-haiku-5-5\nlook' })).model).toBe('claude-haiku-5-5')
})

// What the tool-call stub reports: the arguments the Workflow call would run with.
function engineRuns(on: (name: string, handler: unknown) => void) {
  on('session.cwd', () => ({ value: '/work' }))
  on('tool.call', (_$: unknown, e: { args?: unknown }) => ({ result: JSON.stringify(e.args ?? null) }))
}

function workflow($: { tool: { call: (e: object) => Promise<{ result?: string }> } }, name: string, args?: unknown) {
  return $.tool.call({ tool: 'Workflow', name, ...(args === undefined ? {} : { args }) }).then((r) => JSON.parse(r.result ?? 'null'))
}

test('the research workflow runs every stage on the session model unless a family model is named', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineRuns(on)

  const inherit = { scope: 'inherit', search: 'inherit', fetch: 'inherit', verify: 'inherit', synthesize: 'inherit' }
  expect(await workflow($, 'deep-research-tiered', 'why is the sky blue')).toEqual({ question: 'why is the sky blue', models: inherit })
  expect(await workflow($, 'deep-research-tiered', { question: 'q', models: { fetch: 'haiku', verify: G54, search: null } }))
    .toEqual({ question: 'q', models: { ...inherit, verify: G54 } })
  expect(await workflow($, 'deep-research-tiered')).toBe(null)
  expect(await workflow($, 'some-other-workflow', 'q')).toBe('q')
})

test('the workflow hook does nothing without a profile', async ($, on) => {
  mock.env(on, {})
  on('fs.read', () => ({ value: PROFILE }))
  engineRuns(on)

  expect(await workflow($, 'deep-research-tiered', 'q')).toBe('q')
})

test('with no profile active every spawn passes through unchanged', async ($, on) => {
  mock.env(on, {})
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  expect((await spawn($, 'worker')).model).toBe(INHERITED)
  expect((await spawn($, 'lookup')).model).toBe(INHERITED)
  expect((await spawn($, 'general-purpose', { model: 'sonnet' })).model).toBe('sonnet')
  expect((await spawn($, 'worker-retry', { model: 'opus' })).model).toBe('opus')
})

test('a profile that cannot be read passes every spawn through', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ deny: 'no such file' }))
  engineAnswers(on)

  expect((await spawn($, 'worker')).model).toBe(INHERITED)
})

test('a profile name that is not a plain name passes through without reading any file', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: '../../etc/passwd' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  expect((await spawn($, 'worker')).model).toBe(INHERITED)
})

test('a resumed run and a fork are left alone', async ($, on) => {
  mock.env(on, { SHIPLOOP_MODEL_PROFILE: 'glm' })
  on('fs.read', () => ({ value: PROFILE }))
  engineAnswers(on)

  expect((await spawn($, 'worker', { resume: { agentId: 'a1' } })).model).toBe(INHERITED)
  expect((await spawn($, 'worker', { fork: true })).model).toBe(INHERITED)
})
