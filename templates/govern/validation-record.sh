#!/usr/bin/env bash
# Standalone validation-evidence sink writer (generalized). Split out of the former context-budgets script:
# "Budgets are a property of the FILES, not of the run." Generalized: recording a validated
# ticket's evidence is a property of the WORKSPACE, not of a governor resolve. This block used to be
# INLINED in govern-bookkeep.sh (since split; the resolve path now lives in land-resolution.sh),
# reachable only from the governor resolve path: a plain interactive session that live-tests a
# ticket by hand recorded nothing durable. Extracted here so land-resolution.sh (the governor
# resolve path) and /validated (an interactive session) are two callers of ONE writer instead of one
# caller owning the only door.
#
# Usage:
#   validation-record.sh --ticket <N> --title <str> (--evidence <str> | --evidence-file <path>) \
#     --source <label> --gating <machine|self> [--pr <repo#num> ...] [--evidence-root <dir>] \
#     [--print-path-only]
#
#   --ticket           the ticket number N (digits only)
#   --title            the ticket title, used for the heading AND the slug
#   --evidence         the empirical PASS/FAIL evidence text (ids, output, verdict, never a
#                       code-reading verdict); mutually exclusive with --evidence-file
#   --evidence-file    read the evidence text from a file instead of an argv string
#   --pr               a "repo#number" pair naming a PR this validation rode in on; repeatable
#   --gating           REQUIRED. `machine` when a structured report gated this record on a real live
#                       test (the resolve path checks validation.ranLiveTest), `self` when a session
#                       attested to its own evidence with nothing mechanical checking it. Recorded in
#                       the file so a later reader can weigh the record instead of trusting all of
#                       them equally.
#   --source           REQUIRED. who is calling this, e.g. "governor resolve (run 2026-09-09T...)" or
#                       "interactive session": names the CALLER in the file's provenance line
#                       instead of always claiming "the governor"
#   --evidence-root    directory that relative paths cited in the evidence resolve against (default:
#                       the caller's cwd). The resolve path passes the ticket's worktree.
#   --print-path-only  compute and print the target path without writing anything (dry preview)
#   --sha              a "<repo>=<sha>" pair: the commit each sub-repo stood at when the live test
#                       passed; repeatable. Refused unless it has that shape.
#   --env              where the live test ran, e.g. prod, staging, local
#   --paths            the paths the live test covered, space-separated in one argument; repeatable
#   --proved           one line: what the live test established
#
# STRUCTURED FIELDS: when any of --sha/--env/--paths/--proved is given, the record opens with a
# fenced block, one `key: value` per line (date, env, proved, one `sha:` per repo, one `paths:`
# line), so `validation-find.sh` can mark the record current or stale against HEAD later without
# a YAML parser, and a grep finds it. `date` is always the write date. Existing records are never
# rewritten, so one written before these flags has no block and reads as `unstructured`.
#
# Resolves the meta root the same way land-resolution.sh does (govern::meta_root) and writes
# <meta-root>/.claude/shiploop/validation/ticket-<N>-<slug>.md. The slug rule is an EXACT match to
# land-resolution.sh's pre-existing promotion: lowercase, non-alphanumerics -> '-', collapse +
# trim, cut to 60 chars, fall back to "validation" when that leaves nothing, so a ticket promoted by
# either caller lands at the identical path.
#
# NEVER clobbers an existing file (a hand-authored summary is richer than anything generated here):
# when the target already exists, this is a silent success: log that it was kept, print the
# repo-relative path, exit 0. On a fresh write, prints that same repo-relative path. Either way,
# stdout carries ONLY the path (nothing else), so a caller can capture it directly.
#
# EVIDENCE FILES: every path-shaped token in the evidence text (contains a `/`) that resolves to an
# existing file or directory its git repo does not track (untracked or gitignored, or not in a repo
# at all) is copied into <meta-root>/.claude/shiploop/validation/ticket-<N>-<slug>/ with its layout
# preserved, and the record gains an `## Attachments` section mapping each cited path to the durable
# copy. A worktree and `logs/investigations/` are both disposable, so a cited path there is gone
# once the worktree is. A cited `logs/investigations/` path that does not exist, or a copy that
# would push the attachments past GOVERN_VALIDATION_ATTACH_MAX_MB (default 20), is listed as
# `NOT PRESERVED` (the latter with a loud stderr line). This never refuses: on the resolve path a
# refusal is swallowed and would lose the whole record. Tracked paths are left alone.
#
# Kill switch: GOVERN_VALIDATION_RECORD=0 makes this a silent no-op (exit 0, nothing printed, nothing
# written, nothing logged) for a workspace that wants the old governor-only behavior back.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$DIR/lib/common.sh"

if [[ "${GOVERN_VALIDATION_RECORD:-1}" == "0" ]]; then
  exit 0
fi

vr_ticket="" vr_title="" vr_evidence="" vr_evidence_file="" vr_source="" vr_gating="" vr_print_only=0
vr_evidence_root=
vr_env="" vr_proved="" vr_paths=""
declare -a vr_prs=() vr_shas=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --ticket)          vr_ticket="${2:?--ticket requires a value}"; shift 2 ;;
    --title)           vr_title="${2:?--title requires a value}"; shift 2 ;;
    --evidence)        vr_evidence="${2:?--evidence requires a value}"; shift 2 ;;
    --evidence-file)   vr_evidence_file="${2:?--evidence-file requires a value}"; shift 2 ;;
    --pr)              vr_prs+=("${2:?--pr requires a value}"); shift 2 ;;
    --source)          vr_source="${2:?--source requires a value}"; shift 2 ;;
    --gating)          vr_gating="${2:?--gating requires a value}"; shift 2 ;;
    --evidence-root)   vr_evidence_root="${2:?--evidence-root requires a value}"; shift 2 ;;
    --print-path-only) vr_print_only=1; shift ;;
    --sha)             vr_shas+=("${2:---sha requires a value}"); shift 2 ;;
    --env)             vr_env="${2:---env requires a value}"; shift 2 ;;
    --paths)           vr_paths+="${2:---paths requires a value}"$'\n'; shift 2 ;;
    --proved)          vr_proved="${2:---proved requires a value}"; shift 2 ;;
    -h|--help) sed -n '2,68p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) govern::die "validation-record.sh: unknown argument: $1 (try --help)" ;;
  esac
done

[[ -n "$vr_ticket" ]] || govern::die "validation-record.sh: --ticket <N> is required"
[[ "$vr_ticket" =~ ^[0-9]+$ ]] || govern::die "validation-record.sh: --ticket must be a number, got '$vr_ticket'"
[[ -n "$vr_title" ]] || govern::die "validation-record.sh: --title <str> is required"
if [[ -n "$vr_evidence" && -n "$vr_evidence_file" ]]; then
  govern::die "validation-record.sh: pass --evidence OR --evidence-file, not both"
fi
if [[ -n "$vr_evidence_file" ]]; then
  [[ -f "$vr_evidence_file" ]] || govern::die "validation-record.sh: --evidence-file not found: $vr_evidence_file"
  vr_evidence="$(cat "$vr_evidence_file")"
fi
[[ -n "$vr_evidence" ]] || govern::die "validation-record.sh: --evidence (or --evidence-file, non-empty) is required: reading source is not evidence"
[[ -n "$vr_source" ]] || govern::die "validation-record.sh: --source <label> is required: an unattributed record cannot be weighed"
case "${vr_gating:-}" in
  machine|self) : ;;
  "") govern::die "validation-record.sh: --gating <machine|self> is required" ;;
  *)  govern::die "validation-record.sh: --gating must be 'machine' or 'self', got '$vr_gating'" ;;
esac
for vr_sha in ${vr_shas[@]+"${vr_shas[@]}"}; do
  [[ "$vr_sha" =~ ^[A-Za-z0-9_.-]+=[0-9a-fA-F]{4,64}$ ]] \
    || govern::die "validation-record.sh: --sha must be <repo>=<sha>, got '$vr_sha'"
done

# One `key: value` per line is the whole format, so a value that carries a newline would forge
# another key. Fold whitespace runs to one space; an empty result contributes no line.
vr_oneline() { tr -s '[:space:]' ' ' <<<"$1" | sed 's/^ //; s/ $//'; }
vr_env="$(vr_oneline "$vr_env")"
vr_proved="$(vr_oneline "$vr_proved")"
# Covered paths: whitespace-split, `./` and a trailing `/` stripped, deduplicated, first-seen order.
vr_paths="$(printf '%s' "$vr_paths" | tr -s '[:space:]' '\n' | sed -E 's#^\./##; s#/$##' | awk 'NF && !seen[$0]++' | paste -sd' ' -)"

vr_meta_root="$(govern::meta_root)"
vr_dir="$vr_meta_root/.claude/shiploop/validation"

# slugify the title: lowercase, non-alphanumerics -> '-', collapse + trim, cap to 60 chars. EXACT
# match to land-resolution.sh's pre-existing slug rule (do not drift the two apart).
vr_slug="$(printf '%s' "$vr_title" \
  | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed -E 's/^-+//; s/-+$//' | cut -c1-60)"
[[ -n "$vr_slug" ]] || vr_slug="validation"

vr_rel=".claude/shiploop/validation/ticket-$vr_ticket-$vr_slug.md"
vr_file="$vr_dir/ticket-$vr_ticket-$vr_slug.md"

if [[ -e "$vr_file" ]]; then
  govern::log "validation-record #$vr_ticket: $vr_rel already exists, keeping it (not overwriting a hand-authored record)"
  printf '%s\n' "$vr_rel"
  exit 0
fi

if [[ "$vr_print_only" -eq 1 ]]; then
  printf '%s\n' "$vr_rel"
  exit 0
fi

mkdir -p "$vr_dir"

# Copies the untracked evidence files the text cites into the sink and prints one Attachments line
# per cited path on stdout (everything else goes to stderr). Called after mkdir, never on a dry run.
# A name that looks like a credential is never copied: this sink is committed and pushed.
vr_secret_name() {
  case "$1" in
    .env|.env.*|*.pem|*.key|id_rsa*|id_ed25519*) return 0 ;;
  esac
  return 1
}

vr_harvest() {
  local root="${vr_evidence_root:-$PWD}" att_rel="$1" att_dir="$2" pabs ignored_note sec
  [[ -d "$root" ]] || return 0
  root="$(cd -P "$root" && pwd -P)"
  local cap_kb=$(( ${GOVERN_VALIDATION_ATTACH_MAX_MB:-20} * 1024 )) used_kb=0
  local tok abs rel dest kb d tracked
  while IFS= read -r tok; do
    [[ "$tok" == */* ]] || continue
    [[ "$tok" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]] && continue
    if [[ "$tok" == /* ]]; then abs="$tok"; else abs="$root/${tok#./}"; fi
    if [[ ! -e "$abs" ]]; then
      if [[ "$tok" =~ (^|/)logs/investigations/ ]]; then
        govern::log "validation-record #$vr_ticket: NOT PRESERVED $tok (missing at record time)"
        printf '%s\n' "- \`$tok\` -> NOT PRESERVED (missing at record time)"
      fi
      continue
    fi
    case "$abs" in "$vr_dir"/*) continue ;; esac
    if [[ -d "$abs" ]]; then d="$abs"; else d="$(dirname "$abs")"; fi
    tracked=0
    if git -C "$d" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      if [[ -d "$abs" ]]; then
        [[ -n "$(git -C "$d" ls-files -- . 2>/dev/null)" ]] && tracked=1
      else
        git -C "$d" ls-files --error-unmatch -- "$(basename "$abs")" >/dev/null 2>&1 && tracked=1
      fi
    fi
    [[ "$tracked" -eq 0 ]] || continue
    # Only a path whose PHYSICAL location (symlinks and `..` resolved) is inside the evidence root
    # is copied: an absolute or escaping citation must never pull an arbitrary file into a sink
    # that resolve commits and pushes.
    if [[ -L "$abs" ]]; then
      pabs=""
    elif [[ -d "$abs" ]]; then
      pabs="$(cd -P "$abs" && pwd -P)"
    else
      pabs="$(cd -P "$d" && pwd -P)/$(basename "$abs")"
    fi
    case "$pabs" in
      "$root"/*) rel="${pabs#"$root"/}" ;;
      *)
        govern::log "validation-record #$vr_ticket: NOT PRESERVED $tok (outside the evidence root)"
        printf '%s\n' "- \`$tok\` -> NOT PRESERVED (outside the evidence root)"
        continue ;;
    esac
    if vr_secret_name "$(basename "$abs")"; then
      govern::log "validation-record #$vr_ticket: NOT PRESERVED $tok (secret-shaped name)"
      printf '%s\n' "- \`$tok\` -> NOT PRESERVED (secret-shaped name)"
      continue
    fi
    dest="$att_dir/$rel"
    kb="$(du -sk "$abs" 2>/dev/null | cut -f1)"; kb="${kb:-0}"
    if [[ ! -e "$dest" ]]; then
      if (( used_kb + kb > cap_kb )); then
        govern::log "validation-record #$vr_ticket: NOT PRESERVED $tok (over the ${GOVERN_VALIDATION_ATTACH_MAX_MB:-20} MB attachment cap)"
        printf '%s\n' "- \`$tok\` -> NOT PRESERVED (over size cap)"
        continue
      fi
      mkdir -p "$(dirname "$dest")"
      cp -R "$abs" "$dest" 2>/dev/null || { printf '%s\n' "- \`$tok\` -> NOT PRESERVED (copy failed)"; continue; }
      used_kb=$(( used_kb + kb ))
      if [[ -d "$dest" ]]; then
        while IFS= read -r sec; do
          govern::log "validation-record #$vr_ticket: dropped $sec from the copy of $tok (secret-shaped name or symlink)"
          rm -rf "$sec"
        done < <(find "$dest" \( -type l -o -name '.env' -o -name '.env.*' -o -name '*.pem' -o -name '*.key' \
                   -o -name 'id_rsa*' -o -name 'id_ed25519*' \) -print)
      fi
    fi
    ignored_note=""
    if git -C "$vr_meta_root" check-ignore -q -- "$dest" 2>/dev/null; then
      ignored_note=" (copied; gitignored here, stage with git add -f)"
    fi
    printf '%s\n' "- \`$tok\` -> \`$att_rel/$rel\`$ignored_note"
  done < <(printf '%s' "$vr_evidence" | tr "\`\"'()[]<>,;" '\n' | tr -s '[:space:]' '\n' \
             | sed -E 's/[.:!?*]+$//' | awk 'NF && !seen[$0]++')
  return 0
}

vr_att_rel=".claude/shiploop/validation/ticket-$vr_ticket-$vr_slug"
vr_att_lines="$(vr_harvest "$vr_att_rel" "$vr_dir/ticket-$vr_ticket-$vr_slug")"

vr_pr_lines=""
for vr_pr in ${vr_prs[@]+"${vr_prs[@]}"}; do
  [[ -n "$vr_pr" ]] || continue
  vr_pr_lines+="- $vr_pr"$'\n'
done
[[ -n "$vr_pr_lines" ]] || vr_pr_lines="- (none recorded)"$'\n'

vr_src_label="$vr_source"
# How the claim was gated decides how much a later reader should trust it. `machine` means a
# structured report asserted a real live test and the writer could not be reached without it
# (the governor resolve path checks validation.ranLiveTest). `self` means a session attested to its
# own evidence with nothing mechanical checking it. Both are worth storing; conflating them is not,
# because a self-attested record produced by reading source looks identical to a measured one.
case "$vr_gating" in
  machine) vr_gate_label="machine-checked (a structured report asserted a real live test)" ;;
  self)    vr_gate_label="self-attested (a session recorded its own evidence, nothing mechanical checked it)" ;;
esac

# The structured block, empty when no structured flag was given. The fence tag is what
# validation-find.sh keys on; the date is the write date, since a committed file's mtime says
# nothing about when the test ran.
vr_fields=""
if [[ ${#vr_shas[@]} -gt 0 || -n "$vr_env" || -n "$vr_paths" || -n "$vr_proved" ]]; then
  vr_fields="date: $(date +%F)"$'\n'
  [[ -z "$vr_env" ]]    || vr_fields+="env: $vr_env"$'\n'
  [[ -z "$vr_proved" ]] || vr_fields+="proved: $vr_proved"$'\n'
  for vr_sha in "${vr_shas[@]}"; do vr_fields+="sha: $vr_sha"$'\n'; done
  [[ -z "$vr_paths" ]]  || vr_fields+="paths: $vr_paths"$'\n'
fi

{
  printf '# Ticket #%s - %s - VALIDATION RESULT\n\n' "$vr_ticket" "$vr_title"
  if [[ -n "$vr_fields" ]]; then
    printf '```validation\n%s```\n\n' "$vr_fields"
  fi
  printf '**Promoted by %s.**\n' "$vr_src_label"
  printf '**Gating: %s.**\n\n' "$vr_gate_label"
  printf 'This is the durable, git-tracked evidence summary for a validated\n' 
  printf 'ticket, the committed sink that founder-os context (`features.md` / `direction.md` /\n'
  printf '`product.md`) may cite as proof. When this ran through the governor, the raw artifacts\n'
  printf '(screenshots, ground-truth, `report.json`, `worker.jsonl`) live in the **gitignored**\n'
  printf 'machine-local investigations sink on the machine that ran the test; this file is the\n'
  printf 'durable record that survives that machine-local sink.\n\n'
  printf '## PR(s)\n%s\n' "$vr_pr_lines"
  printf '## Verdict / evidence\n\n%s\n\n' "$vr_evidence"
  if [[ -n "$vr_att_lines" ]]; then
    printf '## Attachments\n\nUntracked files the evidence cites, copied here so they outlive the worktree.\n\n%s\n\n' "$vr_att_lines"
  fi
  printf -- '---\n> Auto-generated by `validation-record.sh` so the committed\n'
  printf '> `.claude/shiploop/validation/` sink is never empty for a passing validation. A human may\n'
  printf '> expand this with the full PASS/FAIL table from the raw investigations sink; a pointer in\n'
  printf '> the ticket-history file (governor callers only) keeps the evidence path greppable after\n'
  printf '> the ticket block is deleted.\n'
} > "$vr_file"

govern::log "validation-record #$vr_ticket: wrote $vr_rel (source: $vr_src_label)"
printf '%s\n' "$vr_rel"
exit 0
