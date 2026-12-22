#!/usr/bin/env bash
# Cross-entry parity drift check: every scenario in the shared file runs on every front end's runner,
# is listed in the parity matrix, and carries no exemption. Runners are discovered (any source file that
# loads the fixture), not named. Also every core step kind has a step-runner case.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCENARIOS="src/test/fixtures/parity_scenarios.json"
FIXTURE_REF="test/fixtures/parity_scenarios.json"
WASM_SUITES="src/wasm"
MATRIX="docs/parity-matrix.md"

if ! command -v jq >/dev/null 2>&1; then
  echo "verify parity: jq required" >&2
  exit 1
fi

FAIL=0
violation() {
  echo "  • $1" >&2
  FAIL=1
}

for f in "$SCENARIOS" "$MATRIX"; do
  [[ -f "$f" ]] || violation "missing $f"
done
[[ $FAIL -eq 0 ]] || { echo "✗ parity drift check failed" >&2; exit 1; }

# A runner is any source file under src/ that loads the fixture; none is named here.
mapfile -t RUNNERS < <(grep -rl --include='*.zig' --include='*.mjs' --include='*.js' --include='*.java' "$FIXTURE_REF" src | sort)
[[ ${#RUNNERS[@]} -gt 0 ]] || violation "no parity runner loads $SCENARIOS"

for runner in "${RUNNERS[@]}"; do
  case "$runner" in
    *.zig)
      grep -q '^test "parity scenarios: ' "$runner" || violation "$runner has no parity scenarios test"
      ;;
    *.test.mjs)
      # The glue step discovers every suite under WASM_SUITES, so the runner is named only by that folder.
      [[ "$runner" == "$WASM_SUITES/"* ]] || violation "$runner is outside the discovered suites"
      grep -q "\"--test\", \"$WASM_SUITES/\"" build.zig || violation "$runner is not run by the glue discovery step"
      ;;
    *)
      violation "$runner loads $SCENARIOS but this check does not know how that kind of runner is run"
      ;;
  esac
  # Inside a declared window every runner stops before comparing arms, and says why: a runner that
  # ignored the window would fail on the arm still to migrate, and one that stopped silently hides it.
  grep -q "SUDOKU_PARITY_OFF" "$runner" || violation "$runner ignores SUDOKU_PARITY_OFF, so a declared window cannot skip it"
  grep -q "expected: parity off" "$runner" || violation "$runner skips without logging 'expected: parity off (#N)'"
done

if ! jq -e '.scenarios | length > 0' "$SCENARIOS" >/dev/null; then
  violation "$SCENARIOS has no scenarios"
fi
dupes="$(jq -r '.scenarios[].name' "$SCENARIOS" | sort | uniq -d)"
[[ -z "$dupes" ]] || violation "duplicate scenario names: $dupes"

while IFS= read -r name; do
  grep -q "\`$name\`" "$MATRIX" || violation "scenario $name is not listed in $MATRIX"
done < <(jq -r '.scenarios[].name' "$SCENARIOS")
# No exemption exists: a fixture key that is not a known field fails the runners, and the check below.
if jq -e '[.. | objects | select(has("not_on") or has("skip") or has("steps_not_received"))] | length > 0' "$SCENARIOS" >/dev/null; then
  violation "$SCENARIOS carries an exemption (not_on, skip or steps_not_received)"
fi

STEP_ZIG="src/core/flow/step.zig"
STEP_HANDLER_ZIG="src/core/flow/step_handler.zig"
step_kinds="$(awk '/^pub const Step = union\(enum\) \{/ {on=1; next} on && /^\};/ {exit} on && /^    [a-z_]+[,:]/ {sub(/^    /, ""); sub(/[,:].*/, ""); print}' "$STEP_ZIG")"
[[ -n "$step_kinds" ]] || violation "no step kinds found in $STEP_ZIG"
while IFS= read -r kind; do
  [[ -z "$kind" ]] && continue
  # Every step is a row of core's step table, which every front end dispatches through.
  grep -q "\.step = \"$kind\"" "$STEP_HANDLER_ZIG" || violation "step $kind has no row in $STEP_HANDLER_ZIG"
done <<< "$step_kinds"

if [[ $FAIL -ne 0 ]]; then
  echo "✗ parity drift check failed — see $MATRIX" >&2
  exit 1
fi
echo "✓ parity: $(jq '.scenarios | length' "$SCENARIOS") scenario(s) on ${#RUNNERS[@]} runner(s)"
