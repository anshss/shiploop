#!/usr/bin/env bash
# lock.sh: the one lock primitive. Source, don't execute. lib/common.sh sources it for every govern
# script, and worktree/lib/registry.sh sources it for the slot-allocation lock, so both kinds of
# lock claim, reclaim and wait the same way. It sets no shell options and reads no workspace
# config, so a caller running without `set -e` (the worktree scripts) sources it unchanged.

# ── concurrency primitives (safe parallel govern drivers on disjoint tickets) ──
# mkdir is atomic on POSIX, so an empty dir is a portable mutex. The holder pid is recorded
# INSIDE the lock dir so stale reclaim is PID-liveness-aware: a lock whose holder is still
# alive is NEVER stolen, even if its mtime clock-ages past the stale window (a genuine ticket
# can run > default stale window: worker + await-ci + CI-fix re-dispatch + conflict-resolve).
# Only when the recorded holder pid is DEAD (crashed driver) or the pid file is missing do
# we fall back to the mtime stale window as a backstop.
# Portable mtime in epoch seconds. ONE hardened copy — the `stat -c %Y || stat -f %m` idiom was
# open-coded in three places, one of which had neither guard below.
#
# GNU stat first (Linux, CI), then BSD stat (macOS). Order matters, and BOTH guards are
# load-bearing: on GNU stat, `stat -f %m file` treats `-f` as --file-system and prints multi-line
# "File: …" noise on STDOUT while exiting non-zero — so a BSD-first order would "succeed" with
# garbage on Linux, and even in this order a partial stdout can leak through and be concatenated
# with the fallback's numeric output, poisoning any arithmetic downstream. Hence: strip non-digits,
# and default to 0 rather than returning empty (an empty value turns `$(( now - m ))` into a syntax
# error under `set -e`, which aborts the caller with no message).
govern::mtime() { # <path> -> epoch seconds, or 0 when unavailable
  local m; m="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0)"
  m="${m//[!0-9]/}"; [[ -n "$m" ]] || m=0
  printf '%s' "$m"
}
# An unavailable mtime (govern::mtime prints 0: the lock was released between the caller's failed
# mkdir and this check, or is unreadable) must read as age 0. "now minus 0" is decades, which would
# judge a vanished lock stale and let the caller rm -rf a path another actor has just re-created.
govern::_lock_age() { # lockdir -> seconds since mtime (0 if absent)
  local m; m="$(govern::mtime "$1")"
  [[ "$m" -gt 0 ]] || { echo 0; return 0; }
  echo $(( $(date +%s) - m ))
}
# Read the holder pid recorded inside a claim/bookkeep lock dir. Returns "" when absent
# (a pre-#pid-liveness lock or a partial write from a killed acquire).
govern::_lock_holder_read() { # lockdir -> pid|""
  [[ -f "$1/holder" ]] || return 0
  tr -dc '0-9' < "$1/holder" 2>/dev/null || true
}
# Claim a lock: create the dir, then create its `holder` file with noclobber, which the shell opens
# O_EXCL. mkdir alone is not trusted as the exclusion point: a mkdir that is not itself exclusive
# (observed with a Rust coreutils mkdir on a CI runner) can exit 0 for two racers on one path, and
# both would then hold the lock. Exactly one racer can create the holder file, so exactly one wins; a
# loser leaves the dir alone (the winner owns it) and reports the lock as held. Returns 0 claimed.
# The holder file is stamped with the pid of the shell that is claiming, never `$$`: `$$` keeps
# the top-level ancestor's pid even inside a subshell, so a claim taken by a subshell recorded its
# still-living ancestor and govern::_lock_holder_dead saw the lock as alive for as long as the
# ancestor ran. The noclobber-create subshell execs sh, so the recorded pid is that of the process
# which launched it: the claiming shell's own pid, visible even inside a subshell where `$$`
# cannot see it. `sh` is used rather than `$BASHPID` because bash 3.2, the system bash on macOS,
# predates BASHPID and this must run on a stock machine. Consume only by redirection: a command
# substitution would fork its own transient subshell and stamp that pid, which is dead before the
# claim is ever checked.
govern::_lock_stamp_holder() { # lockdir
  ( set -C; exec sh -c 'echo "$PPID"' > "$1/holder" ) 2>/dev/null || return 1
  return 0
}
govern::_lock_claim() { # lockdir
  mkdir "$1" 2>/dev/null || return 1
  govern::_lock_stamp_holder "$1" || return 1
  return 0
}
# Is a lock reclaimable? Yes iff no holder pid is recorded (mtime fallback) OR the recorded
# pid is dead. Callers gate an mtime-stale reclaim on this so a LIVE holder is never stolen.
govern::_lock_holder_dead() { # lockdir -> 0 (dead / no holder), 1 (alive)
  local hpid; hpid="$(govern::_lock_holder_read "$1")"
  [[ -n "$hpid" ]] || return 0
  kill -0 "$hpid" 2>/dev/null && return 1 || return 0
}
# Remove a stale lock. Two waiters that both judged one lock stale must not both remove it: the
# second rm -rf would delete the fresh lock the first waiter's successor just claimed. So removal is
# serialized behind a short-lived `<lock>.reclaim` claim (same exclusive primitive), and the
# dead-holder and age checks are repeated INSIDE it, against whatever the lock is by then. A waiter
# that cannot take the reclaim claim returns 1 and goes back to its normal retry. A `.reclaim` left
# by a reclaimer that died is itself removed once its mtime is readable and older than 60s.
# Returns 0 when this call removed the stale lock.
govern::_lock_reclaim() { # lockdir stale_s
  local lock="$1" stale="$2" rl="$1.reclaim" ret=1 m
  m="$(govern::mtime "$rl")"
  if [[ "$m" -gt 0 && $(( $(date +%s) - m )) -gt 60 ]]; then rm -rf "$rl" 2>/dev/null || true; fi
  govern::_lock_claim "$rl" || return 1
  if govern::_lock_holder_dead "$lock" && [[ "$(govern::_lock_age "$lock")" -gt "$stale" ]]; then
    rm -rf "$lock" 2>/dev/null || true
    ret=0
  fi
  rm -rf "$rl" 2>/dev/null || true
  return "$ret"
}
# Blocking acquire: spin until timeout_s of wall clock has passed, sleeping poll_s between tries.
# Returns 0 acquired, 1 timed out. Caller releases. Reclaims a stale lock ONLY when the recorded
# holder pid is dead (or missing) AND mtime is past the stale window, never steals from a
# still-alive holder. A timeout is the caller's to surface: every caller refuses to go on without
# the lock (govern::lock_holder_desc names the holder for that refusal), because proceeding
# unlocked is exactly the race the lock exists to close.
# Test seam: _GOVERN_LOCK_TIMEOUT overrides every caller's timeout, so a test can watch a caller
# refuse on a held lock without waiting out the real 60s. Production code never sets it.
govern::lock_acquire() { # lockdir [timeout_s=60] [stale_s=300] [poll_s=1]
  local lock="$1" timeout="${_GOVERN_LOCK_TIMEOUT:-${2:-60}}" stale="${3:-300}" poll="${4:-1}" start
  start="$(date +%s)"
  mkdir -p "$(dirname "$lock")" 2>/dev/null || true
  while ! govern::_lock_claim "$lock"; do
    if govern::_lock_holder_dead "$lock" && [[ "$(govern::_lock_age "$lock")" -gt "$stale" ]]; then
      govern::_lock_reclaim "$lock" "$stale" && continue
    fi
    [[ $(( $(date +%s) - start )) -ge "$timeout" ]] && return 1
    sleep "$poll"
  done
  return 0
}
# Non-blocking try: claim once. Returns 0 claimed, 1 held by a live other holder.
# Default stale raised to worst-case ticket wall-clock so an unheartbeated long ticket doesn't
# false-trip; the pid-liveness check above the mtime fallback is the LOAD-BEARING invariant here.
govern::lock_try() { # lockdir [stale_s=18000]
  local lock="$1" stale="${2:-18000}"
  mkdir -p "$(dirname "$lock")" 2>/dev/null || true
  if govern::_lock_claim "$lock"; then return 0; fi
  if govern::_lock_holder_dead "$lock" && [[ "$(govern::_lock_age "$lock")" -gt "$stale" ]]; then
    if govern::_lock_reclaim "$lock" "$stale" && govern::_lock_claim "$lock"; then return 0; fi
  fi
  return 1
}
# Release: rm -rf (not rmdir) because the lock now holds a `holder` file.
govern::lock_release() { rm -rf "$1" 2>/dev/null || true; }
# One line naming who holds a lock, for a caller's refusal message: the recorded holder pid, whether
# it is alive, and the lock's age. Never fails; an absent lock reads as "not held".
govern::lock_holder_desc() { # lockdir -> text
  local hpid state
  [[ -d "$1" ]] || { printf 'not held'; return 0; }
  hpid="$(govern::_lock_holder_read "$1")"
  if [[ -z "$hpid" ]]; then state="no holder pid recorded"
  elif kill -0 "$hpid" 2>/dev/null; then state="held by live pid $hpid"
  else state="held by dead pid $hpid"
  fi
  printf '%s, age %ss' "$state" "$(govern::_lock_age "$1")"
  return 0
}
