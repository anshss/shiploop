# __WORKSPACE__

> Loaded into every session here. Keep it to what a session must not miss, and put reference
> material in files a session opens when it needs them.

## Repos and commands

__REPO_TABLE__

`npm run dev` starts every repo's dev server, each on its own port (a worktree gets its own port
band). Run tests with each repo's test command above.

## The ability habit

- **A need met twice becomes an ability.** The second time something is done by hand (a multi-step
  command, a lookup, a fix procedure), offer to make it a script (`scripts/<name>.sh` with an npm
  script), a skill (`.claude/skills/<name>/SKILL.md`) or a scoped rule (`.claude/rules/<topic>.md`
  with `paths:`), and say which one fits.
- **A recurring mistake becomes a rule.** When the same correction comes up again, write it down
  where it applies: a scoped rule for one area of the code, a line in this file for everywhere.
- shiploop notices repeats (the same command run several times, the same file edited over and over)
  and adds one `[ABILITY]` note per session. It is a prompt to offer, never an order to act.
- Something true for now but not forever goes in `learnings.md` as a `### YYYY-MM-DD title` entry;
  the newest entries open every session. `npm run doctor` lists the scripts, skills and commands of
  this workspace that nothing calls and no session has ever used.

## What shiploop runs here (thin profile)

| Component | What it does |
|---|---|
| Worktrees | `npm run worktree:new -- <name>`: a checkout of its own per task, with a branch and ports; `npm run worktree:rm -- <name>` when done |
| Workers | a piece of work written down in `queue/tickets.md` goes to a `shiploop:worker` subagent: `npm run govern:dispatch -- <N>` prints the call. The worker implements it in its own worktree, can message this session with a question, and stops at an open PR |
| Learnings | the newest `learnings.md` entries at session start |
| Ability habit | the `[ABILITY]` notes above |
| Model profiles | when `SHIPLOOP_MODEL_PROFILE` is set, each subagent role runs on that family's model |

Everything else is off. Each piece switches on with one line in `scripts/lib/workspace.sh` (the
commented switches there): `SHIPLOOP_ROUTER_POSTURE=1` (routing reminders), `SHIPLOOP_STOP_BOOKKEEPING=1`
(end-of-turn reconcile), `GOVERN_RULES_ON_TOUCH=1` (rule packs by hook), `SHIPLOOP_STEER_REPORT=1`,
`GOVERN_SESSION_RECONCILE=1` (escalations), `SHIPLOOP_LESSONS=1` (worker lessons written into this
file), `SHIPLOOP_MAIN_CHECK=1`. `SHIPLOOP_PROFILE="full"` turns all of them on. Starter packs
(`SHIPLOOP_PACK_INCIDENT_RESPONSE=1`, `SHIPLOOP_PACK_WHY_FAILED=1`, `SHIPLOOP_PACK_DEPLOY_DRIFT=1`) install
on the next `/shiploop:update`. `npm run doctor` shows what is on; the plugin's CONFIGURATION.md
describes every switch.

## Habits that keep this workspace working

- Parallel or risky work goes in a worktree (`npm run worktree:new -- <name>`), so the main checkout
  stays on `main` and runnable.
- `.env.example` is the contract: never commit `.env`.
- A local change to a shiploop file goes in `.shiploop/overrides/<path>` (`/shiploop:push` sends it
  upstream), never in the plugin's own copy.
