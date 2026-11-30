#!/usr/bin/env bash
# Unit test of the zero-spend parse probe, govern::claude_flag_parses (lib/common.sh).
#
# The probe runs `<bin> -p <flag> <value> </dev/null>` and classifies by output: a known flag
# exits at the missing-input validation with "Input must be provided either through stdin or as
# a prompt argument"; an unknown flag fails parsing with "error: unknown option". The fixture
# here reproduces exactly those two behaviors.
#
# Covered:
#   1. a flag the fixture CLI knows -> probe reports supported (rc 0), no timed-out marker
#   2. a flag the fixture CLI does not know -> probe reports unsupported (rc 1)
#   3. a hidden-but-supported flag: `--max-turns` parses yet is absent from the fixture's `--help`
#      output, so the probe never depends on help text
#   4. output matching neither signature -> unsupported (never guesses "supported")
#   5. a hanging binary trips the wall-clock bound: unsupported, and _GOVERN_EDP_TIMED_OUT=1
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/assert.sh"

T="$(mktemp -d)"; mk_ws_stub "$T"
# The probe bound is baked into module state at source time, so set it BEFORE sourcing
# lib/common.sh. The bound override keeps the fixture spawn immune to
# wall-clock contention on a loaded runner (the suite runs up to 8 tests in parallel); the probe
# still exercises the normal run_bounded path, only with a wider margin.
export GOVERN_EDP_PROBE_TIMEOUT_S=60
source "$DIR/../lib/common.sh"

make_claude_fixture() { # <path> <known-flags-csv> <help-listed-csv>
  # Arg-parser-shaped stub of the claude CLI. Its --help lists only <help-listed-csv>, but its
  # parser accepts every flag in <known-flags-csv> exactly like the real CLI does: known flag
  # exits at the missing-input validation (stderr, rc 1, zero work), unknown flag exits with the
  # parse error. Every invocation appends a line to <path>.invocations so tests can count probes.
  local path="$1" known="$2" listed="$3" f
  mkdir -p "$(dirname "$path")"
  cat > "$path" <<FIXEOF
#!/usr/bin/env bash
printf 'run\n' >> "$path.invocations"
if [[ "\${1:-}" == "--help" ]]; then
  printf 'Usage: claude [options]\n'
FIXEOF
  for f in ${listed//,/ }; do
    printf '  printf %s\n' "'  $f <value>\n'" >> "$path"
  done
  cat >> "$path" <<FIXEOF
  exit 0
fi
case ",$known," in *",\${2:-},"*)
  echo "Error: Input must be provided either through stdin or as a prompt argument when using --print" >&2
  exit 1 ;;
esac
echo "error: unknown option '\${2:-}'" >&2
exit 1
FIXEOF
  chmod +x "$path"
}

invocations() { # <path> -> count of fixture invocations
  [[ -f "$1.invocations" ]] && wc -l < "$1.invocations" | tr -d ' ' || printf '0'
}

# ── 1. known flag -> parses ──────────────────────────────────────────────────
BIN="$T/bin/claude-known"
make_claude_fixture "$BIN" '--tools' '--tools'
rc=0; govern::claude_flag_parses "$BIN" '--tools' 'Bash' || rc=$?
assert_eq "$rc" "0" "1. a flag the CLI parses reports supported"
assert_eq "$(invocations "$BIN")" "1" "1. the fixture binary was invoked exactly once"
assert_eq "$_GOVERN_EDP_TIMED_OUT" "0" "1. a normal probe does not set the timed-out marker"

# ── 2. unknown flag -> unsupported ───────────────────────────────────────────
UNK="$T/bin/claude-unknown"
make_claude_fixture "$UNK" '' ''
rc=0; govern::claude_flag_parses "$UNK" '--definitely-not-a-flag' 'x' || rc=$?
assert_eq "$rc" "1" "2. a flag the CLI rejects reports unsupported"

# ── 3. hidden-but-supported flag ─────────────────────────────────────────────
HIDDEN="$T/bin/claude-hidden"
make_claude_fixture "$HIDDEN" '--max-turns' ''
rc=0; govern::claude_flag_parses "$HIDDEN" '--max-turns' '1' || rc=$?
assert_eq "$rc" "0" "3. a flag hidden from --help yet parsed is reported supported"

# ── 4. unfamiliar output -> unsupported ──────────────────────────────────────
ODD="$T/bin/claude-odd"
mkdir -p "$T/bin"
printf '#!/usr/bin/env bash\necho "something unexpected"\nexit 0\n' > "$ODD"; chmod +x "$ODD"
rc=0; govern::claude_flag_parses "$ODD" '--tools' 'Bash' || rc=$?
assert_eq "$rc" "1" "4. output matching neither signature classifies as unsupported"

# ── 5. wall-clock bound -> unsupported + timed-out marker ────────────────────
HANG="$T/bin/claude-hang"
printf '#!/usr/bin/env bash\nsleep 30\n' > "$HANG"; chmod +x "$HANG"
_GOVERN_EDP_PROBE_TIMEOUT_S=1
rc=0; govern::claude_flag_parses "$HANG" '--tools' 'Bash' || rc=$?
assert_eq "$rc" "1" "5. a hanging binary reports unsupported"
assert_eq "$_GOVERN_EDP_TIMED_OUT" "1" "5. the wall-clock bound sets the timed-out marker"

rm -rf "$T"
assert_done
