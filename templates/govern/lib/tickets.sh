#!/usr/bin/env bash
# tickets.sh: the one owner of the queue/tickets.md format. Source, don't execute. lib/common.sh
# sources it for every govern script; lib/facts.sh and the hooks source it directly. It sets no
# shell options and reads no workspace config (a file argument defaults to $TICKETS_FILE when the
# caller defined one), so a caller running without `set -e` sources it unchanged, and every
# function ends with an explicit return so a caller's `set -e` never trips on a test.
#
# THE FORMAT, read one way by every reader and by lint-tickets.sh:
#   * A ticket starts at a heading `## #N` at column 0 (`##`, whitespace, `#`, digits, then a
#     non-digit or the end of the line): `## #12 — Title`, `##  #12 - Title`, `## #12: Title` all
#     count. The ticket runs to the next ticket heading or the end of the file. Lines inside a ```
#     fence are content: a heading or field quoted there is evidence, never a second ticket.
#   * A field is a line opening with a bold label, with an optional list bullet and the colon inside
#     or outside the bold: `**Where:**`, `- **Where:**`, `**Where**:`. A label from the field
#     vocabulary below also counts written plain at column 0 (`Where:`), the shape file-ticket.sh's
#     usage line has always shown. A label may carry a parenthesised or dashed qualifier
#     (`**Proposed solution (v2):**`). The value is the rest of the label line plus every following
#     line up to the next field, a `---` rule, a `##`/`###` heading or the end of the ticket. Values
#     come back with trailing blank lines trimmed and one pair of surrounding backticks stripped.
#   * Dependencies are the `#K` refs on the `**Depends on:**` line; paths are the path tokens of
#     `**Files:**`, then `**Where:**`.
#
# The numbering helpers live here too: a number comes from max(highest heading, governor/.ticket-seq)
# + 1 under the bookkeep lock, and the seq file is the high-water mark that keeps a resolved number
# from coming back.

# The field vocabulary: labels that also count written plain or bulleted, and that end the value of
# the field above them in any of those shapes. Any other label ends a value only as a column-0 bold
# label (`**Fix:**`), so a bold label on a prose bullet inside a proposal stays part of the proposal.
GOVERN_TICKET_FIELD_LABELS='Severity|Where|Files|Depends on|Observed|Fix direction|Proposed solution|Done when|Pre-approvals|Ref|Externalize|PR|PRs|Fix-PR'

# Regex pieces, bracketed (`[*]`, never `\*`) so the same strings work in `[[ =~ ]]`, grep -E and
# awk (passed through ENVIRON, which applies no escape processing).
GOVERN_TICKET_HEADING_RE='^##[[:space:]]+#[0-9]+([^0-9]|$)'
_GOVERN_TICKET_QUAL_RE='([[:space:]]*([(]|—|–|-[[:space:]])[^*:]*)?'
_GOVERN_TICKET_GENERIC_RE='^[*][*][A-Za-z][^*]*([*][*]:|:[*][*])'

# "Depends on" -> "[Dd]epends on": the first letter matches either case.
govern::_ticket_label_ci() { # <label>
  local l="$1" c up lo
  c="${l:0:1}"
  up="$(printf '%s' "$c" | tr '[:lower:]' '[:upper:]')"
  lo="$(printf '%s' "$c" | tr '[:upper:]' '[:lower:]')"
  printf '[%s%s]%s' "$up" "$lo" "${l:1}"
  return 0
}

# The line regex for one label, or for the whole vocabulary with no argument: the bold shape (any
# indent, optional bullet) or the plain shape (column 0).
govern::ticket_label_re() { # [label] -> ERE
  local labels="${1:-$GOVERN_TICKET_FIELD_LABELS}" alt="" l
  local IFS='|'
  for l in $labels; do
    alt="${alt:+$alt|}$(govern::_ticket_label_ci "$l")"
  done
  printf '^[[:space:]]*([-*][[:space:]]+)?[*][*](%s)%s([*][*]:|:[*][*])|^(%s)%s:' \
    "$alt" "$_GOVERN_TICKET_QUAL_RE" "$alt" "$_GOVERN_TICKET_QUAL_RE"
  return 0
}

# The heading regex for one ticket number.
govern::ticket_heading_re() { # <N> -> ERE
  printf '^##[[:space:]]+#%s([^0-9]|$)' "$1"
  return 0
}

# The heading as file-ticket.sh and land-resolution.sh write it, for `git log -S`, which takes a
# literal: the trailing space keeps #12 from matching #120.
govern::ticket_heading_pickaxe() { # <N> -> literal
  printf '## #%s ' "$1"
  return 0
}

# ── the parser ────────────────────────────────────────────────────────────────────────────────────
# govern::tickets_scan [file|-]: one record per input line, tab-separated:
#   <ticket>  <kind>  <label>  <value>  <para>  <raw line>
# <ticket> is the number of the ticket the line belongs to ("" before the first heading). <kind>:
#   H  a ticket heading; <label> is its title (separator after the number stripped)
#   F  a field line; <label> is the canonical label, <value> the text after it
#   V  a continuation line of the field above; <label> is that field, <value> the line
#   B  any other line inside or outside a ticket
#   P  a `###` heading; <label> is its part letter (`### A.` -> A) or ""
#   S  any other `##`-or-deeper heading
#   R  a `---` rule
# <para> numbers the paragraphs of a field's value (F and V rows; blank otherwise): 1 is the first
# paragraph with text in it, so a scope reader (paths, Where) can stop at the first blank line while
# a proposal reader takes every paragraph. <label> and <value> never hold a tab; <raw line> is the
# line verbatim (everything after the fifth tab). Every reader below consumes this, so a format
# question has one answer.
govern::tickets_scan() { # [file|-]
  local f="${1:-${TICKETS_FILE:-}}"
  [[ "$f" == "-" || -f "$f" ]] || return 0
  _GV_TK_VOCAB_RE="$(govern::ticket_label_re)" _GV_TK_VOCAB="$GOVERN_TICKET_FIELD_LABELS" \
  _GV_TK_GENERIC_RE="$_GOVERN_TICKET_GENERIC_RE" _GV_TK_HEAD_RE="$GOVERN_TICKET_HEADING_RE" awk '
    BEGIN {
      vre = ENVIRON["_GV_TK_VOCAB_RE"]; gre = ENVIRON["_GV_TK_GENERIC_RE"]; hre = ENVIRON["_GV_TK_HEAD_RE"]
      nv = split(ENVIRON["_GV_TK_VOCAB"], V, "|")
      for (i = 1; i <= nv; i++) LV[i] = tolower(V[i])
      num = ""; field = ""; fence = 0
    }
    function emit(kind, label, value, para) {
      gsub(/\t/, " ", label); gsub(/\t/, " ", value)
      printf "%s\t%s\t%s\t%s\t%s\t%s\n", num, kind, label, value, para, $0
    }
    # A continuation line of the open field, numbered by paragraph: a line with text after a blank
    # line starts the next paragraph, once the value has had text.
    function body() {
      if (field == "") { emit("B", "", "", ""); return }
      if ($0 ~ /^[[:space:]]*$/) { if (hastext) sawblank = 1 }
      else { if (sawblank) { para++; sawblank = 0 }; hastext = 1 }
      emit("V", field, $0, para)
    }
    function openfield(label, value) {
      field = label; para = 1; sawblank = 0; hastext = (value ~ /[^[:space:]]/)
      emit("F", field, value, para)
    }
    # The value after a label: past the first colon, past a closing bold, leading space trimmed.
    function after_label(s,   v) {
      v = substr(s, index(s, ":") + 1); sub(/^[*][*]/, "", v); sub(/^[[:space:]]+/, "", v)
      return v
    }
    {
      line = $0
      if (line ~ /^```/) { fence = !fence; body(); next }
      if (fence) { body(); next }
      if (line ~ hre) {
        n = line; sub(/^##[[:space:]]+#/, "", n); sub(/[^0-9].*$/, "", n)
        num = n; field = ""
        t = line; sub(/^##[[:space:]]+#[0-9]+[[:space:]]*/, "", t)
        sub(/^(—|–|-|:|,)[[:space:]]*/, "", t); sub(/[[:space:]]+$/, "", t)
        emit("H", t, "", ""); next
      }
      if (line ~ /^###[[:space:]]/) {
        field = ""; p = line; sub(/^###[[:space:]]+/, "", p)
        emit("P", (p ~ /^[A-Za-z][.):]/) ? toupper(substr(p, 1, 1)) : "", "", ""); next
      }
      if (line ~ /^##+[[:space:]]/) { field = ""; emit("S", "", "", ""); next }
      if (line ~ /^---[[:space:]]*$/) { field = ""; emit("R", "", "", ""); next }
      if (line ~ vre) {
        s = line; sub(/^[[:space:]]*([-*][[:space:]]+)?/, "", s); sub(/^[*][*]/, "", s)
        ls = tolower(s); best = 0
        for (i = 1; i <= nv; i++)
          if (index(ls, LV[i]) == 1 && (best == 0 || length(LV[i]) > length(LV[best]))) best = i
        openfield(V[best], after_label(s)); next
      }
      if (line ~ gre) {
        s = substr(line, 3); l = substr(s, 1, index(s, ":") - 1); sub(/[*]+$/, "", l)
        openfield(l, after_label(s)); next
      }
      body()
    }
  ' "$f"
  return 0
}

# Awk helper every record consumer pastes in front of its program: the raw line of a record.
_GOVERN_TICKET_RAW_AWK='function raw(   r, i) { r = $0; for (i = 0; i < 5; i++) r = substr(r, index(r, "\t") + 1); return r }'

# ── numbers, blocks, titles ──────────────────────────────────────────────────────────────────────
govern::ticket_numbers() { # [file|-] -> every heading number, file order (a duplicate repeats)
  govern::tickets_scan "${1:-${TICKETS_FILE:-}}" | awk -F'\t' '$2 == "H" { print $1 }'
  return 0
}

govern::ticket_exists() { # <N> [file|-] -> rc 0 when a `## #N` heading heads a ticket
  local n="$1" f="${2:-${TICKETS_FILE:-}}"
  [[ "$n" =~ ^[0-9]+$ ]] || return 1
  govern::tickets_scan "$f" | awk -F'\t' -v n="$n" '$2 == "H" && $1 == n { hit = 1 } END { exit !hit }' || return 1
  return 0
}

govern::ticket_title() { # <N> [file|-] -> the first `## #N` heading's title
  local n="$1" f="${2:-${TICKETS_FILE:-}}"
  govern::tickets_scan "$f" | awk -F'\t' -v n="$n" '$2 == "H" && $1 == n && !done { print $3; done = 1 }'
  return 0
}

# Every heading as "<N><TAB><title>", file order.
govern::ticket_titles() { # [file|-]
  govern::tickets_scan "${1:-${TICKETS_FILE:-}}" | awk -F'\t' '$2 == "H" { print $1 "\t" $3 }'
  return 0
}

# The whole block of the first ticket headed #N: its heading through the line before the next
# ticket heading (or EOF), trailing `---` included. Empty when the ticket is absent.
govern::ticket_block() { # <N> [file|-]
  local n="$1" f="${2:-${TICKETS_FILE:-}}"
  govern::tickets_scan "$f" | awk -F'\t' -v n="$n" "$_GOVERN_TICKET_RAW_AWK"'
    $2 == "H" { if (grab) done = 1; else if ($1 == n && !done) grab = 1 }
    grab && !done { print raw() }'
  return 0
}

# Rewrite the file with every block headed #N removed, its trailing `---` included. tmp + mv, so the
# file is never truncated mid-write. A no-op when the ticket is absent.
govern::ticket_block_delete() { # <N> [file]
  local n="$1" f="${2:-${TICKETS_FILE:-}}" tmp
  [[ -f "$f" ]] || return 0
  tmp="$(mktemp)"
  if govern::tickets_scan "$f" | awk -F'\t' -v n="$n" "$_GOVERN_TICKET_RAW_AWK"'
       $2 == "H" { grab = ($1 == n) }
       !grab { print raw() }' > "$tmp"; then
    mv "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
  return 0
}

# ── fields ───────────────────────────────────────────────────────────────────────────────────────
# govern::block_field <label> [full|para|first|inline]: stdin is a ticket block (or any ticket text);
# print the value of the FIRST field carrying <label>. full = the whole value, para = its first
# paragraph, first = its first non-blank line, inline = only the text on the label line itself. One pair of surrounding
# backticks is stripped from what is printed. Empty when the field is absent.
govern::block_field() { # <label> [full|para|first|inline]
  local label="$1" mode="${2:-full}"
  govern::tickets_scan - | awk -F'\t' -v L="$label" -v mode="$mode" '
    !done && grab && $2 == "V" && $3 == L { if (mode != "para" || $5 == 1) buf[++n] = $4; next }
    !done && grab { done = 1 }
    !done && $2 == "F" && $3 == L { grab = 1; buf[++n] = $4 }
    END {
      s = 1; while (s <= n && buf[s] ~ /^[[:space:]]*$/) s++
      while (n >= s && buf[n] ~ /^[[:space:]]*$/) n--
      if (mode == "inline") { out = (n >= 1) ? buf[1] : "" }
      else if (mode == "first") { out = (s <= n) ? buf[s] : "" }
      else { out = ""; for (i = s; i <= n; i++) out = out (i > s ? "\n" : "") buf[i] }
      t = out; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t)
      if (t ~ /^`[^`]*`$/) out = substr(t, 2, length(t) - 2)
      if (out != "") print out
    }'
  return 0
}

govern::ticket_field() { # <N> <label> [file] [full|para|first|inline]
  local n="$1" label="$2" f="${3:-${TICKETS_FILE:-}}" mode="${4:-full}" block
  block="$(govern::ticket_block "$n" "$f")"
  [[ -n "$block" ]] || return 0
  govern::block_field "$label" "$mode" <<<"$block"
  return 0
}

# Every field value in a file as "<N><TAB><label><TAB><first line>", one per field, file order.
# The whole-queue scanners (externalize, isolation advisory, lint) read this.
govern::ticket_fields() { # [file|-]
  govern::tickets_scan "${1:-${TICKETS_FILE:-}}" | awk -F'\t' '
    function flush() { if (cur != "") print cur "\t" lab "\t" val; cur = "" }
    $2 == "F" && $1 != "" { flush(); cur = $1; lab = $3; val = $4; next }
    $2 == "V" && cur != "" { if (val ~ /^[[:space:]]*$/) val = $4; next }
    { flush() }
    END { flush() }'
  return 0
}

# One field across the whole file as "<N><TAB><value lines joined on spaces>", for every ticket
# carrying it (its first occurrence). para (the default) joins the value's first paragraph, full
# every paragraph.
govern::ticket_field_values() { # <label> [file|-] [para|full]
  local label="$1" f="${2:-${TICKETS_FILE:-}}" mode="${3:-para}"
  govern::tickets_scan "$f" | awk -F'\t' -v L="$label" -v mode="$mode" '
    function flush() { if (cur != "") print cur "\t" val; cur = "" }
    $2 == "H" { flush(); done = 0; next }
    $2 == "F" && $3 == L && $1 != "" && !done { flush(); cur = $1; val = $4; done = 1; next }
    $2 == "V" && cur != "" && $3 == L {
      if ($4 ~ /[^[:space:]]/ && (mode != "para" || $5 == 1)) val = (val ~ /[^[:space:]]/) ? val " " $4 : $4
      next
    }
    { flush() }
    END { flush() }'
  return 0
}

govern::ticket_heading_count() { # <N> [file|-] -> how many `## #N` headings the file holds
  local n="$1" f="${2:-${TICKETS_FILE:-}}"
  govern::ticket_numbers "$f" | awk -v n="$n" '$1 == n { c++ } END { print c + 0 }'
  return 0
}

# The path tokens a ticket names: the first paragraph of its `**Files:**` value, then of its
# `**Where:**` value, each token backticked or bare (prose paragraphs after a blank line are body
# text, not scope). A path token contains a `/` and is a literal: no glob or brace, no shell
# variable, no URL, no `..`, not absolute. `./`, trailing punctuation, a trailing `/` and a `:line`
# suffix are stripped. Deduped, first-seen order. A caller filters further for its own question.
govern::ticket_paths() { # <N> [file] -> paths, one per line
  local n="$1" f="${2:-${TICKETS_FILE:-}}" block
  block="$(govern::ticket_block "$n" "$f")"
  [[ -n "$block" ]] || return 0
  { govern::block_field Files para <<<"$block"; govern::block_field Where para <<<"$block"; } | awk '
    {
      gsub(/[`(),;"]/, " ")
      k = split($0, tok, /[[:space:]]+/)
      for (i = 1; i <= k; i++) {
        p = tok[i]
        sub(/^\.\//, "", p); sub(/[.,;:!?]+$/, "", p); sub(/:[0-9]+(:[0-9]+)?$/, "", p); sub(/\/+$/, "", p)
        if (p == "" || p !~ /\//) continue
        if (p ~ /[*?{}$]/ || p ~ /\[/ || p ~ /:\/\// || p ~ /\.\./ || p ~ /^[\/~]/) continue
        gsub(/\/\/+/, "/", p)
        if (!(p in seen)) { seen[p] = 1; print p }
      }
    }'
  return 0
}

# Dependency numbers ticket N declares on its `**Depends on:**` line: the `#K` refs on the label line,
# or on the first value line when the label stands alone. Prose elsewhere in the body never counts.
govern::ticket_deps() { # <N> [file] -> dep numbers, one per line, deduped
  local n="$1" f="${2:-${TICKETS_FILE:-}}" block
  block="$(govern::ticket_block "$n" "$f")"
  [[ -n "$block" ]] || return 0
  govern::tickets_scan - <<<"$block" | awk -F'\t' '
    function harvest(s,   d) {
      while (match(s, /#[0-9]+/)) { d = substr(s, RSTART + 1, RLENGTH - 1); if (!seen[d]++) print d; s = substr(s, RSTART + RLENGTH) }
    }
    $2 == "F" && $3 == "Depends on" { if ($4 ~ /#[0-9]/) { harvest($4); want = 0 } else want = 1; next }
    want && $2 == "V" && $3 == "Depends on" { if ($4 ~ /[^[:space:]]/) { harvest($4); want = 0 }; next }
    { want = 0 }'
  return 0
}

# ── parts and the proposal ───────────────────────────────────────────────────────────────────────
# `900A`, `900.A`, `900-a` all mean "part A of ticket 900"; a bare `900` carries no part and falls
# back to $GOVERN_TICKET_PART. Prints "<number> <PART>" (PART may be empty).
govern::ticket_ref_part() { # <ref>
  local ref="$1" n part=""
  if [[ "$ref" =~ ^([0-9]+)[.:_-]?([A-Za-z])$ ]]; then
    n="${BASH_REMATCH[1]}"; part="${BASH_REMATCH[2]}"
  else
    n="${ref//[^0-9]/}"; part="${GOVERN_TICKET_PART:-}"
  fi
  part="$(printf '%s' "$part" | tr '[:lower:]' '[:upper:]')"
  printf '%s %s\n' "$n" "$part"
  return 0
}

# stdin is a ticket block; print only the `### <letter>.` part named $1 (its heading through the line
# before the next lettered part heading). Empty when the block has no such part.
govern::ticket_part_slice() { # <PART>
  local p
  p="$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"
  govern::tickets_scan - | awk -F'\t' -v p="$p" "$_GOVERN_TICKET_RAW_AWK"'
    $2 == "P" && $3 != "" { grab = ($3 == p) }
    grab { print raw() }'
  return 0
}

# Is the block (an argument, not a pipe) folded into `### <letter>.` parts?
govern::ticket_has_parts() { # <block>
  govern::tickets_scan - <<<"$1" | awk -F'\t' '$2 == "P" && $3 != "" { hit = 1 } END { exit !hit }' || return 1
  return 0
}

# The advisor's decision for a ticket, from its `**Proposed solution:**` field (a qualifier in the
# label is fine). The filing-time placeholder ("(advisor: fill in before dispatch") reads as absent.
# A folded ticket is ambiguous by bare number: name the part (`900A`, or GOVERN_TICKET_PART=A) and the
# read is restricted to that `### A.` part. A block, or part, carrying more than one real proposal is
# ambiguous too: ambiguity is reported, never resolved by position.
# Exit: 0 with the body, 0 empty when there is no proposal, 2 empty when ambiguous, 3 empty when the
# caller's tickets file is STALE (main's copy holds a proposal this copy lacks, message on stderr).
govern::ticket_proposal() { # <N>[part] [tickets-file] -> proposal body (rc 2 ambiguous, rc 3 stale)
  local ref="$1" f="${2:-${TICKETS_FILE:-}}" n part block out count raw=""
  read -r n part <<<"$(govern::ticket_ref_part "$ref")"
  block="$(govern::ticket_block "$n" "$f")"
  if [[ -z "$block" ]]; then
    govern::_tickets_field_stale govern::ticket_proposal "$ref" "$f"
    return
  fi
  if [[ -n "$part" ]]; then
    block="$(govern::ticket_part_slice "$part" <<<"$block")"
    [[ -n "$block" ]] || { govern::_tickets_field_stale govern::ticket_proposal "$ref" "$f"; return; }
  elif govern::ticket_has_parts "$block"; then
    return 2
  fi
  # Line 1 is the count of REAL proposals, then the first of them: the count makes an ambiguous
  # ticket refusable instead of silently first-wins.
  out="$(govern::tickets_scan - <<<"$block" | awk -F'\t' '
    function flush(   i, s, e, b) {
      if (!grab) return
      s = 1; while (s <= k && buf[s] ~ /^[[:space:]]*$/) s++
      e = k; while (e >= s && buf[e] ~ /^[[:space:]]*$/) e--
      b = ""; for (i = s; i <= e; i++) b = b buf[i] "\n"
      if (b ~ /[^[:space:]]/ && index(b, "(advisor: fill in before dispatch") == 0) { real++; if (real == 1) first = b }
      grab = 0; k = 0
    }
    $2 == "F" && $3 == "Proposed solution" { flush(); grab = 1; k = 0; buf[++k] = $4; next }
    grab && $2 == "V" { buf[++k] = $4; next }
    { flush() }
    END { flush(); printf "%d\n", real + 0; if (real >= 1) printf "%s", first }')"
  count="${out%%$'\n'*}"
  if [[ "$count" != "$out" ]]; then raw="${out#*$'\n'}"; fi
  if (( count > 1 )); then return 2; fi
  [[ -n "${raw//[[:space:]]/}" ]] || { govern::_tickets_field_stale govern::ticket_proposal "$ref" "$f"; return; }
  printf '%s\n' "$raw"
  return 0
}

# The MAIN checkout's copy of a tickets file, resolved from the git common dir (never the caller's
# own worktree copy). Empty when the caller's file IS the main copy, or when no main copy resolves.
govern::_main_checkout_tickets_file() { # [tickets-file] -> path | ""
  local f="${1:-${TICKETS_FILE:-}}" dir dirphys common wttop rel
  dir="$(dirname "$f")"
  [[ -d "$dir" ]] || return 0
  # Physical dir path: git reports symlink-resolved roots (/tmp vs /private/tmp on macOS), so the
  # worktree-relative path below must be built from the same physical form.
  dirphys="$(cd "$dir" && pwd -P)" || return 0
  common="$(git -C "$dir" rev-parse --git-common-dir 2>/dev/null)" || return 0
  [[ "$common" = /* ]] || common="$dir/$common"
  common="$(cd "$common" && pwd -P)" || return 0
  common="$(dirname "$common")"
  wttop="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
  [[ "$common" != "$wttop" ]] || return 0
  rel="${dirphys%/}/$(basename "$f")"
  rel="${rel#"$wttop"/}"
  [[ "$rel" != "$f" ]] || return 0
  [[ -f "$common/$rel" ]] || return 0
  printf '%s' "$common/$rel"
  return 0
}

# The shared exit path when the CALLER's copy of the queue file yields no field: re-read it from the
# MAIN checkout's copy, because a worker worktree's queue file can predate main's proposal-appending
# commit and a plain empty would read as "genuinely no proposal". rc 3 = STALE (main holds the field;
# stderr says so, stdout stays empty so every "empty output -> stop" backstop still fires). rc 0 =
# plain empty (main lacks it too, or no main copy resolves).
govern::_tickets_field_stale() { # <probe-fn> <ref> [caller-tickets-file] -> rc 3 stale | rc 0 empty
  local probe="$1" ref="$2" f="${3:-${TICKETS_FILE:-}}" m out rc=0
  m="$(govern::_main_checkout_tickets_file "$f")"
  [[ -n "$m" ]] || return 0
  out="$("$probe" "$ref" "$m")" || rc=$?
  case "$rc" in
    0) [[ -n "${out//[[:space:]]/}" ]] || return 0 ;;
    2) : ;; # ambiguous on MAIN: the field demonstrably exists there, so the caller copy is stale
    *) return 0 ;;
  esac
  printf 'tickets-file STALE: this copy of the queue file lacks the field but the main checkout copy (%s) holds it - re-sync the worktree queue file from main\n' "$m" >&2
  return 3
}

# ── whole-file checks (lint-tickets.sh reports these) ────────────────────────────────────────────
# Each ticket number headed more than once, as "#N ×count". rc 1 when any exists, 0 (silent) when
# clean. A heading quoted inside a ``` fence is content, so it never collides.
govern::duplicate_ticket_headings() { # [file]
  local f="${1:-${TICKETS_FILE:-}}" out
  [[ -f "$f" ]] || return 0
  out="$(govern::ticket_numbers "$f" | sort -n | uniq -c | awk '$1 > 1 { printf "#%s \303\227%s\n", $2, $1 }')"
  [[ -n "$out" ]] || return 0
  printf '%s\n' "$out"
  return 1
}

# Each ticket carrying more than one `**Severity:**` field, as "#N ×count": whatever renders the
# ticket reads the FIRST, so a second is dead text that can disagree with it. rc 1 when any exists.
govern::duplicate_severity_fields() { # [file]
  local f="${1:-${TICKETS_FILE:-}}" out
  [[ -f "$f" ]] || return 0
  out="$(govern::tickets_scan "$f" | awk -F'\t' '
    $2 == "F" && $3 == "Severity" && $1 != "" { if (!(($1) in c)) order[++k] = $1; c[$1]++ }
    END { for (i = 1; i <= k; i++) if (c[order[i]] > 1) printf "#%s \303\227%d\n", order[i], c[order[i]] }')"
  [[ -n "$out" ]] || return 0
  printf '%s\n' "$out"
  return 1
}

# A ticket that states a dependency in prose ("depends on #N", "blocked by #N") with no
# `**Depends on:**` field in its block: invisible to the dependency gate. Advisory, one line each.
govern::prose_dep_warnings() { # [file] -> "#N: prose dependency '<phrase>' has no marker" lines
  local f="${1:-${TICKETS_FILE:-}}"
  [[ -f "$f" ]] || return 0
  govern::tickets_scan "$f" | awk -F'\t' "$_GOVERN_TICKET_RAW_AWK"'
    function flush() {
      if (cur != "" && prose != "" && !marker)
        print "#" cur ": prose dependency \x27" prose "\x27 has no **Depends on:** marker"
    }
    $2 == "H" { flush(); cur = $1; prose = ""; marker = 0; next }
    cur == "" { next }
    $2 == "F" && $3 == "Depends on" { marker = 1; next }
    {
      r = raw(); low = tolower(r)
      if (prose == "" && match(low, /(depends on|blocked by)[ \t]+#[0-9]+/)) prose = substr(r, RSTART, RLENGTH)
    }
    END { flush() }'
  return 0
}

# A ticket naming a dependency (a dependency verb within 60 non-# characters of a bare `#M`) on a
# number with no heading in the file. `<repo>#M` and `#a/#b` PR forms are skipped, and so are
# self-references. Advisory: a dangling ref can be deliberate history.
govern::dangling_dep_refs() { # [file] -> "#N: depends on #M, which has no ## #M heading" lines
  local f="${1:-${TICKETS_FILE:-}}"
  [[ -f "$f" ]] || return 0
  govern::tickets_scan "$f" | awk -F'\t' "$_GOVERN_TICKET_RAW_AWK"'
    $2 == "H" { exists[$1] = 1 }
    $1 != "" && $2 != "H" { rows[++nr] = $1 "\t" raw() }
    END {
      for (j = 1; j <= nr; j++) {
        p = index(rows[j], "\t"); cur = substr(rows[j], 1, p - 1); rest = substr(rows[j], p + 1)
        while (match(rest, /(depends on|depend on|blocked by|blocked on|blocking on|blocks|waiting on|gated on)[^#]{0,60}#[0-9]+/)) {
          oS = RSTART; oL = RLENGTH          # SAVE: the inner match() clobbers RSTART/RLENGTH
          seg = substr(rest, oS, oL)
          if (match(seg, /#[0-9]+$/)) {
            num = substr(seg, RSTART + 1, RLENGTH - 1)
            before = (RSTART <= 1) ? "" : substr(seg, RSTART - 1, 1)
            if (before !~ /[A-Za-z0-9_\/-]/ && num != cur && !(num in exists) && !((cur "|" num) in seen)) {
              seen[cur "|" num] = 1; order[++k] = cur "|" num
            }
          }
          rest = substr(rest, oS + oL)
        }
      }
      for (i = 1; i <= k; i++) {
        split(order[i], q, "|")
        print "#" q[1] ": depends on #" q[2] ", which has no `## #" q[2] "` heading (resolved, or never existed)"
      }
    }'
  return 0
}

# ── numbering ────────────────────────────────────────────────────────────────────────────────────
# Every number goes through here: file-ticket.sh, land-resolution.sh (lesson-filed tickets) and
# sync-port.sh allocate with govern::next_ticket_number, and nothing else mints one.

govern::ticket_filemax() { # [file] -> highest heading number (0 if none). One file: the live and
  local f="${1:-${TICKETS_FILE:-}}" m  # parked queues are independent serial lists.
  m="$(govern::ticket_numbers "$f" | sort -n | tail -1)"
  printf '%s\n' "${m:-0}"
  return 0
}

govern::ticket_seq_read() { # [seq-file] -> the high-water mark (0 when absent)
  local s="${1:-${GOVERNOR_DIR:-}/.ticket-seq}" v=""
  [[ -f "$s" ]] && v="$(tr -dc '0-9' < "$s" 2>/dev/null || true)"
  printf '%s\n' "${v:-0}"
  return 0
}

# Raise the seq file to the file's highest heading when it is below it (or absent), so a number a
# hand-filed ticket took is still spent after that ticket is resolved and deleted. Every queue writer
# calls this before it writes: the seq file is the only memory of a deleted number. Never lowers it.
govern::ticket_seq_raise() { # [file] [seq-file]
  local f="${1:-${TICKETS_FILE:-}}" s="${2:-${GOVERNOR_DIR:-}/.ticket-seq}" hwm fm
  [[ -n "$s" && -d "$(dirname "$s")" ]] || return 0
  hwm="$(govern::ticket_seq_read "$s")"
  fm="$(govern::ticket_filemax "$f")"
  if (( fm > hwm )); then printf '%s\n' "$fm" > "$s" 2>/dev/null || true; fi
  return 0
}

# Allocate the next number: max(highest heading in the file, the seq high-water mark, floor) + 1,
# then bump the seq file to it, all under the bookkeep lock so two concurrent filers never read the
# same max. A number is therefore never reused, not after the highest ticket is resolved and deleted.
# A caller already holding the bookkeep lock sets GOVERN_BOOKKEEP_LOCK_HELD=1 (the lock is not
# reentrant). Busy >60s prints no number and returns 1: a number allocated unlocked can collide.
#
# GOVERN_SEQ_PEEK=1: read-only. Compute and print the same number without bumping the seq file.
#
# FLOOR (arg 2): a number the caller knows is spent even though neither source shows it.
# land-resolution.sh passes the number it is resolving, whose block it deleted before allocating.
govern::next_ticket_number() { # [tickets-file] [floor] [seq-file] -> N
  local tickets_file="${1:-${TICKETS_FILE:-}}"
  local floor="${2:-0}"
  local seq_file="${3:-${GOVERNOR_DIR:-}/.ticket-seq}"
  local lock="${GOVERN_BOOKKEEP_LOCK:-${GOVERNOR_DIR:-}/.bookkeep.lock}"
  local got_lock=0 hwm filemax maxn
  if [[ "${GOVERN_BOOKKEEP_LOCK_HELD:-0}" != "1" ]]; then
    if govern::lock_acquire "$lock" 60 300; then got_lock=1
    else
      printf '[govern ERROR] next_ticket_number: bookkeep lock %s busy >60s (%s); refusing to allocate a number without it\n' "$lock" "$(govern::lock_holder_desc "$lock")" >&2
      return 1
    fi
  fi
  hwm="$(govern::ticket_seq_read "$seq_file")"
  filemax="$(govern::ticket_filemax "$tickets_file")"
  maxn=$(( hwm > filemax ? hwm : filemax ))
  maxn=$(( floor > maxn ? floor : maxn ))
  maxn=$((maxn + 1))
  if [[ "${GOVERN_SEQ_PEEK:-0}" != "1" ]]; then
    printf '%s\n' "$maxn" > "$seq_file" 2>/dev/null || true
  fi
  [[ "$got_lock" == "1" ]] && govern::lock_release "$lock"
  printf '%s\n' "$maxn"
  return 0
}

# Heading numbers above the seq high-water mark: a filing that bypassed the allocator. Empty when the
# seq file is absent (with no mark on disk "above" means nothing).
govern::tickets_above_seq() { # [file] [seq-file] -> numbers, sorted, one per line
  local f="${1:-${TICKETS_FILE:-}}" s="${2:-${GOVERNOR_DIR:-}/.ticket-seq}" hwm
  [[ -f "$s" ]] || return 0
  hwm="$(govern::ticket_seq_read "$s")"
  govern::ticket_numbers "$f" | awk -v seq="$hwm" '$1 + 0 > seq + 0 { print $1 + 0 }' | sort -nu
  return 0
}

# ── the one writer ───────────────────────────────────────────────────────────────────────────────
# govern::ticket_set_field <N> <label> [file]: stdin is the new value. Rewrites only that field of
# ticket N's block: the field's label line and continuation lines are replaced, its label marker as
# written is kept, and the blank lines after it stay. A ticket without the field gets it appended
# after the block's last non-blank line above the closing `---`. Written through a temp file and
# moved into place only after two checks: the file grew or shrank by exactly the field's own line
# delta, and the field reads back as the value given. rc 1 with a message on stderr, file untouched:
# the ticket is absent or headed twice, the value is empty, or a check failed. Takes no lock and
# commits nothing: ticket-set.sh owns both.
govern::ticket_set_field() { # <N> <label> [file] < value
  local n="$1" label="$2" f="${3:-${TICKETS_FILE:-}}" value tmp vfile heads before after delta back
  [[ "$n" =~ ^[0-9]+$ ]] || { printf 'ticket-set: ticket number must be digits, got %q\n' "$n" >&2; return 1; }
  [[ -n "$label" && "$label" != *$'\t'* && "$label" != *:* ]] || { printf 'ticket-set: give the label without colon or bold, e.g. Where\n' >&2; return 1; }
  [[ -f "$f" ]] || { printf 'ticket-set: no tickets file at %s\n' "$f" >&2; return 1; }
  value="$(cat)"
  value="$(printf '%s\n' "$value" | awk '{ buf[++n] = $0 } END { while (n > 0 && buf[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print buf[i] }')"
  [[ -n "${value//[[:space:]]/}" ]] || { printf 'ticket-set: empty value on stdin; nothing written\n' >&2; return 1; }
  heads="$(govern::ticket_heading_count "$n" "$f")"
  [[ "$heads" == "1" ]] || { printf 'ticket-set: #%s is headed %s times in %s; nothing written\n' "$n" "$heads" "$f" >&2; return 1; }
  tmp="$(mktemp "$(dirname "$f")/.ticket-set.XXXXXX")"
  vfile="$(mktemp)"
  printf '%s\n' "$value" > "$vfile"
  # Line 1 of the awk output is the expected delta; the rest is the rewritten file.
  if ! govern::tickets_scan "$f" | awk -F'\t' -v n="$n" -v L="$label" -v vf="$vfile" "$_GOVERN_TICKET_RAW_AWK"'
    # the new value as field lines in nw[1..k]; the first carries the label marker
    function readnew(marker,   line, k) {
      k = 0
      while ((getline line < vf) > 0) { k++; nw[k] = (k == 1) ? marker " " line : line }
      close(vf)
      return k
    }
    function flushfield(   i, e) {
      # old field rows fb..fe; keep its trailing blank lines after the new value
      e = fe; while (e > fb && rawrow[e] ~ /^[[:space:]]*$/) e--
      added = readnew(marker); removed = e - fb + 1
      for (i = 1; i <= added; i++) out[++no] = nw[i]
      for (i = e + 1; i <= fe; i++) out[++no] = rawrow[i]
      infield = 0; did = 1
    }
    {
      r = raw(); rawrow[NR] = r
      if ($2 == "H") inblk = ($1 == n)
      if (infield && !($2 == "V" && $3 == L)) { fe = NR - 1; flushfield() }
      if (inblk && !did && !infield && $2 == "F" && $3 == L) {
        infield = 1; fb = NR
        marker = r
        if ($4 != "") marker = substr(r, 1, length(r) - length($4))
        sub(/[[:space:]]+$/, "", marker)
        next
      }
      if (infield) next
      # the last non-blank, non-rule line of the target block: where an absent field goes
      if (inblk && $2 != "R" && r ~ /[^[:space:]]/) lastcontent = no + 1
      out[++no] = r
    }
    END {
      if (infield) { fe = NR; flushfield() }
      if (!did) {
        added = readnew("**" L ":**"); removed = 0
        for (i = 1; i <= lastcontent; i++) final[++nf] = out[i]
        for (i = 1; i <= added; i++) final[++nf] = nw[i]
        for (i = lastcontent + 1; i <= no; i++) final[++nf] = out[i]
        printf "%d\n", added - removed
        for (i = 1; i <= nf; i++) print final[i]
        exit
      }
      printf "%d\n", added - removed
      for (i = 1; i <= no; i++) print out[i]
    }' > "$tmp"; then
    rm -f "$tmp" "$vfile"; printf 'ticket-set: rewrite failed; nothing written\n' >&2; return 1
  fi
  rm -f "$vfile"
  delta="$(sed -n '1p' "$tmp")"
  sed -i.bak '1d' "$tmp" && rm -f "$tmp.bak"
  before="$(awk 'END { print NR }' "$f")"
  after="$(awk 'END { print NR }' "$tmp")"
  if [[ ! "$delta" =~ ^-?[0-9]+$ ]] || (( after - before != delta )); then
    rm -f "$tmp"
    printf 'ticket-set: line delta check failed (file %s -> %s lines, the field accounts for %s); nothing written\n' "$before" "$after" "$delta" >&2
    return 1
  fi
  back="$(govern::ticket_field "$n" "$label" "$tmp" full)"
  if [[ "$back" != "$(printf '%s\n' "$value" | govern::_ticket_unwrap)" ]]; then
    rm -f "$tmp"
    printf 'ticket-set: #%s %s does not read back as the value given (a value line that parses as a heading, rule or another field ends it early); nothing written\n' "$n" "$label" >&2
    return 1
  fi
  mv "$tmp" "$f"
  return 0
}

# What block_field returns for a value it was handed: leading blank lines dropped, trailing ones
# trimmed, one pair of surrounding backticks stripped.
govern::_ticket_unwrap() { # stdin
  awk '
    { buf[++n] = $0 }
    END {
      s = 1; while (s <= n && buf[s] ~ /^[[:space:]]*$/) s++
      while (n >= s && buf[n] ~ /^[[:space:]]*$/) n--
      out = ""; for (i = s; i <= n; i++) out = out (i > s ? "\n" : "") buf[i]
      t = out; sub(/^[[:space:]]+/, "", t); sub(/[[:space:]]+$/, "", t)
      if (t ~ /^`[^`]*`$/) out = substr(t, 2, length(t) - 2)
      if (out != "") print out
    }'
  return 0
}

# ── the dispatch prompt line ─────────────────────────────────────────────────────────────────────
# dispatch-packet.sh prints it, and the spawn hook (router-posture-guard.sh) reads it back through
# govern::prompt_tickets below; every other hook takes ticket numbers from the packet's own
# `## Ticket #N` headings. The wording lives here and nowhere else.
govern::dispatch_prompt() { # <packet-path> <N>... -> the one-line worker prompt
  local packet="$1" refs="" t
  shift
  for t in "$@"; do refs="${refs:+$refs, }#$t"; done
  printf 'Resolve %s. Read your packet at %s first and follow it.\n' "$refs" "$packet"
  return 0
}

# Ticket numbers a spawn prompt names: the `Resolve #N[, #M]...` clause at its start (after an
# optional `Model: <id>` line), else the first `#N` in it that is not a pull-request reference
# ("PR #166"). One per line; empty when it names none.
govern::prompt_tickets() { # <prompt>
  local p="$1" clause first
  if [[ "$p" =~ ^[[:space:]]*Model:[[:space:]]*[^[:space:]]+[[:space:]]+(.*)$ ]]; then p="${BASH_REMATCH[1]}"; fi
  if [[ "$p" =~ ^[[:space:]]*[Rr]esolve[[:space:]]+(#[0-9]+([[:space:]]*,[[:space:]]*#[0-9]+)*)\. ]]; then
    clause="${BASH_REMATCH[1]}"
    printf '%s\n' "$clause" | tr ',' '\n' | tr -dc '0-9\n' | awk 'NF && !seen[$0]++'
    return 0
  fi
  first="$(printf '%s\n' "$p" | sed -E 's/(^|[^[:alnum:]])([Pp][Rr]|[Pp]ull[[:space:]]+[Rr]equest)[[:space:]]*#[0-9]+/\1 /g' \
    | grep -oE '#[0-9]+' | sed -n '1p' | tr -d '#' || true)"
  [[ -z "$first" ]] || printf '%s\n' "$first"
  return 0
}

govern::prompt_packet() { # <prompt> -> the .dispatch-packet.md path it names, "" if none
  printf '%s\n' "$1" | grep -oE '[^[:space:]"`'"'"']*\.dispatch-packet\.md' | sed -n '1p' || true
  return 0
}

govern::packet_tickets() { # <packet-file> -> numbers of its `## Ticket #N` headings, deduped
  [[ -f "$1" ]] || return 0
  sed -n 's/^## Ticket #\([0-9][0-9]*\).*/\1/p' "$1" | awk '!seen[$0]++'
  return 0
}

# A spawn's ticket numbers for every hook but the spawn hook: the packet's headings when the prompt
# names a packet that exists, else the prompt line.
govern::spawn_tickets() { # <prompt>
  local packet nums=""
  packet="$(govern::prompt_packet "$1")"
  [[ -n "$packet" ]] && nums="$(govern::packet_tickets "$packet")"
  if [[ -n "$nums" ]]; then printf '%s\n' "$nums"; else govern::prompt_tickets "$1"; fi
  return 0
}

# ── the focus file (queue/focus.md), which names tickets of this queue ───────────────────────────
# Sections open with a label at column 0: Set, Area, In play, Out, Leanings, Declined. A section's
# value is the text after the label plus every line up to the next of these labels, so a value
# written under its label reads the same as one written beside it. Any other `Word:` line belongs to
# the section it sits in. The session hook, dispatch, status and govern:focus all read through here.

# One section's lines, blank lines and trailing space dropped. Empty when absent or blank.
govern::focus_section() { # <label> <focus-file>
  [[ -f "${2:-}" ]] || return 0
  awk -v want="$1" '
    { sub(/[ \t\r]+$/, "") }
    /^(Set|Area|In play|Out|Leanings|Declined):/ {
      cur = substr($0, 1, index($0, ":") - 1)
      $0 = substr($0, index($0, ":") + 1); sub(/^[ \t]+/, "")
    }
    cur == want && $0 != "" { print }
  ' "$2"
  return 0
}

# The In play section with " (done)" after every ticket number that heads no ticket in the
# tickets.md beside the focus file; unmarked when there is no such file. When the section writes any
# number as `#N`, only those count, so a count or a date in the prose is left alone, and so are a PR
# reference (`PR #7`, `repo#7`) and a number already followed by "(done".
govern::focus_in_play() { # <focus-file>
  local body queue open hash=0
  body="$(govern::focus_section "In play" "${1:-}")"
  [[ -n "$body" ]] || return 0
  queue="$(dirname "$1")/tickets.md"
  if [[ ! -f "$queue" ]]; then printf '%s\n' "$body"; return 0; fi
  open="$(govern::ticket_numbers "$queue" | tr '\n' ' ')"
  case "$body" in *'#'[0-9]*) hash=1 ;; esac
  awk -v open=" $open" -v hash="$hash" '
    {
      rest = $0; out = ""; re = hash ? "#[0-9]+" : "[0-9]+"
      while (match(rest, re)) {
        out = out substr(rest, 1, RSTART - 1)
        tok = substr(rest, RSTART, RLENGTH); rest = substr(rest, RSTART + RLENGTH)
        num = tok; sub(/^#/, "", num)
        mark = (index(open, " " num " ") == 0)
        if (out ~ /[A-Za-z0-9_.\/-]$/ || out ~ /PRs? *$/) mark = 0
        if (rest ~ /^[A-Za-z0-9_]/ || rest ~ /^ *[(]done/) mark = 0
        if (!hash && rest ~ /^[-.\/][0-9]/) mark = 0
        out = out tok (mark ? " (done)" : "")
      }
      print out rest
    }' <<< "$body"
  return 0
}
