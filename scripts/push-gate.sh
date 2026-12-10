#!/usr/bin/env bash
# Push gate: the lanes a push must prove, cheapest first, stopping at the first failure.
#
# `zig build verify` is device-free by design, so the device suite lives here and only here; a push
# waits for this run's record. Each lane's status is written to `.push-gate/<commit>.json`
# even when a lane fails, so a red push has a record rather than a transcript.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# The per-lane commands, overridable so the gate's own suite can drive a lane without a device for
# minutes. The defaults are the gates a push must pass, ordered by cost: nothing cheaper can be
# proven by a lane that has not run yet, and the device lanes are last.
# The first PUSH_LANE_COUNT lanes are the push gate; `--release` adds the device lanes after them.
PUSH_LANE_COUNT=2
LANE_NAMES=(verify verify-slow android-device android-memory)
LANE_CMDS=(
  "${PUSH_GATE_VERIFY_CMD:-zig build verify}"
  "${PUSH_GATE_SLOW_CMD:-zig build verify-slow}"
  "${PUSH_GATE_DEVICE_CMD:-zig build android-test}"
  "${PUSH_GATE_MEMORY_CMD:-node scripts/memory-check.mjs}"
)
RECORD_DIR="${PUSH_GATE_RECORD_DIR:-$ROOT/.push-gate}"
# The device lane's own emulator start, overridable so the gate's suite can prove the order without a device.
EMULATOR_CMD="${PUSH_GATE_EMULATOR_CMD:-$ROOT/scripts/android-emulator-start.sh}"
# The gate's own emulator serial, so `zig build android-test` targets this device even when the
# developer's own emulator is attached at the same time. The emulator-start script launches on
# port 5556 by default, which adb names `emulator-5556`; override only to move the gate's device.
ANDROID_SERIAL="${PUSH_GATE_ANDROID_SERIAL:-emulator-5556}"

if ! command -v jq >/dev/null 2>&1; then
  echo "push gate: jq required" >&2
  exit 1
fi

# `--release` runs the release gate: the push lanes, then the device suite and the memory check, on the
# commit a release is cut from. `--lanes` prints what this run would do and stops, so the two combine.
gate=push
print_lanes=false
for arg in "$@"; do
  case "$arg" in
    --release) gate=release ;;
    --lanes) print_lanes=true ;;
    *) echo "push gate: unknown argument $arg" >&2; exit 1 ;;
  esac
done
if [[ "$gate" == push ]]; then
  LANE_NAMES=("${LANE_NAMES[@]:0:PUSH_LANE_COUNT}")
  LANE_CMDS=("${LANE_CMDS[@]:0:PUSH_LANE_COUNT}")
fi

# `--lanes` prints what this gate would run and stops: the lane table a reader reads, no workload.
if [[ "$print_lanes" == true ]]; then
  for i in "${!LANE_NAMES[@]}"; do
    jq -nc --arg name "${LANE_NAMES[$i]}" --arg command "${LANE_CMDS[$i]}" '{name: $name, command: $command}'
  done | jq -s '.'
  exit 0
fi

commit="$(git rev-parse HEAD)" || {
  echo "push gate: cannot read HEAD, so the record could not name the commit it proved" >&2
  exit 1
}
mkdir -p "$RECORD_DIR" || {
  echo "push gate: cannot create the record directory $RECORD_DIR" >&2
  exit 1
}
record="$RECORD_DIR/$commit.json"

lanes_json="$(mktemp)"
trap 'rm -f "$lanes_json"' EXIT

result=passed
for i in "${!LANE_NAMES[@]}"; do
  name="${LANE_NAMES[$i]}"
  cmd="${LANE_CMDS[$i]}"
  status=skipped
  duration=null
  # Lanes after a failure stay skipped: the run is already red, and the device lane costs minutes.
  if [[ "$result" == "passed" ]]; then
    # The device lane owns its device: start the emulator, wait for it to be up, then run the suite.
    if [[ "$name" == "android-device" ]]; then
      echo "── push gate: starting the Android emulator ──"
      SECONDS=0
      if ! bash -o pipefail -c "$EMULATOR_CMD"; then
        status=failed
        result=failed
        duration=$SECONDS
        jq -nc --arg name "$name" --arg command "$cmd" --arg status "$status" --argjson duration "$duration" \
          '{name: $name, command: $command, status: $status, duration_s: $duration}' >> "$lanes_json"
        continue
      fi
      # Target the gate's own emulator, not the developer's: several devices may be attached, and
      # `zig build android-test` refuses a crowded list unless ANDROID_SERIAL names the one to prove.
      export ANDROID_SERIAL
    fi
    echo "── push gate: $name ($cmd) ──"
    SECONDS=0
    if bash -o pipefail -c "$cmd"; then
      status=passed
    else
      status=failed
      result=failed
    fi
    duration=$SECONDS
  fi
  jq -nc --arg name "$name" --arg command "$cmd" --arg status "$status" --argjson duration "$duration" \
    '{name: $name, command: $command, status: $status, duration_s: $duration}' >> "$lanes_json"
done

# The verify lane's kcov run leaves a per-file summary; the overall total is the weighted
# covered-lines percentage, read only when that lane actually ran kcov (an overridden lane does not).
coverage_percent=null
COVERAGE_JSON="${PUSH_GATE_COVERAGE_JSON:-$ROOT/kcov-out/test/coverage.json}"
if [[ -f "$COVERAGE_JSON" ]]; then
  coverage_percent="$(jq -r '.percent_covered' "$COVERAGE_JSON")"
fi

# The verify and slow lanes each leave a warm timing (the measured workload, cache-independent)
# in their own local state; a lane that did not run leaves none, so those lanes carry no warm_s.
verify_warm=null
slow_warm=null
VERIFY_TIMING="${PUSH_GATE_VERIFY_TIMING:-$ROOT/.zig-cache/verify-timing-local.json}"
SLOW_TIMING="${PUSH_GATE_SLOW_TIMING:-$ROOT/.zig-cache/verify-slow-timing-local.json}"
if [[ -f "$VERIFY_TIMING" ]]; then
  verify_warm="$(jq -r '.last_seconds' "$VERIFY_TIMING")"
fi
if [[ -f "$SLOW_TIMING" ]]; then
  slow_warm="$(jq -r '.last_seconds' "$SLOW_TIMING")"
fi


jq -s --arg commit "$commit" --arg gate "$gate" --arg result "$result" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson coverage "$coverage_percent" --argjson verify_warm "$verify_warm" --argjson slow_warm "$slow_warm" \
  '{commit: $commit, gate: $gate, result: $result, at: $at, coverage_percent: $coverage, lanes: [.[] | if .name == "verify" then . + {warm_s: $verify_warm} elif .name == "verify-slow" then . + {warm_s: $slow_warm} else . end]}' "$lanes_json" > "$record" || {
  echo "push gate: cannot write the record $record" >&2
  exit 1
}

echo
if [[ "$result" == "passed" ]]; then
  echo "✓ $gate gate passed; per-lane record $record"
  exit 0
fi
echo "✗ $gate gate failed; per-lane record $record" >&2
exit 1
