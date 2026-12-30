#!/usr/bin/env bash
# claudemd-trim.sh: evidence-based, reversible SUGGESTION engine for the workspace root CLAUDE.md.
# Pure bash + awk/sed/jq, ZERO model calls.
#
# Principles (locked):
#   1. The unit of removal is a markdown BLOCK: a heading line, a bullet plus its indented
#      continuation lines, a paragraph, or a whole fenced code block. That is the smallest unit
#      whose removal cannot produce invalid markdown. Never a char truncation, never a raw line.
#   2. Trim candidates come from EVIDENCE, not from size or age.
#   3. Every removal is a reversible MOVE into CLAUDE-APPENDIX.md, never a delete.
#   4. NOTHING AUTOMATIC EVER EDITS CLAUDE.md. The only writers are explicit operator actions:
#      `--apply <hash>` here, and the /shiploop:compress playbook. This script used to auto-move
#      blocks it judged mechanically dead; on 2026-09-08 that quietly demoted 81 lines out of a
#      7,109-byte CLAUDE.md, every load-bearing anti-pattern included, because those rules cite
#      hub-only paths that a scaffolded workspace legitimately does not have. Detection is cheap
#      and often wrong; the edit is expensive and irreversible in practice. So: detect, classify,
#      report. A human decides.
#   5. Operator verdicts live OUTSIDE the file (governor/claudemd-verdicts.json), keyed by the
#      block's content hash, so a verdict dies exactly when the text it covered changes. No tool
#      bookkeeping in CLAUDE.md.
#
# The automatic run detects and reports only. Over budget, every non-protected block is classified
# into exactly one class and the candidates are written to governor/claudemd-trim-proposals.md:
#   * dead-citation  the block cites at least one backticked repo path or GOVERN_*/SHIPLOOP_*/WSP_*
#                    knob and EVERY citation is dead: the path is absent from the workspace root,
#                    from every sub-repo listed in scripts/lib/workspace.sh, AND from every
#                    templates/ tree in the workspace (a hub-only-by-design path such as
#                    `test/assert.sh` resolves LIVE there); the knob appears nowhere under
#                    scripts/ or templates/ in a non-.md file (a knob that only a doc still names is
#                    dead), or an `npm|pnpm|yarn|bun run <script>` citation names a script the target
#                    repo's package.json does not define.
#   * duplicate      an exact content hash seen earlier in the file; the FIRST copy is never a
#                    candidate.
#   * jit-candidate  the block cites a path that EXISTS. The citation is a mechanically detectable
#                    trigger, so the rule can be loaded just in time instead of every turn.
#   * judgment       no mechanically detectable trigger: no citations at all, or only citations
#                    that cannot be checked (absolute/home paths, globs). NEVER a candidate and
#                    never written as a proposal.
# Never a candidate at all: the file's first block, every heading, a block stamped --still-true,
# and anything the LOAD-BEARING GUARD protects (a block under a heading matching
# anti-pattern|load-bearing|hard rule, or whose own text says load-bearing). Those are judgment.
# dead-citation and duplicate rank above jit-candidate; within a class, largest first.
#
# Targets. `--targets` lists every file a session in this workspace can load, by load class:
#   every-turn  the root CLAUDE.md and CLAUDE.local.md, `.claude/rules/*.md` with no `paths:`, plus the
#               project MEMORY.md and the user-global CLAUDE.md (both report-only: no budget verdict)
#   in-repo     each sub-repo's CLAUDE.md (budget 15000)
#   on-touch    a CLAUDE.md deeper in the root or a sub-repo, and `.claude/rules/*.md` with `paths:`
#               (budget 8000): Claude Code loads these when a file in their directory is read
#   on-demand   the root and sub-repo CLAUDE-APPENDIX.md
#   hook        each rule pack's text, hub packs and workspace-local packs (budget 4500; two packs in
#               one call share a 10,000-char string, and a longer one reaches the model as a path)
# An appendix is not re-sent per turn, so it has no jit-candidate class: a block that cites a live
# path is judgment there. Only the root CLAUDE.md is ever written (`--apply`, `--still-true`, the
# proposals file); any other target is detect-and-report on stdout.
#
# Usage:
#   claudemd-trim.sh                      detect + report; writes proposals, never CLAUDE.md
#   claudemd-trim.sh --dry-run            print what it would report; change nothing on disk
#   claudemd-trim.sh --apply <hash>       OPERATOR ACTION: move the ONE block with that content
#                                         hash (full hash or a unique prefix of 8+ hex chars) to
#                                         the appendix; refused when it matches zero or several
#                                         current blocks (root CLAUDE.md only)
#   claudemd-trim.sh --still-true <hash>  record an operator verdict in claudemd-verdicts.json
#                                         (schema: hash -> {verdict: "still-true", ts}); that block
#                                         stops being proposed until its text, and therefore its
#                                         hash, changes. Any failure reading the verdicts file
#                                         (missing, corrupt, partial) reads as NOT stamped.
#   claudemd-trim.sh --targets            read-only: one line per loadable file or rule pack with
#                                         chars, budget, under/over/report-only, load class and path
#   claudemd-trim.sh --sections [file]    read-only: per-`## ` section byte table, largest first,
#                                         sections over GOVERN_LESSON_MAX_CHARS marked (default file:
#                                         the root CLAUDE.md)
#   claudemd-trim.sh --file <path>        the detect + classify run against any target `--targets`
#                                         lists, named as `--targets` prints it (default: the root).
#                                         A path under the worktree base reads that worktree's file
#                                         but is looked up as the same path under the workspace root.
#   claudemd-trim.sh --loaded [--days N]  read-only: what the last N days (default 7) of transcripts
#                                         loaded: nested CLAUDE.md files by path, hook context by
#                                         hook, and the worktree CLAUDE.md load count
#   claudemd-trim.sh --audit <repo> [--dir <path>] [--base <ref>] [--allow <file>]
#                                         read-only: every non-heading paragraph of <repo>'s CLAUDE.md
#                                         at <ref> (default origin/main) must still exist in a tracked
#                                         CLAUDE.md or appendix, verbatim or line by line; text under
#                                         80 chars must be a whole line or bullet there, not part of
#                                         one. A paragraph that does not exits 1 unless <file> (one
#                                         distinctive substring per line) names it. A
#                                         `Long form: <path> (<title>)` summary must still contain the
#                                         identifiers it cites. --dir names the root of the tree to
#                                         read (a worktree), and <repo> is looked up inside it; the
#                                         default is this workspace. Refused when no CLAUDE.md or
#                                         appendix differs from <ref>.
#   claudemd-trim.sh --preflight <path>   read-only: what a new CLAUDE.md at <path> would trip (CI path
#                                         filters, go:embed, Next.js routes, change-detection scripts)
# Env:
#   SHIPLOOP_CLAUDEMD_MAX_CHARS   total CLAUDE.md budget (default 14000). GOVERN_LESSON_BUDGET_CHARS
#                                 wins when set, the same precedence doctor uses.
#   GOVERN_LESSON_MAX_CHARS       per-section cap `--sections` marks against (default 600), the same
#                                 cap doctor reports.
#   GOVERN_CLAUDEMD_SUGGEST=0     silence the one-line "run /shiploop:compress" suggestion; the
#                                 proposals file is still written.
# Exit: 0 = under budget, nothing to do, --dry-run, or an operator command that succeeded;
#       3 = compression candidates exist (proposals written). Never an error, and callers must not
#           let it change a governor run's exit status; 1 = usage error or refusal.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"
govern::require jq

CT_CLAUDE="$WS_ROOT/CLAUDE.md"
CT_APPENDIX="$WS_ROOT/CLAUDE-APPENDIX.md"
CT_PROPOSALS="$GOVERNOR_DIR/claudemd-trim-proposals.md"
CT_VERDICTS="$GOVERNOR_DIR/claudemd-verdicts.json"
CT_BUDGET="${GOVERN_LESSON_BUDGET_CHARS:-${SHIPLOOP_CLAUDEMD_MAX_CHARS:-14000}}"
# Fixed per-class budgets for the files that load in-repo, on touch, or through a hook.
CT_BUDGET_REPO=15000
CT_BUDGET_TOUCH=8000
CT_BUDGET_PACK=4500
CT_UTC_DATE="$(date -u +%Y-%m-%d)"
CT_UTC_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

CT_WORK="$(mktemp -d)"
trap 'rm -rf "$CT_WORK"' EXIT

ct::sha() { # stdin -> sha256 hex on stdout
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
  else shasum -a 256 | awk '{print $1}'; fi
  return 0
}

# Parse <file> into block files under <outdir>: one NNNN.block per block plus ranges.tsv rows of
# "idx<TAB>kind<TAB>startline<TAB>endline" (kind: heading|fence|bullet|para). Fence-aware: a fenced
# code block is ONE block and is never split. A flush-left bullet owns its indented continuation
# lines, including those after a blank line and any fence among them, and stops at the next
# flush-left line. Contiguous flush-left prose, tables included, is one paragraph. Blank lines
# separate all other blocks.
ct::parse() { # <file> <outdir>
  local file="$1" out="$2"
  mkdir -p "$out"
  : > "$out/ranges.tsv"
  awk -v out="$out" '
    function bfile() { return sprintf("%s/%04d.block", out, bidx) }
    function openb(kind) { inb = 1; bkind = kind; bstart = NR; bprev = NR; print $0 > bfile() }
    function closeb() {
      if (!inb) return
      close(bfile())
      printf "%d\t%s\t%d\t%d\n", bidx, bkind, bstart, bprev >> (out "/ranges.tsv")
      bidx++; inb = 0
    }
    # Blank lines inside a bullet are held until the next line says whether the bullet goes on.
    function flushblank(   i) { for (i = 1; i <= nb; i++) print blank[i] > bfile(); nb = 0 }
    function keep() { flushblank(); print $0 > bfile(); bprev = NR }
    BEGIN { bidx = 0; inb = 0; infence = 0; nb = 0; bfence = "" }
    {
      if (bfence != "") {
        keep()
        if ($0 ~ bfence) bfence = ""
        next
      }
      if (inb && bkind == "bullet") {
        if ($0 ~ /^[ \t]*$/) { blank[++nb] = $0; next }
        if ($0 ~ /^[ \t]/) {
          keep()
          if ($0 ~ /^[ \t]+(```|~~~)/) bfence = ($0 ~ /^[ \t]+~~~/) ? "^[ \t]*~~~" : "^[ \t]*```"
          next
        }
        nb = 0
        closeb()
      }
      if (infence) {
        print $0 > bfile(); bprev = NR
        if ($0 ~ fcloser) { infence = 0; closeb() }
        next
      }
      if ($0 ~ /^[ \t]*$/) { closeb(); next }
      if ($0 ~ /^ {0,3}```/ || $0 ~ /^ {0,3}~~~/) {
        closeb(); openb("fence"); infence = 1
        fcloser = ($0 ~ /^ {0,3}~~~/) ? "^ {0,3}~~~" : "^ {0,3}```"
        next
      }
      if ($0 ~ /^#+[ \t]/) { closeb(); openb("heading"); closeb(); next }
      if ($0 ~ /^([-*+]|[0-9]+[.)])([ \t]|$)/) { closeb(); openb("bullet"); next }
      if ($0 ~ /^[ \t]/) {
        if (inb) { print $0 > bfile(); bprev = NR } else { openb("para") }
        next
      }
      if (inb && bkind == "para") { print $0 > bfile(); bprev = NR; next }
      closeb(); openb("para"); next
    }
    END { closeb() }
  ' "$file"
  return 0
}

# Load blocks of <file> into parallel arrays and compute the content hash per block: sha256 over
# kind + newline + whitespace-normalized text (runs collapsed to one space, line ends trimmed).
# Position independent by construction: the hash survives moving or re-indenting a block and dies
# on any wording change, which is exactly the lifetime an out-of-file verdict must have.
CT_N=0
ct::load() { # <file>
  local file="$1" idx kind s e bf
  rm -rf "$CT_WORK/blocks"
  ct::parse "$file" "$CT_WORK/blocks"
  CT_N=0; CT_KIND=(); CT_START=(); CT_END=(); CT_BYTES=(); CT_HASH=(); CT_FILE=(); CT_HEAD=()
  local head=""
  while IFS=$'\t' read -r idx kind s e; do
    bf="$(printf '%s/blocks/%04d.block' "$CT_WORK" "$idx")"
    [[ -f "$bf" ]] || continue
    # Nearest preceding heading, so the load-bearing guard can read a block's section context.
    if [[ "$kind" == "heading" ]]; then head="$(head -n 1 "$bf")"; fi
    CT_HEAD[$CT_N]="$head"
    CT_KIND[$CT_N]="$kind"
    CT_START[$CT_N]="$s"
    CT_END[$CT_N]="$e"
    CT_FILE[$CT_N]="$bf"
    CT_BYTES[$CT_N]="$(wc -c < "$bf" | tr -d '[:space:]')"
    CT_HASH[$CT_N]="$({ printf '%s\n' "$kind"; sed -e 's/[[:space:]]\{1,\}/ /g' -e 's/^ //' -e 's/ $//' "$bf"; } | ct::sha)"
    CT_N=$((CT_N+1))
  done < "$CT_WORK/blocks/ranges.tsv"
  return 0
}

# Every root a citation may resolve against: the workspace root plus each sub-repo listed in
# scripts/lib/workspace.sh. (REPOS and wsp_repo_localdir come from sourcing common.sh.)
ct::roots() {
  local r d
  printf '%s\n' "$WS_ROOT"
  for r in ${REPOS[@]+"${REPOS[@]}"}; do
    d="$(wsp_repo_localdir "$r" 2>/dev/null || true)"
    if [[ -n "$d" ]]; then printf '%s\n' "$d"; fi
  done
  return 0
}

# SUFFIX FALLBACK, ported from a live fleet's fix to this exact function (aquanode, commit 15bf864;
# read-only reference, not this repo). The direct per-root checks below only resolve a citation
# written relative to the workspace root or to a sub-repo ROOT. Most citations in CLAUDE.md are
# neither: they name a script by its bare basename (`check-indexed-urls-live.sh` is really
# website/scripts/check-indexed-urls-live.sh there) or by a partial path (`tickets.md` is really
# queue/tickets.md). Without this, 9 live rules were queued for eviction as "dead citations" on that
# fleet's own workspace: the same failure the budget sweep in THIS repo had already committed
# twice: an auto-remover proving death from its own narrow lookup. An auto-remover must fail toward
# KEEPING, so a match anywhere under any of this workspace's roots counts as live. Built once per
# run and cached in CT_PATH_INDEX.
#
# Indexing every root from ct::roots() (not just WS_ROOT, which is all the ported fix needed on a
# single-repo workspace) is the "add on top" this port needs for a hub/sub-repo layout: a path
# resolving under any sub-repo's templates/ tree reads LIVE as a plain side effect of the same
# suffix match, no separate templates-specific lookup required. `test/assert.sh` matches the
# `…/shiploop/templates/govern/test/assert.sh` index line by the `/test/assert.sh` suffix test below,
# which is exactly the hub-only-by-design false positive this fix addresses (govern's test suite
# ships only inside the hub's templates/, never copied into a scaffolded workspace).
ct::path_index() {
  [[ -z "${CT_PATH_INDEX:-}" ]] || return 0
  CT_PATH_INDEX="$CT_WORK/pathindex.txt"
  : > "$CT_PATH_INDEX"
  while IFS= read -r d; do
    # .wt: the default worktree base lives INSIDE the workspace root now, and each entry under it
    # is a full nested checkout of every sub-repo — walking into it would multiply this index by
    # the number of live worktrees for zero benefit (a citation only needs to resolve once, at the
    # real root/sub-repo paths this same find already covers).
    find "$d" \( -name node_modules -o -name .git -o -name .next -o -name dist -o -name .wt \) -prune \
      -o -print 2>/dev/null | sed -e "s|^$d/||" >> "$CT_PATH_INDEX" || :
  done < <(ct::roots)
  return 0
}

# Does <workspace-relative path> exist at the workspace root, inside any sub-repo, or (via the
# suffix fallback) as a basename or partial path anywhere under any of them? One hit anywhere makes
# the citation LIVE.
ct::path_exists() { # <relpath>
  local p="$1" d
  while IFS= read -r d; do
    if [[ -e "$d/$p" ]]; then return 0; fi
  done < <(ct::roots)
  ct::path_index
  grep -qxF -- "$p" "$CT_PATH_INDEX" 2>/dev/null && return 0
  grep -qF -- "/$p" "$CT_PATH_INDEX" 2>/dev/null && return 0
  return 1
}

# A knob is LIVE when its name appears anywhere under scripts/ or templates/ in a non-.md file (reads,
# defaults and comments included). Deliberately wider than "assigned somewhere": the conservative
# direction for an auto-remover is fewer proofs of death, never a wrong one. A .md file does not
# count: a knob that only a doc still names was dropped by the code, and the doc is the stale part.
ct::var_live() { # <NAME>
  local r d
  while IFS= read -r r; do
    for d in "$r/scripts" "$r/templates"; do
      [[ -d "$d" ]] || continue
      if grep -rqF --exclude='*.md' -- "$1" "$d" 2>/dev/null; then return 0; fi
    done
  done < <(ct::roots)
  return 1
}

# Status line for a `<pm> run <script>` citation: dead when the target repo's package.json exists and
# defines no such script, live when it does, unproven when there is no readable package.json to ask.
ct::script_status() { # <script> <token>
  local pj="${CT_PKG_DIR:-$WS_ROOT}/package.json"
  if [[ ! -f "$pj" ]] || ! jq -e 'type == "object"' "$pj" >/dev/null 2>&1; then
    printf 'unproven\t%s\n' "$2"
  elif jq -e --arg s "$1" '(.scripts // {}) | has($s)' "$pj" >/dev/null 2>&1; then
    printf 'live\t%s\n' "$2"
  else
    printf 'dead\t%s\n' "$2"
  fi
  return 0
}

# Print one "<status>\t<token>" line per checkable citation in the block; status is dead, live or
# unproven. Backticked tokens only. A token is a citation when it is a GOVERN_*/SHIPLOOP_*/WSP_*
# knob name, a `<pm> run <script>` command, or looks like a repo path (contains "/" or ends in .sh/.md/.js/.ts/.json). URLs are
# not repo paths; absolute or home paths and glob/expansion characters make a path unprovable, and
# an unproven citation keeps the block out of the dead-citation class (it becomes jit-candidate if
# something else on it is live, otherwise judgment).
ct::citations() { # <blockfile>
  local bf="$1" tok w
  { grep -oE '`[^`]{1,200}`' "$bf" 2>/dev/null || true; } | sed -e 's/^`//' -e 's/`$//' | sort -u | \
  while IFS= read -r tok; do
    [[ -n "$tok" ]] || continue
    if [[ "$tok" =~ ^(GOVERN|SHIPLOOP|WSP)_[A-Z0-9_]+$ ]]; then
      if ct::var_live "$tok"; then printf 'live\t%s\n' "$tok"; else printf 'dead\t%s\n' "$tok"; fi
      continue
    fi
    if [[ "$tok" =~ ^(npm|pnpm|yarn|bun)[[:space:]]+run[[:space:]]+([A-Za-z0-9:_.-]+) ]]; then
      ct::script_status "${BASH_REMATCH[2]}" "$tok"
      continue
    fi
    w="${tok%% *}"          # `scripts/x.sh --flag` cites scripts/x.sh
    w="${w#./}"
    case "$w" in
      *://*) continue ;;    # URL, not a repo path
    esac
    if [[ "$w" != */* && ! "$w" =~ \.(sh|md|js|ts|json)$ ]]; then continue; fi
    case "$w" in
      /*|~*) printf 'unproven\t%s\n' "$w"; continue ;;
      *[\*\?\[\$\{]*) printf 'unproven\t%s\n' "$w"; continue ;;
      # A `<placeholder>` segment names a shape, not a file, and a git refspec is not a path at all.
      # Both used to resolve as dead and evict a live rule on the fleet this fix was ported from
      # (a `logs/investigations/<bug>/` citation, an `origin/main` mention), ported verbatim.
      *\<*\>*) printf 'unproven\t%s\n' "$w"; continue ;;
      origin/*|upstream/*|HEAD|HEAD~*) printf 'unproven\t%s\n' "$w"; continue ;;
    esac
    if ct::path_exists "$w"; then printf 'live\t%s\n' "$w"; else printf 'dead\t%s\n' "$w"; fi
  done
  return 0
}

# Evaluate one block's citation evidence into CT_EV_DEAD/CT_EV_LIVE/CT_EV_UNPROVEN (counts) and
# CT_EV_DEADLIST/CT_EV_LIVELIST/CT_EV_UNPROVENLIST (first three tokens each, backticked).
ct::evaluate() { # <blockfile>
  local st tok
  CT_EV_DEAD=0; CT_EV_LIVE=0; CT_EV_UNPROVEN=0
  CT_EV_DEADLIST=""; CT_EV_LIVELIST=""; CT_EV_UNPROVENLIST=""
  while IFS=$'\t' read -r st tok; do
    [[ -n "$st" ]] || continue
    case "$st" in
      dead)
        CT_EV_DEAD=$((CT_EV_DEAD+1))
        if [[ "$CT_EV_DEAD" -le 3 ]]; then CT_EV_DEADLIST="${CT_EV_DEADLIST:+$CT_EV_DEADLIST, }\`$tok\`"; fi ;;
      live)
        CT_EV_LIVE=$((CT_EV_LIVE+1))
        if [[ "$CT_EV_LIVE" -le 3 ]]; then CT_EV_LIVELIST="${CT_EV_LIVELIST:+$CT_EV_LIVELIST, }\`$tok\`"; fi ;;
      unproven)
        CT_EV_UNPROVEN=$((CT_EV_UNPROVEN+1))
        if [[ "$CT_EV_UNPROVEN" -le 3 ]]; then CT_EV_UNPROVENLIST="${CT_EV_UNPROVENLIST:+$CT_EV_UNPROVENLIST, }\`$tok\`"; fi ;;
    esac
  done < <(ct::citations "$1")
  return 0
}

# LOAD-BEARING GUARD. A block is protected, and therefore classified `judgment` and never proposed,
# when its section heading names it as one of the rules the workspace cannot lose, or when the block
# itself says so. This is the direct fix for the 2026-09-08 regression: every one of 17 anti-patterns
# was demoted out of the always-loaded file because they cite hub-only paths. A rule that had to be
# written down because something broke is exactly the rule a size heuristic should never touch.
CT_LOADBEARING_RE='anti-pattern|load-bearing|hard rule'
ct::load_bearing() { # <idx> -> 0 when protected
  local i="$1"
  if [[ -n "${CT_HEAD[$i]}" ]] && grep -qiE -- "$CT_LOADBEARING_RE" <<<"${CT_HEAD[$i]}"; then return 0; fi
  if grep -qiF -- 'load-bearing' "${CT_FILE[$i]}"; then return 0; fi
  return 1
}

# OPERATOR PATH ONLY (--apply is the only caller): nothing automatic may reach this function.
# Remove the given "start-end" line ranges from <file>, swallowing the blank run that directly
# follows each removed range (the block separator) so exactly one blank keeps separating the
# neighbours, and trimming trailing blanks only when the file's tail block was removed. Everything
# outside those spans is byte-identical.
ct::remove_ranges() { # <file> <s-e> [<s-e> ...]
  local file="$1" tmpf; shift
  tmpf="$(mktemp "$CT_WORK/rm.XXXXXX")"
  awk -v rlist="$*" '
    BEGIN {
      n = split(rlist, R, " ")
      for (i = 1; i <= n; i++) { split(R[i], ab, "-"); for (j = ab[1] + 0; j <= ab[2] + 0; j++) del[j] = 1 }
    }
    { L[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (del[i] && !del[i + 1]) { j = i + 1; while (j <= NR && L[j] ~ /^[ \t]*$/) { del[j] = 1; j++ } }
      }
      olast = NR; while (olast >= 1 && L[olast] ~ /^[ \t]*$/) olast--
      if (olast >= 1 && del[olast]) {
        e = olast - 1
        while (e >= 1 && (del[e] || L[e] ~ /^[ \t]*$/)) { del[e] = 1; e-- }
      }
      for (i = 1; i <= NR; i++) if (!del[i]) print L[i]
    }
  ' "$file" > "$tmpf"
  # Written in place so the file keeps its mode.
  cat "$tmpf" > "$file"
  return 0
}

# Append one block to the appendix under a dated per-label heading (opened once per run per label),
# preceded by a one-line provenance note naming the source file. OPERATOR PATH ONLY: the only caller
# is --apply. Nothing on the automatic path may reach this function.
CT_LAST_SECTION=""
ct::append_block() { # <label> <provenance> <blockfile>
  local label="$1" prov="$2" bf="$3"
  if [[ "$CT_LAST_SECTION" != "$label" ]]; then
    printf '\n## Trimmed %s (%s)\n' "$CT_UTC_DATE" "$label" >> "$CT_APPENDIX"
    CT_LAST_SECTION="$label"
  fi
  printf '\n> %s\n\n' "$prov" >> "$CT_APPENDIX"
  cat "$bf" >> "$CT_APPENDIX"
  return 0
}

# Is there a live still-true verdict for <full hash>? Missing, corrupt or partially valid verdict
# files all read as NOT stamped: jq failures collapse to an empty string here.
ct::verdict_live() { # <full hash>
  local v
  [[ -f "$CT_VERDICTS" ]] || return 1
  v="$(jq -r --arg h "$1" '.[$h].verdict // empty' "$CT_VERDICTS" 2>/dev/null || true)"
  if [[ "$v" == "still-true" ]]; then return 0; fi
  return 1
}

# Resolve <hash-or-prefix> (8+ hex chars) against the currently loaded blocks. Refuses on zero
# matches (the text changed, or the block already moved: the verdict/apply must die with it) and on
# several matches (never guess). Sets CT_FOUND to the matched index.
ct::find_block() { # <hash-or-prefix>
  local q="$1" i n=0
  CT_FOUND=-1
  [[ "$q" =~ ^[0-9a-f]{8,64}$ ]] || govern::die "trim: '$q' is not a content hash (8 to 64 lowercase hex chars)"
  i=0
  while [[ "$i" -lt "$CT_N" ]]; do
    case "${CT_HASH[$i]}" in
      "$q"*) n=$((n+1)); CT_FOUND=$i ;;
    esac
    i=$((i+1))
  done
  if [[ "$n" -eq 0 ]]; then govern::die "trim: no current block matches hash '$q' (its text changed, or it was already moved): refusing"; fi
  if [[ "$n" -gt 1 ]]; then govern::die "trim: hash prefix '$q' matches $n blocks: give more characters"; fi
  return 0
}

ct::first_line() { # <blockfile> -> first line, truncated, tabs flattened (it rides in a TSV)
  head -n 1 "$1" | tr '\t' ' ' | cut -c1-70
  return 0
}

# The Claude config dir and the workspace's project memory dir (the same encoding spend.sh uses).
ct::config_dir() { printf '%s' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; return 0; }
ct::project_dir() { # -> path (it may not exist)
  local enc; enc="$(printf '%s' "$WS_ROOT" | sed 's/[^A-Za-z0-9]/-/g')"
  printf '%s/projects/%s' "$(ct::config_dir)" "$enc"
  return 0
}

# The worktree base with no trailing slash, "" when the workspace names none.
ct::wt_base() {
  local b="${WORKTREE_BASE:-}"
  case "$b" in ''|*__*__*) return 0 ;; esac
  while [[ "$b" == */ && "$b" != "/" ]]; do b="${b%/}"; done
  printf '%s' "$b"
  return 0
}
ct::wt_inside_root() { # 0 when the worktree base sits at or under the workspace root
  local b; b="$(ct::wt_base)"
  [[ -n "$b" ]] || return 1
  case "$b" in "$WS_ROOT"|"$WS_ROOT"/*) return 0 ;; esac
  return 1
}

ct::nchars() { # stdin -> character count
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8", "replace")))'
  else
    wc -c | tr -d '[:space:]'
  fi
  return 0
}

# Every CLAUDE.md strictly below <dir>, pruning .git, node_modules, vendor, worktree checkouts and
# the other sub-repos (each is listed from its own root).
ct::find_nested() { # <dir>
  local dir="$1" wtb sub
  local -a prune=()
  wtb="$(ct::wt_base)"
  if ct::wt_inside_root && [[ -n "$wtb" ]]; then prune+=(-path "$wtb" -prune -o); fi
  if [[ "$dir" == "$WS_ROOT" ]]; then
    while IFS= read -r sub; do
      [[ "$sub" != "$WS_ROOT" ]] && prune+=(-path "$sub" -prune -o)
    done < <(ct::roots)
  fi
  find -H "$dir" \( -name .git -o -name node_modules -o -name vendor -o -name .worktrees \) -prune -o \
    ${prune[@]+"${prune[@]}"} -type f -name CLAUDE.md ! -path "$dir/CLAUDE.md" -print 2>/dev/null | LC_ALL=C sort
  return 0
}

# Does a rules file carry a `paths:` key in its leading frontmatter?
ct::rule_has_paths() { # <file>
  awk 'NR == 1 { if ($0 != "---") exit 1; next } /^---[[:space:]]*$/ { exit 1 } /^paths:/ { found = 1; exit 0 } END { exit found ? 0 : 1 }' "$1"
}

# Rule-pack names. Hub packs are the `name) cat <<'EOF'` arms of rules-on-touch.sh's pack_text;
# workspace-local packs are the `add_pack <name>` calls in scripts/rules-on-touch.local.sh.
ct::hub_hook() { # -> path of the rules-on-touch hook this tree ships, "" when none
  local f
  for f in "$DIR/../hooks/rules-on-touch.sh" "$DIR/../rules-on-touch.sh" "$WS_ROOT/scripts/rules-on-touch.sh"; do
    if [[ -f "$f" ]]; then printf '%s' "$f"; return 0; fi
  done
  return 0
}
ct::local_hook() { printf '%s' "${GOVERN_RULES_LOCAL:-$WS_ROOT/scripts/rules-on-touch.local.sh}"; return 0; }
ct::pack_names() { # -> "hub|local<TAB>name" per pack
  local h l
  h="$(ct::hub_hook)"; l="$(ct::local_hook)"
  if [[ -n "$h" ]]; then
    awk '/^    [a-z0-9_-]+\) cat <<.EOF.$/ { n = $1; sub(/\)$/, "", n); print "hub\t" n }' "$h"
  fi
  if [[ -f "$l" ]]; then
    { grep -oE 'add_pack +[A-Za-z0-9_-]+' "$l" 2>/dev/null || true; } | awk '{print "local\t" $2}' | sort -u
  fi
  return 0
}
ct::pack_text() { # <hub|local> <name>
  local src="$1" name="$2" h s
  if [[ "$src" == "hub" ]]; then
    h="$(ct::hub_hook)"
    [[ -n "$h" ]] || return 0
    s="    $name) cat <<'EOF'"
    awk -v s="$s" '$0 == s { on = 1; next } on && $0 == "EOF" { exit } on { print }' "$h"
  else
    ( set +eu; . "$(ct::local_hook)" >/dev/null 2>&1; rules_local_pack_text "$name" 2>/dev/null ) || true
  fi
  return 0
}

# Every file a session in this workspace can load, plus each rule pack, one tab-separated row each:
#   <abs>  <display>  <load class>  <kind>  <pkgdir>  <budget or ->  <report-only or ->
# kind is claude | appendix | pack. A pack has no file: abs is pack:hub or pack:local and display
# is hook:<name>.
# Display is the workspace-relative path (absolute for a file outside the workspace).
ct::row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; return 0; }
ct::targets() {
  local r d f cfg mem src name
  local -a dirs=()
  cfg="$(ct::config_dir)"
  ct::row "$CT_CLAUDE" "CLAUDE.md" "every-turn" "claude" "$WS_ROOT" "$CT_BUDGET" "-"
  if [[ -f "$WS_ROOT/CLAUDE.local.md" ]]; then
    ct::row "$WS_ROOT/CLAUDE.local.md" "CLAUDE.local.md" "every-turn" "claude" "$WS_ROOT" "$CT_BUDGET" "-"
  fi
  for f in "$WS_ROOT"/.claude/rules/*.md; do
    [[ -f "$f" ]] || continue
    if ct::rule_has_paths "$f"; then continue; fi
    ct::row "$f" "${f#"$WS_ROOT"/}" "every-turn" "claude" "$WS_ROOT" "$CT_BUDGET" "-"
  done
  mem="$(ct::project_dir)/memory/MEMORY.md"
  if [[ -f "$mem" ]]; then ct::row "$mem" "$mem" "every-turn" "claude" "$WS_ROOT" "-" "report-only"; fi
  if [[ -f "$cfg/CLAUDE.md" ]]; then ct::row "$cfg/CLAUDE.md" "$cfg/CLAUDE.md" "every-turn" "claude" "$WS_ROOT" "-" "report-only"; fi
  while IFS= read -r d; do
    [[ "$d" != "$WS_ROOT" ]] || continue
    dirs+=("$d")
  done < <(ct::roots)
  for d in ${dirs[@]+"${dirs[@]}"}; do
    f="$d/CLAUDE.md"
    [[ -f "$f" ]] && ct::row "$f" "${f#"$WS_ROOT"/}" "in-repo" "claude" "$d" "$CT_BUDGET_REPO" "-"
  done
  while IFS= read -r f; do
    [[ -n "$f" ]] && ct::row "$f" "${f#"$WS_ROOT"/}" "on-touch" "claude" "$WS_ROOT" "$CT_BUDGET_TOUCH" "-"
  done < <(ct::find_nested "$WS_ROOT")
  for d in ${dirs[@]+"${dirs[@]}"}; do
    while IFS= read -r f; do
      [[ -n "$f" ]] && ct::row "$f" "${f#"$WS_ROOT"/}" "on-touch" "claude" "$d" "$CT_BUDGET_TOUCH" "-"
    done < <(ct::find_nested "$d")
  done
  for f in "$WS_ROOT"/.claude/rules/*.md; do
    [[ -f "$f" ]] || continue
    if ct::rule_has_paths "$f"; then ct::row "$f" "${f#"$WS_ROOT"/}" "on-touch" "claude" "$WS_ROOT" "$CT_BUDGET_TOUCH" "-"; fi
  done
  [[ -f "$CT_APPENDIX" ]] && ct::row "$CT_APPENDIX" "CLAUDE-APPENDIX.md" "on-demand" "appendix" "$WS_ROOT" "$CT_BUDGET" "-"
  for d in ${dirs[@]+"${dirs[@]}"}; do
    f="$d/CLAUDE-APPENDIX.md"
    [[ -f "$f" ]] && ct::row "$f" "${f#"$WS_ROOT"/}" "on-demand" "appendix" "$d" "$CT_BUDGET" "-"
  done
  while IFS=$'\t' read -r src name; do
    [[ -n "$name" ]] || continue
    ct::row "pack:$src" "hook:$name" "hook" "pack" "$WS_ROOT" "$CT_BUDGET_PACK" "-"
  done < <(ct::pack_names)
  return 0
}

# Resolve a --file/--sections argument against the target list and set CT_TARGET, CT_TLABEL, CT_TKIND
# and CT_PKG_DIR. Anything `--targets` does not list is refused. A path under the worktree base
# (<base>/<name>/<rest>) is looked up as <root>/<rest>, and CT_TARGET is the worktree's own file.
ct::select_target() { # <path as --targets prints it, or absolute>
  local want="${1#./}" abs disp cls kind pkg budget hint src="" wtb rest
  wtb="$(ct::wt_base)"
  if [[ -n "$wtb" && "$want" == "$wtb"/* ]]; then
    rest="${want#"$wtb"/}"
    [[ "$rest" == */* ]] || govern::die "trim: '$1' names a worktree root, not a file in one"
    src="$want"; want="$WS_ROOT/${rest#*/}"
  fi
  while IFS=$'\t' read -r abs disp cls kind pkg budget hint; do
    if [[ "$want" == "$disp" || "$want" == "$abs" ]]; then
      [[ "$kind" != "pack" ]] || govern::die "trim: '$1' is a rule pack with no file of its own; edit the hook that serves it"
      if [[ -n "$src" && ! -f "$src" ]]; then govern::die "trim: no $src"; fi
      CT_TARGET="${src:-$abs}"; CT_TLABEL="$disp"; CT_TKIND="$kind"; CT_PKG_DIR="$pkg"
      return 0
    fi
  done < <(ct::targets)
  govern::die "trim: '$1' is not a compressible target (run --targets to list them)"
}

# Per-`## ` section byte table of <file>, largest first; a section over the per-section cap is marked.
# Fence-aware (a `## ` inside a code fence is not a heading). Bytes, not characters.
ct::sections() { # <file>
  local f="$1" cap="${GOVERN_LESSON_MAX_CHARS:-600}"
  printf '%6s  %s\n' bytes section
  LC_ALL=C awk -v cap="$cap" '
    function emit() { if (h != "") printf "%6d  %s%s\n", n, h, (h ~ /^## / && n > cap) ? "  <- over " cap : "" }
    /^ {0,3}(```|~~~)/ { fence = !fence }
    !fence && /^## / { emit(); h = $0; n = 0 }
    { if (h == "") { pre += length($0) + 1 } else { n += length($0) + 1 } }
    END { emit(); if (pre > 0) printf "%6d  (before the first ## heading)\n", pre }
  ' "$f" | sort -rn
  printf '%6d  total\n' "$(wc -c < "$f" | tr -d '[:space:]')"
  return 0
}

# ── --loaded: what the workspace's recent sessions actually loaded ───────────
# Reads the main and subagent transcripts of the workspace's project dir (the same dir spend.sh
# resolves) that were touched within <days>, and tallies the attachment records that carry loaded
# text: nested CLAUDE.md files, and hook additionalContext strings. A hook string over 10,000 chars
# reaches the model only as a file path plus a short preview, so that count is its own column.
ct::loaded() { # <days>
  local days="$1" proj wtb inside=0
  command -v python3 >/dev/null 2>&1 || govern::die "trim: --loaded needs python3"
  proj="$(ct::project_dir)"
  if [[ ! -d "$proj" ]]; then printf 'no transcripts in %s\n' "$proj"; return 0; fi
  wtb="$(ct::wt_base)"
  if ct::wt_inside_root; then inside=1; fi
  python3 -I - "$proj" "$days" "$wtb" "$inside" <<'PY'
import sys, os, json, time, glob
proj, days, wtb, inside = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4] == "1"
cutoff = time.time() - days * 86400
mains = [f for f in glob.glob(os.path.join(proj, "*.jsonl")) if os.path.getmtime(f) >= cutoff]
subs = [f for f in glob.glob(os.path.join(proj, "*", "subagents", "*.jsonl")) if os.path.getmtime(f) >= cutoff]
files = sorted(mains + subs)
if not files:
    print("no transcripts in %s" % proj)
    sys.exit(0)
nested = {}   # path -> [loads, total chars]
hooks = {}    # hook -> [count, max chars, over 10000]
delivered = 0  # worktree CLAUDE.md files claudemd-on-touch.sh delivered (its text carries this marker)
for f in files:
    try:
        fh = open(f, encoding="utf-8", errors="replace")
    except OSError:
        continue
    with fh:
        for line in fh:
            if '"attachment"' not in line:
                continue
            try:
                a = json.loads(line).get("attachment")
            except Exception:
                continue
            if not isinstance(a, dict):
                continue
            t = a.get("type")
            if t == "nested_memory":
                path = a.get("path") or ""
                c = a.get("content")
                text = c.get("content", "") if isinstance(c, dict) else (c if isinstance(c, str) else "")
                n = nested.setdefault(path, [0, 0])
                n[0] += 1
                n[1] += len(text)
            elif t == "hook_additional_context":
                name = a.get("hookName") or "?"
                c = a.get("content")
                if isinstance(c, str):
                    c = [c]
                total = sum(len(x) for x in c if isinstance(x, str)) if isinstance(c, list) else 0
                if isinstance(c, list):
                    delivered += sum(x.count("(worktree copy") for x in c if isinstance(x, str))
                h = hooks.setdefault(name, [0, 0, 0])
                h[0] += 1
                h[1] = max(h[1], total)
                if total > 10000:
                    h[2] += 1
print("loaded within %d day(s): %d main and %d subagent transcripts" % (days, len(mains), len(subs)))
print()
print("nested_memory (by path)")
print("%7s %12s  %s" % ("loads", "chars/load", "path"))
for path, (n, ch) in sorted(nested.items(), key=lambda kv: (-kv[1][0], kv[0])):
    print("%7d %12d  %s" % (n, ch // n if n else 0, path))
if not nested:
    print("  (none)")
print()
print("hook_additional_context (by hook)")
print("%7s %10s %11s  %s" % ("count", "max chars", "over 10000", "hook"))
for name, (n, mx, over) in sorted(hooks.items(), key=lambda kv: (-kv[1][0], kv[0])):
    print("%7d %10d %11d  %s" % (n, mx, over, name))
if not hooks:
    print("  (none)")
print()
wt = 0
if wtb:
    wt = sum(v[0] for k, v in nested.items() if k.startswith(wtb.rstrip("/") + "/"))
# Claude Code loads nothing under an outside-root base itself, so a load there arrives either natively
# (a session launched inside the worktree) or through claudemd-on-touch.sh; the gap is real only when
# neither happened.
print("worktree CLAUDE.md loads: %d (%d native, %d delivered by claudemd-on-touch)" % (wt + delivered, wt, delivered))
if wt + delivered == 0 and wtb and not inside:
    print("worktree gap: no CLAUDE.md under %s loaded in %d sessions" % (wtb, len(mains)))
PY
  return 0
}

# ── --audit: prove a CLAUDE.md compression lost no rule ──────────────────────
ct::repo_dir() { # <repo name or .> -> directory
  local r="$1" d
  if [[ "$r" == "." ]]; then printf '%s' "$WS_ROOT"; return 0; fi
  d="$(wsp_repo_localdir "$r" 2>/dev/null || true)"
  [[ -n "$d" ]] || d="$WS_ROOT/$r"
  [[ -d "$d" ]] || govern::die "trim: no repo '$r' (a sub-repo name, or . for the root)"
  printf '%s' "$d"
  return 0
}

# The same repo inside another tree of this workspace (a worktree): its path below the workspace
# root, taken below <tree>. It must be a checkout of its own, or git would answer from the one above.
ct::repo_in_tree() { # <repo name or .> <tree root> -> directory
  local r="$1" tree="$2" d
  [[ -d "$tree" ]] || govern::die "trim: no directory '$tree'"
  tree="$(cd "$tree" && pwd)"
  if [[ "$r" == "." ]]; then
    d="$tree"
  else
    d="$(wsp_repo_localdir "$r" 2>/dev/null || true)"
    case "$d" in
      "$WS_ROOT"/*) d="$tree/${d#"$WS_ROOT"/}" ;;
      *) d="$tree/$r" ;;
    esac
  fi
  [[ -e "$d/.git" ]] || govern::die "trim: no checkout of '$r' at $d (--dir takes the root of the tree, not the repo inside it)"
  printf '%s' "$d"
  return 0
}

ct::audit() { # <repo> <base ref or ""> <allow file or ""> <tree root or "">
  local repo="$1" base="${2:-origin/main}" allow="${3:-}" tree="${4:-}" dir
  command -v python3 >/dev/null 2>&1 || govern::die "trim: --audit needs python3"
  if [[ -n "$tree" ]]; then dir="$(ct::repo_in_tree "$repo" "$tree")"; else dir="$(ct::repo_dir "$repo")"; fi
  [[ -z "$allow" || -f "$allow" ]] || govern::die "trim: no allow file $allow"
  git -C "$dir" rev-parse --verify -q "$base^{commit}" >/dev/null 2>&1 || govern::die "trim: $repo has no ref '$base'"
  local old="$CT_WORK/audit-old.md" files="$CT_WORK/audit-files.txt" rc=0
  git -C "$dir" show "$base:CLAUDE.md" > "$old" 2>/dev/null || govern::die "trim: $base has no CLAUDE.md in $repo"
  # An audit of an untouched tree passes whatever the real change dropped.
  if git -C "$dir" diff --quiet "$base" -- ':(glob)**/CLAUDE.md' ':(glob)**/CLAUDE-APPENDIX.md'; then
    govern::die "trim: nothing changed: is this the right folder? No CLAUDE.md or appendix in $dir differs from $base"
  fi
  git -C "$dir" ls-files | { grep -E '(^|/)(CLAUDE|CLAUDE-APPENDIX)\.md$' || true; } > "$files"
  python3 -I - "$repo" "$dir" "$old" "$files" "$allow" <<'PY' || rc=$?
import sys, os, re, difflib
repo, d, oldp, filesp, allowp = sys.argv[1:6]
old = open(oldp, encoding="utf-8", errors="replace").read()
rels = [l.strip() for l in open(filesp) if l.strip()]
parts = []
for r in rels:
    try:
        parts.append(open(os.path.join(d, r), encoding="utf-8", errors="replace").read())
    except OSError:
        pass
corpus = "\n".join(parts)
corpus_lines = sorted({l.strip() for l in corpus.split("\n") if l.strip()})
allow = []
if allowp:
    for l in open(allowp, encoding="utf-8", errors="replace"):
        l = l.rstrip("\n")
        if l.strip() and not l.lstrip().startswith("#"):
            allow.append(l.strip())
# Whitespace is normalised on both sides, so an excerpt copied from this script's own output (which
# joins a paragraph's lines) matches the paragraph it came from.
def norm(s):
    return " ".join(s.split())
allow = [norm(a) for a in allow]
# Blank lines and headings separate paragraphs. A `#` line inside a code fence is code, not a
# heading. Text with no letter or digit (a rule line, a lone fence) states nothing.
def paragraphs(text):
    out, cur, fence = [], [], None
    for l in text.split("\n") + [""]:
        m = re.match(r"^\s*(```(?=[^`]*$)|~~~)", l)
        heading = fence is None and re.match(r"^ {0,3}#{1,6}(\s|$)", l)
        if m and fence is None:
            fence = m.group(1)
        elif m and m.group(1) == fence:
            fence = None
        if heading or not l.strip():
            p = "\n".join(cur).strip()
            if any(c.isalnum() for c in p):
                out.append(p)
            cur = []
        else:
            cur.append(l)
    return out
paras = paragraphs(old)
# Short text is found almost anywhere as a substring ("never push" sits inside "never push to
# main"), so it counts only as a whole line, bullet or paragraph.
SHORT = 80
units = set()
def unit(s):
    s = norm(s)
    units.add(s)
    units.add(re.sub(r"^([-*+]|[0-9]+\\?[.)]) ", "", s))
for part in parts:
    for p in paragraphs(part):
        unit(p)
        item = []
        for l in p.split("\n"):
            unit(l)
            if re.match(r"^([-*+]|[0-9]+\\?[.)])\s", l) and item:
                unit(" ".join(item))
                item = []
            item.append(l)
        unit(" ".join(item))
def present(s):
    return norm(s) in units if len(s.strip()) < SHORT else s in corpus
v = lv = nv = nvchars = 0
fail = False
def worddiff(a, b):
    out = []
    for tok in difflib.ndiff(a.split(), b.split()):
        if tok.startswith("- "): out.append("[-%s-]" % tok[2:])
        elif tok.startswith("+ "): out.append("{+%s+}" % tok[2:])
        elif tok.startswith("  "): out.append(tok[2:])
    return " ".join(out)
for p in paras:
    if present(p):
        v += 1
        continue
    lines = [l.rstrip() for l in p.split("\n") if any(c.isalnum() for c in l)]
    missing = [l for l in lines if not present(l)]
    if not missing:
        lv += 1
        continue
    nv += 1
    nvchars += len(p)
    pn = norm(p)
    ok = any(a in pn for a in allow)
    print("NOT verbatim%s: %s" % (" (allowed)" if ok else "", pn[:150]))
    for l in missing:
        m = difflib.get_close_matches(l.strip(), corpus_lines, n=1, cutoff=0.5)
        if m:
            print("  line: %s" % l.strip()[:150])
            print("    diff: %s" % worddiff(l.strip(), m[0]))
        else:
            print("  line: %s" % l.strip()[:150])
            print("    GONE")
    if not ok:
        fail = True
# Each root paragraph that ends "Long form: <path> (<title>)" is a summary: every backticked
# identifier in it must still appear in the file it points at.
misses = 0
rootmd = os.path.join(d, "CLAUDE.md")
if os.path.isfile(rootmd):
    cur = open(rootmd, encoding="utf-8", errors="replace").read()
    for p in re.split(r"\n[ \t]*\n", cur):
        p = p.strip()
        m = re.search(r"Long form:\s*`?([^\s`()]+)`?\s*\(([^)]*)\)\s*$", p)
        if not m:
            continue
        target = m.group(1)
        body = p[:m.start()]
        try:
            text = open(os.path.join(d, target), encoding="utf-8", errors="replace").read()
        except OSError:
            text = ""
        seen = set()
        for ident in re.findall(r"`([^`\n]+)`", body):
            ident = ident.strip()
            if not ident or ident in seen or ident == target:
                continue
            seen.add(ident)
            if ident not in text:
                print("SUMMARY-MISS %s -> %s" % (ident, target))
                misses += 1
if misses:
    fail = True
print("%s: %d files, %d paragraphs, %d verbatim, %d line-verbatim, %d NOT verbatim (%d chars)" % (repo, len(rels), len(paras), v, lv, nv, nvchars))
sys.exit(1 if fail else 0)
PY
  return "$rc"
}

# ── --preflight: what would a new CLAUDE.md at <path> trip? ──────────────────
ct::preflight() { # <path>
  local want="$1" abs rel repo="" d best="" bestlen=0
  command -v python3 >/dev/null 2>&1 || govern::die "trim: --preflight needs python3"
  case "$want" in /*) abs="$want" ;; *) abs="$WS_ROOT/${want#./}" ;; esac
  while IFS= read -r d; do
    case "$abs" in "$d"/*) if [[ ${#d} -gt $bestlen ]]; then best="$d"; bestlen=${#d}; fi ;; esac
  done < <(ct::roots)
  [[ -n "$best" ]] || govern::die "trim: '$want' is not under the workspace or one of its repos"
  rel="${abs#"$best"/}"
  python3 -I - "$best" "$rel" "$WS_ROOT" <<'PY'
import sys, os, re, glob, fnmatch
repo, rel, ws = sys.argv[1:4]
out = []
def gh_re(g):
    # GitHub workflow glob: * and ? stay inside a path segment, ** crosses them.
    i, r = 0, ""
    while i < len(g):
        c = g[i]
        if g[i:i+3] == "**/":
            r += "(?:.*/)?"; i += 3; continue
        if g[i:i+2] == "**":
            r += ".*"; i += 2; continue
        if c == "*": r += "[^/]*"
        elif c == "?": r += "[^/]"
        else: r += re.escape(c)
        i += 1
    return re.compile("^" + r + "$")
def unq(x):
    x = x.strip()
    if len(x) >= 2 and x[0] == x[-1] and x[0] in "'\"":
        x = x[1:-1]
    return x
# workflows
for wf in sorted(glob.glob(os.path.join(repo, ".github", "workflows", "*.y*ml"))):
    try:
        lines = open(wf, encoding="utf-8", errors="replace").read().split("\n")
    except OSError:
        continue
    keys = {}   # (kind) -> list of globs
    cur = None; cur_indent = -1
    for ln in lines:
        s = ln.split("#", 1)[0].rstrip()
        m = re.match(r"^(\s*)(paths|paths-ignore):\s*(.*)$", s)
        if m:
            cur = m.group(2); cur_indent = len(m.group(1))
            keys.setdefault(cur, [])
            inl = m.group(3).strip()
            if inl.startswith("["):
                keys[cur] += [unq(x) for x in inl.strip("[]").split(",") if x.strip()]
                cur = None
            continue
        if cur:
            mi = re.match(r"^\s*-\s*(.+)$", s)
            if mi and (len(s) - len(s.lstrip())) >= cur_indent:
                keys[cur].append(unq(mi.group(1)))
            elif s.strip():
                cur = None
    inc = [g for g in keys.get("paths", []) if not g.startswith("!")]
    neg = [g[1:] for g in keys.get("paths", []) if g.startswith("!")]
    ign = keys.get("paths-ignore", [])
    hit = [g for g in inc if gh_re(g).match(rel)]
    if "paths" in keys and not hit:
        continue
    if "paths" not in keys and "paths-ignore" not in keys:
        continue
    excl = any(gh_re(g).match(rel) for g in neg + ign)
    if "paths" in keys:
        out.append("workflow %s: paths filter %s matches %s; md exclusion: %s" % (os.path.relpath(wf, ws), ", ".join(hit), rel, "yes" if excl else "none"))
    elif not excl:
        out.append("workflow %s: paths-ignore does not exclude %s (the workflow runs on it)" % (os.path.relpath(wf, ws), rel))
# go:embed
for root, dirs, fns in os.walk(repo):
    dirs[:] = [x for x in dirs if x not in (".git", "node_modules", "vendor")]
    for fn in fns:
        if not fn.endswith(".go"):
            continue
        fp = os.path.join(root, fn)
        try:
            src = open(fp, encoding="utf-8", errors="replace").read().split("\n")
        except OSError:
            continue
        for n, ln in enumerate(src, 1):
            m = re.match(r"^\s*//go:embed\s+(.+)$", ln)
            if not m:
                continue
            gdir = os.path.relpath(root, repo)
            sub = os.path.relpath(os.path.join(repo, rel), root)
            if sub.startswith(".."):
                continue
            for pat in re.findall(r'"[^"]*"|`[^`]*`|\S+', m.group(1)):
                pat = pat.strip("\"`")
                allp = pat.startswith("all:")
                pat = pat[4:] if allp else pat
                hit = fnmatch.fnmatchcase(sub, pat)
                if not hit:
                    p = pat.rstrip("/")
                    # A directory pattern embeds its files, skipping names that start with . or _ unless all:.
                    hit = sub.startswith(p + "/") and (allp or not any(seg[:1] in "._" for seg in sub[len(p) + 1:].split("/")))
                if hit:
                    out.append("go:embed %s:%d pattern '%s' could match %s" % (os.path.relpath(fp, ws), n, pat, rel))
# Next.js
nxt = [f for f in glob.glob(os.path.join(repo, "next.config.*"))]
if nxt and re.match(r"^(src/)?(app|pages)/", rel):
    for f in nxt:
        txt = open(f, encoding="utf-8", errors="replace").read()
        found = [k for k in ("pageExtensions", "@next/mdx", "withMDX", "mdx") if k in txt]
        if found:
            out.append("next %s: %s configured; a .md file under %s can become a route" % (os.path.relpath(f, ws), ", ".join(found), rel.split("/")[0] + "/"))
# change-detection scripts
seen = set()
for sd in (os.path.join(ws, "scripts"), os.path.join(repo, "scripts")):
    for root, dirs, fns in os.walk(sd):
        dirs[:] = [x for x in dirs if x not in (".git", "node_modules", "vendor", "test", "tests")]
        for fn in fns:
            fp = os.path.join(root, fn)
            if fp in seen:
                continue
            seen.add(fp)
            try:
                lines = open(fp, encoding="utf-8", errors="replace").read().split("\n")
            except OSError:
                continue
            for n, ln in enumerate(lines, 1):
                if ln.lstrip().startswith("#"):
                    continue
                if (re.search(r"git\s+diff\b.*--name-only", ln) or re.search(r"git\s+log\b.*--not\b", ln)) and re.search(r"\s--\s+\S", ln) and "(exclude)*.md" not in ln:
                    out.append("script %s:%d change-detection with a pathspec and no ':(exclude)*.md'" % (os.path.relpath(fp, ws), n))
print("\n".join(out) if out else "clear")
PY
  return 0
}

# ── argument parsing ────────────────────────────────────────────────────────
CT_MODE="run"; CT_DRY=0; CT_ARG=""; CT_FILEARG=""; CT_DAYS=7; CT_BASE=""; CT_ALLOW=""; CT_TREE=""
CT_TARGET="$CT_CLAUDE"; CT_TLABEL="CLAUDE.md"; CT_TKIND="claude"; CT_PKG_DIR="$WS_ROOT"
CT_USAGE="usage: claudemd-trim.sh [--dry-run] [--file <path>] | --apply <hash> | --still-true <hash> | --targets | --sections [file] | --loaded [--days N] | --audit <repo> [--dir <path>] [--base <ref>] [--allow <file>] | --preflight <path>"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run|--dry) CT_DRY=1 ;;
    --apply)      CT_MODE="apply";      CT_ARG="${2:-}"; [[ -n "$CT_ARG" ]] || govern::die "usage: claudemd-trim.sh --apply <hash>"; shift ;;
    --still-true) CT_MODE="still-true"; CT_ARG="${2:-}"; [[ -n "$CT_ARG" ]] || govern::die "usage: claudemd-trim.sh --still-true <hash>"; shift ;;
    --targets)    CT_MODE="targets" ;;
    --sections)   CT_MODE="sections"
                  if [[ -n "${2:-}" && "${2:-}" != --* ]]; then CT_FILEARG="$2"; shift; fi ;;
    --file)       CT_FILEARG="${2:-}"; [[ -n "$CT_FILEARG" ]] || govern::die "usage: claudemd-trim.sh --file <path>"; shift ;;
    --loaded)     CT_MODE="loaded" ;;
    --days)       CT_DAYS="${2:-}"; [[ "$CT_DAYS" =~ ^[0-9]+$ ]] || govern::die "usage: claudemd-trim.sh --loaded [--days N]"; shift ;;
    --audit)      CT_MODE="audit"; CT_ARG="${2:-}"; [[ -n "$CT_ARG" ]] || govern::die "usage: claudemd-trim.sh --audit <repo> [--base <ref>] [--allow <file>]"; shift ;;
    --dir)        CT_TREE="${2:-}"; [[ -n "$CT_TREE" ]] || govern::die "usage: claudemd-trim.sh --audit <repo> --dir <path>"; shift ;;
    --base)       CT_BASE="${2:-}"; [[ -n "$CT_BASE" ]] || govern::die "usage: claudemd-trim.sh --audit <repo> --base <ref>"; shift ;;
    --allow)      CT_ALLOW="${2:-}"; [[ -n "$CT_ALLOW" ]] || govern::die "usage: claudemd-trim.sh --audit <repo> --allow <file>"; shift ;;
    --preflight)  CT_MODE="preflight"; CT_ARG="${2:-}"; [[ -n "$CT_ARG" ]] || govern::die "usage: claudemd-trim.sh --preflight <path>"; shift ;;
    *) govern::die "$CT_USAGE" ;;
  esac
  shift
done

# ── read-only views ─────────────────────────────────────────────────────────
if [[ "$CT_MODE" == "targets" ]]; then
  printf '%8s %8s %-5s %-10s %s\n' chars budget state load file
  while IFS=$'\t' read -r abs disp cls kind _pkg budget hint; do
    if [[ "$kind" == "pack" ]]; then
      sz="$(printf '%s' "$(ct::pack_text "${abs#pack:}" "${disp#hook:}")" | ct::nchars)"
      where="-"
    else
      sz="$(ct::nchars < "$abs")"; where="$abs"
    fi
    if [[ "$hint" == "report-only" ]]; then st="report-only"
    elif [[ "$sz" -le "$budget" ]]; then st="under"; else st="over"; fi
    printf '%8d %8s %-5s %-10s %s  %s\n' "$sz" "$budget" "$st" "$cls" "$disp" "$where"
  done < <(ct::targets)
  exit 0
fi
case "$CT_MODE" in
  loaded)    ct::loaded "$CT_DAYS"; exit 0 ;;
  audit)     rc=0; ct::audit "$CT_ARG" "$CT_BASE" "$CT_ALLOW" "$CT_TREE" || rc=$?; exit "$rc" ;;
  preflight) ct::preflight "$CT_ARG"; exit 0 ;;
esac
if [[ -n "$CT_FILEARG" ]]; then ct::select_target "$CT_FILEARG"; fi
if [[ "$CT_MODE" == "sections" ]]; then
  [[ -f "$CT_TARGET" ]] || govern::die "trim: no $CT_TARGET"
  ct::sections "$CT_TARGET"
  exit 0
fi
if [[ "$CT_TARGET" != "$CT_CLAUDE" && ( "$CT_MODE" == "apply" || "$CT_MODE" == "still-true" ) ]]; then
  govern::die "trim: --$CT_MODE only edits the root CLAUDE.md; $CT_TLABEL is detect-and-report only"
fi

if [[ ! -f "$CT_TARGET" ]]; then
  govern::log "trim: no $CT_TARGET, nothing to trim"
  exit 0
fi

# ── operator commands ───────────────────────────────────────────────────────
if [[ "$CT_MODE" == "apply" ]]; then
  ct::load "$CT_CLAUDE"
  ct::find_block "$CT_ARG"
  [[ -f "$CT_APPENDIX" ]] || govern::die "trim: CLAUDE-APPENDIX.md is absent, nowhere to move the block to (create it, then re-run)"
  i="$CT_FOUND"
  ct::append_block "operator apply" \
    "moved from CLAUDE.md by claudemd-trim.sh --apply on $CT_UTC_TS (operator decision, hash ${CT_HASH[$i]:0:12})" \
    "${CT_FILE[$i]}"
  ct::remove_ranges "$CT_CLAUDE" "${CT_START[$i]}-${CT_END[$i]}"
  govern::log "trim: moved block ${CT_HASH[$i]:0:12} (${CT_BYTES[$i]} bytes, ${CT_KIND[$i]}, line ${CT_START[$i]}) to CLAUDE-APPENDIX.md"
  exit 0
fi

if [[ "$CT_MODE" == "still-true" ]]; then
  ct::load "$CT_CLAUDE"
  ct::find_block "$CT_ARG"
  ct_hash="${CT_HASH[$CT_FOUND]}"
  mkdir -p "$GOVERNOR_DIR"
  ct_base='{}'
  if [[ -f "$CT_VERDICTS" ]]; then
    if jq -e 'type == "object"' "$CT_VERDICTS" >/dev/null 2>&1; then
      ct_base="$(cat "$CT_VERDICTS")"
    else
      mv "$CT_VERDICTS" "$CT_VERDICTS.corrupt.$(date -u +%s)"
      govern::log "trim: $CT_VERDICTS was unreadable; set it aside as *.corrupt.* and starting fresh (an unreadable verdict always reads as NOT stamped)"
    fi
  fi
  printf '%s' "$ct_base" | jq --arg h "$ct_hash" --arg ts "$CT_UTC_TS" \
    '. + {($h): {verdict: "still-true", ts: $ts}}' > "$CT_VERDICTS.tmp"
  mv "$CT_VERDICTS.tmp" "$CT_VERDICTS"
  govern::log "trim: recorded still-true verdict for ${ct_hash:0:12}; this block is no longer proposed until its text changes"
  exit 0
fi

# ── detect, classify, report: this path NEVER edits CLAUDE.md ───────────────
ct::load "$CT_TARGET"
ct_size="$(wc -c < "$CT_TARGET" | tr -d '[:space:]')"
ct_root=0; [[ "$CT_TARGET" == "$CT_CLAUDE" ]] && ct_root=1

if [[ "$ct_size" -le "$CT_BUDGET" ]]; then
  if [[ "$CT_DRY" -eq 0 && "$ct_root" -eq 1 && -f "$CT_PROPOSALS" ]]; then
    rm -f "$CT_PROPOSALS"
    govern::log "trim: removed stale $CT_PROPOSALS (file is under budget)"
  fi
  govern::log "trim: $CT_TLABEL $ct_size/$CT_BUDGET chars, under budget"
  exit 0
fi

# Candidate rows: "<classrank>\t<bytes>\t<hash>\t<class>\t<kind>\t<startline>\t<evidence>\t<snippet>".
# classrank 0 = mechanical (dead-citation, duplicate), 1 = jit-candidate; sorted rank ascending then
# bytes descending, so the mechanically-evidenced blocks always read first.
ct_cand="$CT_WORK/candidates.tsv"
: > "$ct_cand"
ct_stamped=0; ct_guarded=0; ct_judgment=0
ct_seen=" "
i=0
while [[ "$i" -lt "$CT_N" ]]; do
  h="${CT_HASH[$i]}"
  case "$ct_seen" in
    *" $h "*) isdup=1 ;;
    *) isdup=0 ;;
  esac
  ct_seen="$ct_seen$h "

  if [[ "$i" -eq 0 || "${CT_KIND[$i]}" == "heading" ]]; then i=$((i+1)); continue; fi
  if ct::load_bearing "$i"; then
    ct_guarded=$((ct_guarded+1)); i=$((i+1)); continue
  fi
  if ct::verdict_live "$h"; then
    ct_stamped=$((ct_stamped+1)); i=$((i+1)); continue
  fi

  ct_class=""; ct_rank=1; ct_ev=""
  if [[ "$isdup" -eq 1 ]]; then
    ct_class="duplicate"; ct_rank=0
    ct_ev="exact duplicate of an earlier block; the first copy stays in place"
  else
    ct::evaluate "${CT_FILE[$i]}"
    if [[ $((CT_EV_DEAD + CT_EV_LIVE + CT_EV_UNPROVEN)) -eq 0 ]]; then
      ct_judgment=$((ct_judgment+1)); i=$((i+1)); continue           # no citations: judgment
    elif [[ "$CT_EV_LIVE" -gt 0 && "$CT_TKIND" == "appendix" ]]; then
      ct_judgment=$((ct_judgment+1)); i=$((i+1)); continue           # appendix: never re-sent, no jit class
    elif [[ "$CT_EV_LIVE" -gt 0 ]]; then
      ct_class="jit-candidate"; ct_rank=1
      ct_ev="cites $CT_EV_LIVELIST, still present: a mechanically detectable trigger, so this rule can be loaded just in time instead of every turn"
    elif [[ "$CT_EV_UNPROVEN" -gt 0 ]]; then
      ct_judgment=$((ct_judgment+1)); i=$((i+1)); continue           # uncheckable citation: judgment
    else
      ct_class="dead-citation"; ct_rank=0
      ct_ev="every citation is dead: $CT_EV_DEADLIST (absent from the workspace root, every sub-repo, and every templates/ tree)"
    fi
  fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$ct_rank" "${CT_BYTES[$i]}" "$h" "$ct_class" "${CT_KIND[$i]}" "${CT_START[$i]}" \
    "$(printf '%s' "$ct_ev" | tr '\t' ' ')" "$(ct::first_line "${CT_FILE[$i]}")" >> "$ct_cand"
  i=$((i+1))
done
sort -t "$(printf '\t')" -k1,1n -k2,2nr -o "$ct_cand" "$ct_cand"
ct_nprops="$(grep -c . "$ct_cand" 2>/dev/null || true)"
ct_nprops="${ct_nprops:-0}"

if [[ "$ct_guarded" -gt 0 ]]; then
  govern::log "trim: load-bearing guard protected $ct_guarded block(s) from being proposed (heading matches anti-pattern/load-bearing/hard rule, or the block says load-bearing)"
fi

if [[ "$ct_root" -eq 0 ]]; then
  while IFS=$'\t' read -r _rank bytes h class kind start ev _snip; do
    printf '%s [%s] (%s bytes, %s, line %s): %s\n' "${h:0:12}" "$class" "$bytes" "$kind" "$start" "$ev"
  done < "$ct_cand"
  govern::log "trim: $CT_TLABEL $ct_size/$CT_BUDGET chars, $ct_nprops compression candidate(s); detect-and-report only, nothing was written"
  if [[ "$ct_nprops" -gt 0 ]]; then exit 3; fi
  exit 0
fi

if [[ "$CT_DRY" -eq 1 ]]; then
  while IFS=$'\t' read -r rank bytes h class kind start ev snip; do
    govern::log "trim: would propose ${h:0:12} [$class] ($bytes bytes, $kind, line $start): $ev"
  done < "$ct_cand"
  govern::log "trim: CLAUDE.md $ct_size/$CT_BUDGET chars, would write $ct_nprops compression candidate(s) to $CT_PROPOSALS"
  exit 0
fi

if [[ "$ct_nprops" -eq 0 ]]; then
  if [[ -f "$CT_PROPOSALS" ]]; then rm -f "$CT_PROPOSALS"; fi
  govern::log "trim: CLAUDE.md $ct_size/$CT_BUDGET chars, over budget with no compression candidate(s): every remaining block is a heading, load-bearing, stamped still-true, or judgment. This one has to be cut by hand."
  exit 0
fi

mkdir -p "$GOVERNOR_DIR"
{
  printf '# CLAUDE.md compression candidates\n\n'
  printf 'Generated by claudemd-trim.sh on %s. CLAUDE.md is %s chars against a %s char budget.\n' "$CT_UTC_TS" "$ct_size" "$CT_BUDGET"
  printf 'NOTHING here was changed automatically, and nothing automatic ever edits CLAUDE.md.\n'
  printf 'Run `/shiploop:compress` to work through these, or act on one directly:\n\n'
  printf '    bash scripts/lib/hub-resolve.sh --run govern/claudemd-trim.sh --apply <hash>       move it to CLAUDE-APPENDIX.md\n'
  printf '    bash scripts/lib/hub-resolve.sh --run govern/claudemd-trim.sh --still-true <hash>  keep it; not re-proposed until its text changes\n\n'
  printf 'Classes: dead-citation (every citation is gone), duplicate (an earlier copy exists),\n'
  printf 'jit-candidate (cites a live path, so it can load just in time). A judgment block, one with\n'
  printf 'no mechanically detectable trigger, is never proposed and never appears below.\n'
  printf 'This file is regenerated on every run; do not edit it by hand.\n'
  if [[ "$ct_stamped" -gt 0 ]]; then
    printf '(%s block(s) stamped still-true were skipped.)\n' "$ct_stamped"
  fi
  if [[ "$ct_guarded" -gt 0 ]]; then
    printf '(%s block(s) protected by the load-bearing guard were skipped.)\n' "$ct_guarded"
  fi
  if [[ "$ct_judgment" -gt 0 ]]; then
    printf '(%s judgment block(s) were skipped: no mechanically detectable trigger.)\n' "$ct_judgment"
  fi
  printf '\n## Candidates (mechanical first, then largest first)\n'
  while IFS=$'\t' read -r _rank bytes h class kind start ev snip; do
    printf -- '\n- `%s`\n  Class: %s\n  %s bytes, %s, line %s: %s\n  > %s\n' "$h" "$class" "$bytes" "$kind" "$start" "$ev" "$snip"
  done < "$ct_cand"
} > "$CT_PROPOSALS"

if [[ "${GOVERN_CLAUDEMD_SUGGEST:-1}" != "0" ]]; then
  govern::log "trim: CLAUDE.md $ct_size/$CT_BUDGET chars, $ct_nprops compression candidate(s) - run /shiploop:compress"
fi
govern::log "trim: candidates written to $CT_PROPOSALS; CLAUDE.md was not modified"
exit 3
