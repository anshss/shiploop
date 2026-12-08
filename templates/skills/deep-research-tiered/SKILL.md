---
name: deep-research-tiered
description: Deep research harness: fan-out search, fetch, adversarially verify, synthesize a cited report. Prefer `Workflow({name:'deep-research-tiered', args:{question, models?}})` over built-in `deep-research` — same output, model-tiered stages (the session's family decides each model under a model profile). Use for deep multi-source fact-checked research; if the question is underspecified, ask 2-3 clarifying questions first, then pass the refined question.
---

# deep-research-tiered — model-tiered deep-research (workspace override)

Shiploop workspaces ship a model-tiered override of the built-in `deep-research` workflow. Prefer
it over the built-in in this workspace:

```
Workflow({name: 'deep-research-tiered', args: '<question>'})                                  // tiered defaults
Workflow({name: 'deep-research-tiered', args: {question: '<q>', models: {                     // brain overrides
  scope: 'inherit', search: 'inherit', fetch: 'inherit',
  verify: 'inherit', synthesize: 'inherit',                                                   // a model id pins that stage
}}})
```

**Under a model profile** (`SHIPLOOP_MODEL_PROFILE`, named in the session-start line) `args.models`
takes a model of the session's family or `'inherit'`, never a Claude alias: a plugin hook rewrites
every stage that names anything else to `'inherit'`, so each runs on the session's own model. A
family model pins that stage (for example `verify: '<family model>'` when verification needs more).

Same output shape as the built-in. The five stages (Scope → Search → Fetch → Verify → Synthesize)
each accept an explicit model pin via `args.models`. Null-semantics contract:

- absent OR explicit `null` for a stage → the tiered default
- literal string `"inherit"` → no model pinned (session model handles the stage)
- any other string → pin that model

On a plain Claude launch (no profile) the script's own defaults keep a brainless invocation cheap:
the Scope, Search and Verify stages run a mid-tier model, Fetch the cheapest (with
`effort: 'low'`), and only Synthesis inherits the session model, the one stage where the frontier
tier pays. The exact aliases are in `.claude/workflows/deep-research.js`.

## Naming and precedence

The `.claude/workflows/deep-research.js` file is renamed at `meta.name` to `deep-research-tiered`
so it can't collide with the built-in by name (whether a same-named workspace copy shadows the
built-in is undocumented in the Workflow tool spec — this fallback is robust either way).
Invoking `Workflow({name: 'deep-research-tiered', ...})` unambiguously routes to the workspace
copy in every session.
