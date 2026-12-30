---
paths:
  - "scripts/govern/**"
  - ".shiploop/overrides/govern/**"
  - "**/.shiploop/overrides/govern/**"
---

# shiploop: Editing a governor script

- **Never add a new `claude` flag to the dispatch path unguarded.** Gate it on a CACHED parse probe: run `claude -p <flag> <value> </dev/null` once and read the error (`--help` leaves hidden flags out, and a version compare reports what shipped, not what this binary supports). Give it an env kill switch, and expose a `_GOVERN_<X>_SUPPORTED` pre-seed seam so tests can skip the probe. An unbounded probe on the dispatch path is also a hang risk: bound it.
- **`local x` (declared, unset) + `$x` under `set -u` is "unbound variable", and if it dies inside a `$(...)` feeding an assignment the WHOLE script exits silently.** Pre-initialize every flag-like local (`local seen=""`).
- **BSD `tr -s '[:space:]' ' '` EATS the trailing newline**, so a `while read` fed by such a stage runs its body ZERO times, silently. Trim with `sed -E 's/^[[:space:]]+|[[:space:]]+$//g'` instead.
- **A governor script is served from the plugin: change it as an override, never in the plugin's copy.** Copy the plugin's file to `.shiploop/overrides/<path>` (its path under the plugin's templates/), edit it there (it is served from then on), and send it upstream with `/shiploop:push`. A plugin update replaces the plugin's copy, and a local-only fix silently forks the fleet.
