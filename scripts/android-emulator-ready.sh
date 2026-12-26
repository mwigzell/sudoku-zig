# Sourced by every script that uses an emulator: the one readiness test. An emulator is ready when its
# boot animation has stopped (`init.svc.bootanim` is `stopped`; it is empty before the animation starts).
# The emulator therefore runs WITH its boot animation: never launch it with -no-boot-anim.
# A physical device is always ready: it is never waited for.

# True when `$2` (an adb serial) is an emulator, or `$2` names a device that is already ready.
# Usage: emulator_ready <adb> <serial>
emulator_ready() {
  local adb="$1" serial="$2"
  [[ "$serial" != emulator-* ]] && return 0
  [[ "$("$adb" -s "$serial" shell getprop init.svc.bootanim 2>/dev/null | tr -d '\r')" == "stopped" ]]
}

# Wait until `emulator_ready`, or fail after `$3` seconds (default 300) pointing at the emulator's log.
# Usage: wait_emulator_ready <adb> <serial> [timeout_s]
wait_emulator_ready() {
  local adb="$1" serial="$2" limit="${3:-300}" waited=0
  until emulator_ready "$adb" "$serial"; do
    if (( waited >= limit )); then
      echo "error: $serial was not ready (boot animation still running) within ${limit}s" >&2
      return 1
    fi
    sleep 3
    waited=$(( waited + 3 ))
  done
  echo "$serial ready after ${waited}s"
}

# The defined start of every emulator run, however the emulator came up: accessibility services off, the font
# scale set (`FONT_SCALE`, default 1.0) and the app's data cleared. Nothing else in userdata is touched: a wipe
# would lose the WebView install the app needs. Never run against a physical device.
# Usage: reset_emulator_state <adb> <serial> <app_package>
reset_emulator_state() {
  local adb="$1" serial="$2" app="$3"
  [[ "$serial" != emulator-* ]] && { echo "error: refusing to reset $serial: not an emulator" >&2; return 1; }
  "$adb" -s "$serial" shell settings delete secure enabled_accessibility_services >/dev/null
  "$adb" -s "$serial" shell settings put secure accessibility_enabled 0
  "$adb" -s "$serial" shell settings put secure touch_exploration_enabled 0
  "$adb" -s "$serial" shell settings put system font_scale "${FONT_SCALE:-1.0}"
  "$adb" -s "$serial" shell pm clear "$app" >/dev/null || echo "note: $app has no data to clear on $serial (not installed yet)"
  echo "$serial reset: accessibility off, font scale ${FONT_SCALE:-1.0}, app data cleared"
}
