# Drift guard for the worker (`.claude/agents/worker.md`).
#
# worker.md IS the worker doctrine: one file, no companion prompt to read, no second copy to drift
# (worker-retry.md is generated from it, see test-retry-agents-generated.sh). Cases below pin what a
# worker must be told, and fail on the claims that stopped being true: a consult budget that always
# denied, a prompt file nothing fills in, a packet that no longer carries doctrine.
#
# Also pins permissionMode to bypassPermissions, the grant the dispatch doctrine assumes.
#
# Runs in BOTH layouts (hub template tree and a scaffolded workspace), same probe order as
# assert.sh's resolver.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"
set +e

# Agents dir: templates/.claude/agents (hub) | <root>/.claude/agents (workspace).
AGENTS_DIR=""
for _c in "$DIR/../../.claude/agents" "$DIR/../../../.claude/agents"; do
  if [ -f "$_c/worker.md" ]; then AGENTS_DIR="$(cd "$_c" && pwd)"; break; fi
done
[ -n "$AGENTS_DIR" ] || { echo "SKIP: no .claude/agents/worker.md in either layout" >&2; exit 77; }

WORKER_MD="$AGENTS_DIR/worker.md"

body="$(cat "$WORKER_MD")"
# Frontmatter = everything between the first two `---` lines.
fm="$(awk 'NR==1 && $0=="---"{inb=1;next} inb && $0=="---"{exit} inb{print}' "$WORKER_MD")"

# ── 1. Frontmatter identity ────────────────────────────────────────────────
assert_eq "$(sed -n 's/^name: *//p' <<<"$fm")" "worker" \
  "1. agent name is exactly 'worker' (the literal subagent_type in the routing rule)"
assert_eq "$([ -n "$(sed -n 's/^description: *//p' <<<"$fm")" ] && echo yes || echo no)" "yes" \
  "1b. description present"

# ── 4. Single-source: worker.md carries the doctrine, and no file it points at ──────────────────
assert_not_contains "$body" "worker-prompt" \
  "4. worker.md points at no companion prompt file"
assert_not_contains "$body" "{{" \
  "4b. no unfilled {{...}} placeholder"
for marker in "GOVERN:SECTION" "GOVERN:HANDOFF" "GOVERN:END" "crossRefs" "advisor-consult" "GOVERN_ADVISOR"; do
  assert_not_contains "$body" "$marker" \
    "4c. worker.md carries no stale [$marker]"
done
for marker in "## 2. Scope and flow" "## 6. Output contract" '"lessonPatch"' '"doneWhen"' '"mainCheckout"' '"prs"'; do
  assert_contains "$body" "$marker" \
    "4d. worker.md states [$marker]"
done
w_bytes="$(wc -c < "$WORKER_MD" | tr -d ' ')"
assert_eq "$([ "$w_bytes" -lt 14000 ] && echo under || echo over)" "under" \
  "4e. worker.md ($w_bytes B) stays small enough that doctrine plus packet is read in under 15k chars"

# ── 5. Lane rules are stated ───────────────────────────────────────────────
assert_contains "$body" "npm run worktree:new" \
  "5. the no-packet worktree instruction is present"
assert_contains "$body" 'isolation: "worktree"' \
  "5b. the Agent tool's worktree isolation is called out"
assert_contains "$body" "NEVER" \
  "5c. that call-out is a prohibition, not a suggestion"
assert_contains "$body" "npm run govern:resolve --" \
  "5d. the lane bridge names govern's resolve path"
assert_contains "$body" "queue/tickets.md" \
  "5e. the queue-bookkeeping boundary is stated"
assert_contains "$body" "Implement the ticket's" \
  "5f. the implement-the-proposal doctrine is stated"
assert_contains "$body" "worktree:new -- <name> --adopt" \
  "5g. the --adopt flag is documented"
assert_contains "$body" "not verified fact" \
  "5h. a prior attempt's notes are labelled unverified"
assert_contains "$body" "command grep -r" \
  "5i. workspace-root tree searches use command grep -r"
assert_contains "$body" ".governor-notes.md" \
  "5j. the scratchpad is named"
assert_contains "$body" "one worker at a time may drive a shared browser profile" \
  "5k. the shared browser profile rule is stated"
assert_contains "$body" "mainCheckout" \
  "5l. the gitignored-main-checkout exception is stated"
assert_contains "$body" "overrides the workspace rule" \
  "5m. that exception says it overrides the main-checkout rule"

# ── 6. Capability posture ──────────────────────────────────────────────────
# permissionMode: worker.md declares bypassPermissions. The interactive lane has no per-run CLI
# invocation of its own to attach a flag to, so this has to live in the frontmatter.
assert_eq "$(sed -n 's/^permissionMode: *//p' <<<"$fm")" "bypassPermissions" \
  "6c. worker.md permissionMode is bypassPermissions"

# mcpServers: zero MCP tools, at the TOOL level: a `tools:` allow-list with no `mcp__` entry already
# means no MCP tool is invocable regardless of what connects, and disallowedTools makes that
# explicit and keeps it true even if `tools:` is ever loosened. See the mcpServers finding in
# CLAUDE-APPENDIX.md (merge-vs-replace, sourced against the installed CLI) that this pins.
assert_contains "$fm" "disallowedTools:" \
  "6e. worker.md declares a disallowedTools line"
assert_contains "$(sed -n 's/^disallowedTools: *//p' <<<"$fm")" "mcp__" \
  "6f. that disallowedTools line denies the mcp__ tool namespace"
assert_not_contains "$fm" "mcpServers:" \
  "6g. worker.md does not declare mcpServers -- omitted IS the zero-MCP state here, not a list to merge/replace"

# isolation: 5b above already prohibits the Agent-tool CALLER from passing isolation: "worktree"
# to this agent type, because a meta-repo's nested sub-repo .git directories don't come along into
# a bare git worktree. A frontmatter isolation: worktree DEFAULT would trigger the exact same
# breakage from the other side -- every future interactive spawn, whether or not the caller asked
# for it -- so it must never be declared here either.
assert_not_contains "$fm" "isolation:" \
  "6h. worker.md does not declare isolation -- worktree would break this meta-repo's nested .git dirs"

# hooks: a SubagentStop hook (agent-progress-guard.sh) already supervises every subagent at the
# settings.json level (scaffold.sh writes it project-wide; every subagent loads project settings). A
# hooks: entry here would be a second registration of the same supervision for the same children.
assert_not_contains "$fm" "hooks:" \
  "6i. worker.md does not declare hooks -- SubagentStop supervision is owned once, at settings.json"

# ── 7. Hazard lookup ────────────────
# The packet injects gotchas only for the paths the ticket names, so worker.md must tell the worker to run
# the lookup itself for any other path it touches.
assert_contains "$body" "gotchas-for-paths.sh" \
  "7. worker.md instructs running the shared hazard-lookup script itself"
GOTCHA_SCRIPT="$(cd "$DIR/.." && pwd)/gotchas-for-paths.sh"
assert_eq "$([ -f "$GOTCHA_SCRIPT" ] && echo yes || echo no)" "yes" \
  "7b. the script worker.md points at actually exists in templates/govern"

# ── 8. the question goes UP to the advisor, with no claim step ────────────────────────────────
assert_not_contains "$body" "claim <N>" \
  "8a. worker.md has no consult-claim step (the channel is not budget-gated)"
assert_contains "$body" "SendMessage" \
  "8b. worker.md instructs messaging the advisor that dispatched it"
assert_contains "$body" "STOP and" \
  "8c. the question BLOCKS: explicit instruction to stop rather than proceed on a guess"
assert_not_contains "$body" "spawn exactly ONE" \
  "8d. worker.md carries no spawn-a-fresh-child instruction"
assert_contains "$body" "escalation" \
  "8e. the answer to an unresolvable fork is an honest escalation"
assert_not_contains "$body" 'subagent_type: "worker"' \
  "8f. worker.md does not name itself as a subagent_type (worker-retry is a copy of this body)"

# ── 9. validation records: looked up before a costly live verification, as guidance ────────────
# The rule must reach a retry too, so it is pinned in worker.md and in the generated worker-retry.md.
for _wf in "$WORKER_MD" "$AGENTS_DIR/worker-retry.md"; do
  [ -f "$_wf" ] || continue
  _wb="$(cat "$_wf")"; _wn="$(basename "$_wf")"
  assert_contains "$_wb" "npm run validation:find --" \
    "9. $_wn tells the worker to run validation:find before a costly live verification"
  assert_contains "$_wb" "nothing refuses a run" \
    "9b. $_wn keeps it guidance: nothing refuses a run"
  assert_contains "$_wb" "a path match never substitutes on" \
    "9c. $_wn says a path match alone is no substitute for the worker's judgment"
done
FIND_SCRIPT="$(cd "$DIR/.." && pwd)/validation-find.sh"
assert_eq "$([ -f "$FIND_SCRIPT" ] && echo yes || echo no)" "yes" \
  "9d. the script the doctrine points at exists in templates/govern"

# ── 10. how a report's grades land: a wrong grade here closes a ticket or keeps it open ─────────
for _wf in "$WORKER_MD" "$AGENTS_DIR/worker-retry.md"; do
  [ -f "$_wf" ] || continue
  _wb="$(tr '\n' ' ' < "$_wf" | tr -s ' ')"; _wn="$(basename "$_wf")"
  assert_contains "$_wb" "the ticket stays open with only that clause" \
    "10. $_wn says what a 'not met' clause does"
  assert_contains "$_wb" "Work the advisor does after merging (cutting a release) is \`not applicable\`" \
    "10b. $_wn grades the advisor's post-merge work not applicable"
  assert_contains "$_wb" "the group member the clause belongs to, else the primary" \
    "10c. $_wn lets a clause name its ticket"
  assert_contains "$_wb" "before any merge until the advisor applies it and passes \`--migration-applied\`" \
    "10d. $_wn states the migration refusal and its flag"
  assert_contains "$_wb" "one whole paragraph or bullet, never a heading" \
    "10e. $_wn says what evicts may name"
done

assert_done
