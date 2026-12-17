---
paths:
  - "**/*.sh"
  - "**/*.bash"
---

# shiploop: Writing shell in this workspace

- Under `set -euo pipefail`, a function whose LAST statement is a bare `[[ cond ]] && cmd` returns the TEST's status, so a false condition aborts the CALLER, not just the branch. End such a function with an explicit `return 0`.
- `local a=x b="$a"` is UNBOUND: `local` evaluates its assignments left to right in ONE pass, so `$a` is not set yet. Split dependent locals onto separate `local` lines.
- Under `pipefail`, a CONSUMER that stops early (`grep -q`) kills the script SILENTLY at exit 141. Feed consumers from a FILE or a herestring, never a live `printf "$var" |`.
