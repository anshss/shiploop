---
name: incident-response
description: Use when something is going wrong in production right now and needs stopping before it needs explaining. Triggers on "prod is down", "the site is 500ing", "users can't log in", "we're being abused", "someone is farming us", "money is leaving", "roll it back", "take it offline", "maintenance mode", "a key leaked", or any moment you see live damage (spend, data loss, errors, abuse) you cannot account for. Past cases and their signatures live in references/cases.md.
---

# Live incident: stop the damage, prove it stopped, then explain it

The investigation is not the emergency. Containment is. This skill is the order of operations, plus
the levers this workspace has; fill in the levers section the first time you use it, and add a case
to `references/cases.md` every time.

## Order of operations

1. **Contain first, before you finish diagnosing.** Take the smallest action that stops the damage
   and can be undone: roll back the last deploy, turn the feature flag off, revoke the leaked key,
   block the abusing account, put the service in maintenance mode, scale the runaway job to zero.
   A correct diagnosis delivered ten minutes late still cost ten minutes of damage. What you destroy
   by acting (a running process, a cache) is rarely the evidence; logs and database rows survive.
2. **Prove the containment worked, on the signal that showed the incident.** If errors showed it,
   watch the error rate fall. If spend showed it, watch the meter stop. A 200 from a health check, a
   closed row in your own database, or "the command exited 0" is a proxy, not proof: check the
   provider's or the user's side of it.
3. **Cut the source.** Whatever feeds it (a credential, a referral code, a cron, a retry loop, a
   bad config value): find the mechanism before assuming it is the obvious one, and remove it.
4. **Preserve the evidence** before cleaning up: timestamps, the logs around the first signal, the
   query results, the deploy and config history. Write down what you ran and when.
5. **Tell the people affected** what happened and what state things are in, plainly, once
   containment holds.
6. **Then find the cause and fix it properly**: a timeline (what changed: deploys, config, traffic,
   a provider), the root cause in one line, the things that only made it worse said separately, and
   the fix as a normal change with a test.
7. **Write the case** in `references/cases.md`: the first signal, the signature (how to recognize it
   next time), the containment that worked and how long it took, the cause.
8. **Make the next one shorter.** A second case with the same signature becomes an ability: an
   alert, a guard, a one-command containment script, or a rule (the ability habit in CLAUDE.md).

## The mistakes this exists to prevent

- **An indirect lever as the first move.** Something that stops the damage eventually (a billing
  sweep, a TTL, a scheduled job) is a fine second move and a bad first one. Issue the direct stop.
- **Declaring it over on a proxy.** "The rows say closed" while the machine still runs; "the deploy
  succeeded" while the old version still serves. Check the thing itself.
- **Fixing in production by hand without a record.** A hand edit to a production database or
  config that nobody wrote down turns the next incident into archaeology. Record every command.
- **Deleting to stop it.** Never delete data to make the damage stop unless a backup exists and you
  have checked it restores.

## This workspace's levers

Fill these in the first time this skill is used here, then keep them current. Each lever is the one
command (or the one console path) that does it, and how to undo it.

| Lever | Command or path | Undo |
|---|---|---|
| Roll back the last deploy | _(fill in)_ | _(fill in)_ |
| Feature flag / kill switch | _(fill in)_ | _(fill in)_ |
| Maintenance mode | _(fill in)_ | _(fill in)_ |
| Revoke a credential | _(fill in)_ | _(fill in)_ |
| Block an account | _(fill in)_ | _(fill in)_ |
| Where the first signal shows (dashboard, logs) | _(fill in)_ | |
