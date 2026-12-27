#!/usr/bin/env bash
# Sourced by the timing gates: append one run's step table to .timing-history/<lane>.log (untracked).
# The history shows which step grew across runs; it is local state, never read by a gate.

# record_timing_history <lane> <elapsed_s> <budget_s> <run_status> <captured_stderr_file>
# Appends a header (time, commit, elapsed, budget, exit status) and the `--summary all` table.
record_timing_history() {
  local lane="$1" elapsed="$2" budget="$3" run_status="$4" captured="$5"
  local dir="${TIMING_HISTORY_DIR:-$ROOT/.timing-history}"
  mkdir -p "$dir"
  {
    printf '== %s  %s  commit %s  run %ss  budget %ss  exit %s\n' \
      "$(date -u +"%Y-%m-%dT%H:%M:%SZ")" "$lane" "$(git -C "$ROOT" rev-parse --short HEAD)" \
      "$elapsed" "$budget" "$run_status"
    # The table starts at the "Build Summary" line; test output before it is not history.
    # A bare number is bash's own `time` line, already in the header.
    awk '/^Build Summary/ { on = 1 } on && !/^[0-9.]+$/' "$captured"
    echo
  } >> "$dir/$lane.log"
}
