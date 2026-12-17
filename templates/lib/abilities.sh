#!/usr/bin/env bash
# lib/abilities.sh: the other side of the ability habit. Source, don't execute; doctor.sh calls it.
#
# The habit grows a workspace's own scripts, skills and commands from use. Some never get used. This
# finds them: a workspace script, skill or slash command that NOTHING calls (no npm script, hook,
# other script, git hook, or mention in CLAUDE.md, CLAUDE-APPENDIX.md, .claude/rules, skills,
# commands or agents) and that NO session transcript on disk ever shows in use. It never deletes
# anything, and it has no time window: the test is "never used", not "unused lately", so an ability
# used once a quarter is never listed.
#
# What counts as the workspace's own: files under scripts/ that are code (sh, bash, js, mjs, cjs,
# ts, py, rb, or executable), minus shiploop's config and bootstrap files, a copy of a shiploop
# mechanism file an older scaffold installed (a path the plugin's templates/ also holds), the files
# shiploop calls by convention (lib/worktree-bootstrap.sh, lib/session-cleanup.sh,
# lib/doctor-extra.sh, rules-on-touch.local.sh), and tests, fixtures and data; every
# .claude/skills/<name>/ and .claude/commands/<name>.md that the plugin does not ship itself (as a
# plugin command, a workflow skill or a starter pack).
#
# How a reference is matched: a script by its file name, a skill by its name as a word, a command
# by `/<name>` (a bare command name is often an ordinary word). A file mentioning itself does not
# count. How use is matched in a transcript (the Claude project dirs of the workspace root, of every
# folder under it, and of its worktree base): a script's file name inside a command a session ran
# (a Bash tool call; a directory listing that prints the name is not use), a skill or command as a
# Skill tool call ("skill":"<name>") or a typed slash command (<command-name>/<name>).

# _abilities_encode <path>: the Claude Code project dir name for a path.
_abilities_encode() { printf '%s' "$1" | sed 's/[^A-Za-z0-9]/-/g'; }

# _abilities_scan <patterns-file> <dir>...: print each pattern found in any *.jsonl under the dirs,
# once. A pattern written `cmd:<text>` counts only inside the command of a Bash tool call (a script
# a session RAN, not one a listing or a file read printed); any other pattern counts anywhere on the
# line (the Skill-call and slash-command forms are already use). perl's alternation runs an order
# of magnitude faster than a many-pattern `grep -F` over hundreds of MB of transcripts; without perl
# a plain grep is the fallback, which counts a `cmd:` pattern anywhere.
_abilities_scan() {
  local pats="$1"; shift
  if command -v perl >/dev/null 2>&1; then
    find "$@" -type f -name '*.jsonl' -print0 2>/dev/null \
      | xargs -0 perl -e '
          open(my $f, "<", shift @ARGV) or exit 0;
          my (@c, @l);
          for (<$f>) { chomp; next unless length; if (s/^cmd://) { push @c, $_ } else { push @l, $_ } }
          my $alt = sub { join("|", map { quotemeta } sort { length($b) <=> length($a) } @_) };
          my $cre = @c ? $alt->(@c) : ""; my $lre = @l ? $alt->(@l) : "";
          my %seen;
          while (<>) {
            if ($lre ne "") { while (/($lre)/g) { $seen{$1} = 1 } }
            if ($cre ne "" && index($_, q("name":"Bash","input":{"command":")) >= 0) {
              while (/"name":"Bash","input":\{"command":"((?:[^"\\]|\\.)*)"/g) {
                my $c = $1; while ($c =~ /($cre)/g) { $seen{$1} = 1 }
              }
            }
          }
          print "$_\n" for keys %seen;' "$pats" 2>/dev/null
  else
    sed 's/^cmd://' "$pats" > "$pats.plain"
    find "$@" -type f -name '*.jsonl' -print0 2>/dev/null | xargs -0 grep -hoF -f "$pats.plain" -- 2>/dev/null
  fi
  return 0
}

# shiploop_never_used <workspace> [plugin-root] [projects-dir] [worktree-base]: print
# "<script|skill|command><TAB><path>" for each workspace ability nothing calls and no transcript
# shows in use, sorted. Prints nothing when every one is used (or there are none).
shiploop_never_used() {
  local ws="$1" plugin="${2:-}" projects="${3:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}" wtbase="${4:-}"
  local tmp
  [ -d "$ws" ] || return 0
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/shiploop-abilities.XXXXXX")" || return 0
  (
    cd "$ws" || exit 0
    f="" rel="" base="" n="" d="" kind="" path="" key="" key2="" enc="" pk=""
    # Candidates: "<kind>\t<path>\t<key>\t<key2>". A module's second key is its file name without
    # the extension, the form an import names it by.
    : > "$tmp/cand"
    if [ -d scripts ]; then
      while IFS= read -r f; do
        rel="${f#scripts/}"; base="${f##*/}"; key2=""
        case "$f" in
          scripts/lib/workspace.sh|scripts/lib/hub-resolve.sh|scripts/lib/.harness-version|scripts/lib/model-profiles/*) continue ;;
          scripts/lib/worktree-bootstrap.sh|scripts/lib/session-cleanup.sh|scripts/lib/doctor-extra.sh|scripts/rules-on-touch.local.sh) continue ;;
          */test/*|*/tests/*|*/fixtures/*|*/fixture/*|*/data/*|*/testdata/*|*/__tests__/*|*/node_modules/*) continue ;;
        esac
        case "$base" in test-*|test_*|*.test.*|*_test.*|*.spec.*) continue ;; esac
        case "$base" in
          *.sh|*.bash) ;;
          *.js|*.mjs|*.cjs|*.ts|*.py|*.rb) key2="${base%.*}" ;;
          *.*) continue ;;
          *) [ -x "$f" ] || continue ;;
        esac
        if [ -n "$plugin" ]; then
          [ -f "$plugin/templates/$rel" ] && continue
          case "$rel" in */*) ;; *) [ -f "$plugin/templates/hooks/$rel" ] && continue ;; esac
        fi
        printf 'script\t%s\t%s\t%s\n' "$f" "$base" "$key2" >> "$tmp/cand"
      done < <(find scripts -type f 2>/dev/null | LC_ALL=C sort)
    fi
    for d in .claude/skills/*/; do
      [ -f "$d/SKILL.md" ] || continue
      n="$(basename "$d")"
      if [ -n "$plugin" ]; then
        [ -d "$plugin/templates/skills/$n" ] && continue
        # A starter pack's copy, byte for byte: shiploop's. A workspace skill of the same name is not.
        for pk in "$plugin"/templates/packs/*/files/.claude/skills/"$n"/SKILL.md; do
          [ -f "$pk" ] && cmp -s "$pk" "$d/SKILL.md" && continue 2
        done
      fi
      printf 'skill\t.claude/skills/%s\t%s\t\n' "$n" "$n" >> "$tmp/cand"
    done
    for f in .claude/commands/*.md; do
      [ -f "$f" ] || continue
      n="$(basename "$f" .md)"
      if [ -n "$plugin" ]; then
        [ -f "$plugin/commands/$n.md" ] && continue
        for pk in "$plugin"/templates/packs/*/files/.claude/commands/"$n".md; do
          [ -f "$pk" ] && cmp -s "$pk" "$f" && continue 2
        done
      fi
      printf 'command\t%s\t/%s\t\n' "$f" "$n" >> "$tmp/cand"
    done
    [ -s "$tmp/cand" ] || exit 0

    # 1. References, one fixed-string pass per corpus: everything that can call a script, and the
    # docs that can name a skill or a command (a code path such as `./flows` is not a mention of
    # the /flows command).
    : > "$tmp/docs"
    for f in CLAUDE.md CLAUDE-APPENDIX.md AGENTS.md; do [ -f "$f" ] && printf '%s\n' "$f" >> "$tmp/docs"; done
    for d in .claude/rules .claude/skills .claude/commands .claude/agents; do
      [ -d "$d" ] && find "$d" -type f 2>/dev/null >> "$tmp/docs"
    done
    cp "$tmp/docs" "$tmp/all"
    for f in package.json .claude/settings.json .claude/settings.local.json; do [ -f "$f" ] && printf '%s\n' "$f" >> "$tmp/all"; done
    for d in scripts .githooks; do
      [ -d "$d" ] && find "$d" -type f ! -path '*/node_modules/*' 2>/dev/null >> "$tmp/all"
    done
    awk -F'\t' '$1 == "script" { print $3; if ($4 != "") print $4 }' "$tmp/cand" | LC_ALL=C sort -u > "$tmp/keys-all"
    awk -F'\t' '$1 != "script" { print $3 }' "$tmp/cand" | LC_ALL=C sort -u > "$tmp/keys-docs"
    : > "$tmp/refs"
    # "<file>:<key>" for every hit; -w keeps `deploy.sh` from matching inside `predeploy.sh`.
    [ -s "$tmp/keys-all" ] && [ -s "$tmp/all" ] && \
      { tr '\n' '\0' < "$tmp/all" | xargs -0 grep -oHFw -f "$tmp/keys-all" -- 2>/dev/null >> "$tmp/refs" || true; }
    [ -s "$tmp/keys-docs" ] && [ -s "$tmp/docs" ] && \
      { tr '\n' '\0' < "$tmp/docs" | xargs -0 grep -oHFw -f "$tmp/keys-docs" -- 2>/dev/null >> "$tmp/refs" || true; }
    : > "$tmp/unref"
    while IFS=$'\t' read -r kind path key key2; do
      # A mention from inside the ability itself (its own file, a skill's own directory) does not count.
      if awk -F: -v k="$key" -v k2="$key2" -v p="$path" -v kind="$kind" '
           ($NF == k || (k2 != "" && $NF == k2)) {
             own = (kind == "skill") ? (index($0, p "/") == 1) : (substr($0, 1, length(p) + 1) == p ":")
             if (!own) { found = 1 }
           }
           END { exit !found }' "$tmp/refs"; then
        continue
      fi
      printf '%s\t%s\t%s\n' "$kind" "$path" "$key" >> "$tmp/unref"
    done < "$tmp/cand"
    [ -s "$tmp/unref" ] || exit 0

    # 2. Use: one pass over every transcript of this workspace.
    : > "$tmp/pats"
    while IFS=$'\t' read -r kind path key; do
      case "$kind" in
        script) printf 'cmd:%s\n' "$key" >> "$tmp/pats" ;;
        *) n="${key#/}"
           printf '"skill":"%s"\n<command-name>/%s</command-name>\n' "$n" "$n" >> "$tmp/pats" ;;
      esac
    done < "$tmp/unref"
    : > "$tmp/dirs"
    for enc in "$(_abilities_encode "$ws")" ${wtbase:+"$(_abilities_encode "$wtbase")"}; do
      for d in "$projects/$enc" "$projects/$enc"-*; do
        [ -d "$d" ] && printf '%s\n' "$d" >> "$tmp/dirs"
      done
    done
    : > "$tmp/seen"
    if [ -s "$tmp/dirs" ]; then
      # shellcheck disable=SC2046
      _abilities_scan "$tmp/pats" $(LC_ALL=C sort -u "$tmp/dirs" | tr '\n' ' ') | LC_ALL=C sort -u > "$tmp/seen"
    fi
    while IFS=$'\t' read -r kind path key; do
      case "$kind" in
        script) grep -qxF -- "$key" "$tmp/seen" && continue ;;
        *) n="${key#/}"
           grep -qxF -e "\"skill\":\"$n\"" -e "<command-name>/$n</command-name>" "$tmp/seen" && continue ;;
      esac
      printf '%s\t%s\n' "$kind" "$path"
    done < "$tmp/unref" | LC_ALL=C sort
  )
  rm -rf "$tmp"
  return 0
}
