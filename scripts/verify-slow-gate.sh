#!/usr/bin/env bash
# Time zig build verify-slow-run and enforce timing policy from docs/verify-slow-timing.json.
# Persist last successful timing to local state (untracked), not to policy file.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TIMING_FILE="$ROOT/docs/verify-slow-timing.json"
STATE_FILE="${VERIFY_SLOW_TIMING_STATE_FILE:-$ROOT/.zig-cache/verify-slow-timing-local.json}"
REGRESSION_FACTOR="${VERIFY_SLOW_REGRESSION_FACTOR:-1.5}"
# Under this many seconds a ratio against the last run is noise, so only the budget applies.
REGRESSION_FLOOR_SECONDS="${VERIFY_SLOW_REGRESSION_FLOOR:-5}"
TIME_LOG="$(mktemp)"

cleanup() {
  rm -f "$TIME_LOG"
}
trap cleanup EXIT

if [[ ! -f "$TIMING_FILE" ]]; then
  echo "verify-slow timing: missing $TIMING_FILE" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "verify-slow timing: jq required" >&2
  exit 1
fi

budget="$(jq -r '.budget_seconds' "$TIMING_FILE")"
last="$(jq -r '.last_seconds // .budget_seconds' "$TIMING_FILE")"
if [[ -f "$STATE_FILE" ]]; then
  last="$(jq -r '.last_seconds // empty' "$STATE_FILE")"
  if [[ -z "$last" || "$last" == "null" ]]; then
    last="$(jq -r '.last_seconds // .budget_seconds' "$TIMING_FILE")"
  fi
fi
regression_limit="$(awk -v last="$last" -v factor="$REGRESSION_FACTOR" 'BEGIN { printf "%.2f", last * factor }')"

SLOW_WALL_LIMIT="${VERIFY_SLOW_WALL_SECONDS:-90}"

# Run the suite once untimed, as verify warms up its build. `zig test --test-filter` is a compile-time
# option, so each filter the build step uses compiles on its first run after a source change; the
# timed run must not pay that, or `last` flips between a cold and a warm number.
if ! zig build verify-slow-run; then
  echo "verify-slow timing: warm-up run failed" >&2
  exit 1
fi

slow_status=0
TIMEFORMAT='%R'
{ time { "$ROOT/scripts/run-with-timeout.sh" "$SLOW_WALL_LIMIT" zig build verify-slow-run --summary all || slow_status=$?; }; } 2> >(tee "$TIME_LOG" >&2)
elapsed="$(tail -1 "$TIME_LOG" | awk '{ printf "%.2f", $1 }')"

if [[ -z "$elapsed" ]]; then
  echo "verify-slow timing: could not parse time output" >&2
  exit 1
fi

source "$ROOT/scripts/timing-history.sh"
record_timing_history verify-slow "$elapsed" "$budget" "$slow_status" "$TIME_LOG"

echo "── verify-slow timing ──"
echo " run:      ${elapsed}s"
echo " last:     ${last}s"
echo " budget:   ${budget}s"
echo " regress:  >${regression_limit}s (${REGRESSION_FACTOR}x last) fails"

if [[ "$slow_status" -ne 0 ]]; then
  echo "verify-slow timing: verify-slow-run failed in ${elapsed}s" >&2
  exit "$slow_status"
fi

failed=0
if awk -v e="$elapsed" -v b="$budget" 'BEGIN { exit (e > b) ? 0 : 1 }'; then
  echo "✗ FAILED over budget (${elapsed}s > ${budget}s)" >&2
  echo "  bump docs/verify-slow-timing.json budget_seconds if the suite legitimately grew" >&2
  failed=1
elif awk -v e="$elapsed" -v r="$regression_limit" -v f="$REGRESSION_FLOOR_SECONDS" 'BEGIN { exit (e > r && e > f) ? 0 : 1 }'; then
  echo "✗ FAILED regression (${elapsed}s > ${regression_limit}s vs last ${last}s)" >&2
  echo "  fix the slowdown or update docs/verify-slow-timing.json after intentional change" >&2
  failed=1
else
  echo "✓ PASSED timing gate"
fi

if [[ "$failed" -ne 0 ]]; then
  exit 1
fi

recorded_at="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
mkdir -p "$(dirname "$STATE_FILE")"
jq -n --argjson elapsed "$elapsed" --arg ts "$recorded_at" \
  '{last_seconds: $elapsed, recorded_at: $ts}' \
  > "$STATE_FILE"
