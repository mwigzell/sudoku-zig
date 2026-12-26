#!/usr/bin/env bash
# Start the agent's own headless emulator for `zig build android-test`, and wait until it is ready.
# The one way to start an emulator; readiness is `scripts/android-emulator-ready.sh`, shared by every script.
# Every run begins from the same defined state (`reset_emulator_state`); set `FONT_SCALE` for a run that needs one.
# It uses a clone of the developer's AVD on its own port, so a device open in Android Studio is never touched.
set -euo pipefail

AVD="${1:-Agent_API_30}"
PORT="${2:-5556}"
SERIAL="emulator-$PORT"
BOOT_TIMEOUT_S="${BOOT_TIMEOUT_S:-300}"
APP_PACKAGE="com.wigzell.sudoku_zig"

SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$SDK_ROOT" ]]; then
  echo "error: ANDROID_HOME (or ANDROID_SDK_ROOT) is not set" >&2
  exit 1
fi
EMULATOR="$SDK_ROOT/tools/emulator"
ADB="$SDK_ROOT/platform-tools/adb"
for tool in "$EMULATOR" "$ADB"; do
  if [[ ! -x "$tool" ]]; then
    echo "error: not executable: $tool" >&2
    exit 1
  fi
done

source "$(dirname "$0")/android-emulator-ready.sh"

# An emulator already up on the target serial is reused: no second launch, no port clash.
if "$ADB" devices | grep -q "^$SERIAL[[:space:]]*device" && emulator_ready "$ADB" "$SERIAL"; then
  echo "$SERIAL already up — reusing it"
  reset_emulator_state "$ADB" "$SERIAL" "$APP_PACKAGE"
  exit 0
fi

# Several devices may be attached; tests and the gate target one by serial (`ANDROID_SERIAL`).
if "$ADB" devices | tail -n +2 | grep -q "device$"; then
  echo "note: other devices are connected; this one is launched on $SERIAL, so name it when targeting a run" >&2
fi

echo "starting $AVD on $SERIAL (headless, software GPU)"
nohup "$EMULATOR" -avd "$AVD" -port "$PORT" \
  -no-window -no-audio -gpu swiftshader_indirect -no-snapshot \
  >"/tmp/android-emulator-$PORT.log" 2>&1 &

if ! wait_emulator_ready "$ADB" "$SERIAL" "$BOOT_TIMEOUT_S"; then
  echo "log: /tmp/android-emulator-$PORT.log" >&2
  exit 1
fi
reset_emulator_state "$ADB" "$SERIAL" "$APP_PACKAGE"
