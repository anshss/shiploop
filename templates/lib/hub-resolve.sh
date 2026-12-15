#!/usr/bin/env bash
# ── Shared hub/plugin resolution ──
# SOURCE this file. Do NOT execute. Defines ONE candidate list for locating the
# installed shiploop hub checkout (used by doctor.sh's update-channel compare and its
# hub-default knob-drift check, and by the SessionStart digest's manifest check) so the
# candidates never drift apart between their three former copies.
#
# Order mirrors /shiploop:update (commands/update.md): the live plugin root, then the
# workspace's declared upstream dir, then the legacy skill path, then the official
# plugin cache, then a glob over the plugin cache. Callers degrade soft when none
# resolve (offline / bare git clone with no plugin install).
#
# hub_resolve_dir [probe] — print the first candidate directory containing <probe>
# (default VERSION), or nothing when none resolves. Never an error.
hub_resolve_dir() { # [probe-filename] -> dir
  local probe="${1:-VERSION}" _cand
  for _cand in "${CLAUDE_PLUGIN_ROOT:-}" \
               "${GOVERN_UPSTREAM_HARNESS_DIR:-}" \
               "$HOME/.claude/skills/shiploop" \
               "$HOME/.claude/plugins/cache/claude-plugins-official/shiploop"; do
    [ -n "$_cand" ] && [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done
  for _cand in "$HOME"/.claude/plugins/*/shiploop \
               "$HOME"/.claude/plugins/*/*/shiploop; do
    [ -f "$_cand/$probe" ] && { printf '%s\n' "$_cand"; return 0; }
  done
  return 0
}
