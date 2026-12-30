#!/usr/bin/env bash
# Unpack the App Bundle into one universal sudoku.apk, install it on the one connected device or emulator and launch it.
# Usage: scripts/android-run-bundle.sh [-s <serial>] [aab]   (or ANDROID_SERIAL=<serial>; needed when several devices are attached)   (default zig-out/android-bundle/sudoku-<version>.aab; build it with zig build android-bundle)
# bundletool signs the APK with the debug keystore, the same key as zig build android, so it installs over the debug build.
set -euo pipefail

# -s <serial> picks the device, as in adb; it wins over ANDROID_SERIAL.
if [[ "${1:-}" == "-s" ]]; then
  [[ -n "${2:-}" ]] || { echo "error: -s needs a serial (adb devices)" >&2; exit 1; }
  ANDROID_SERIAL="$2"
  shift 2
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# The app version comes from src/core/version.zig, the one place it is written.
version_part() { sed -n "s/^pub const $1: u16 = \([0-9]*\);/\1/p" src/core/version.zig; }
VERSION="$(version_part major).$(version_part minor).$(version_part patch)"
AAB="${1:-zig-out/android-bundle/sudoku-$VERSION.aab}"
OUT="zig-out/android-bundle/apk"
APP_PACKAGE="com.wigzell.sudoku_zig"
SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"

if [[ -z "$SDK_ROOT" ]]; then
  echo "error: Android SDK not found. Set ANDROID_HOME or ANDROID_SDK_ROOT." >&2
  exit 1
fi
ADB="$SDK_ROOT/platform-tools/adb"
if [[ ! -x "$ADB" ]]; then
  echo "error: missing executable: $ADB (install Android SDK platform-tools)" >&2
  exit 1
fi
if [[ ! -f "$AAB" ]]; then
  echo "error: App Bundle not found: $AAB (run zig build android-bundle)" >&2
  exit 1
fi

source "$ROOT/scripts/android-sdk-tools.sh"
JAVA="$(jdk_tool java)"
resolve_bundletool "$ROOT"

# The target is the device you name with ANDROID_SERIAL (a phone or an emulator), else the one connected device.
# This is the owner's install script: it never starts an emulator (the agent's emulator is android-emulator-start.sh).
if [[ -n "${ANDROID_SERIAL:-}" ]]; then
  DEVICES="$ANDROID_SERIAL"
else
  DEVICES="$("$ADB" devices | awk 'NR > 1 && $2 == "device" {print $1}')"
  if [[ "$(echo "$DEVICES" | grep -c .)" -ne 1 ]]; then
    echo "error: expected exactly one connected device or emulator (adb devices); pass -s <serial> (or set ANDROID_SERIAL) to pick one" >&2
    exit 1
  fi
fi
export ANDROID_SERIAL="$DEVICES"
# A device is used only once its boot animation has stopped.
source "$ROOT/scripts/android-emulator-ready.sh"
wait_emulator_ready "$ADB" "$DEVICES"

rm -rf "$OUT"
mkdir -p "$OUT"
"$JAVA" -jar "$BUNDLETOOL_JAR" build-apks --bundle="$AAB" --output="$OUT/sudoku.apks" --mode=universal >/dev/null
unzip -qo "$OUT/sudoku.apks" universal.apk -d "$OUT"
mv "$OUT/universal.apk" "$OUT/sudoku.apk"

"$ADB" -s "$DEVICES" install -r "$OUT/sudoku.apk" >/dev/null
"$ADB" -s "$DEVICES" shell monkey -p "$APP_PACKAGE" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
echo "Installed $OUT/sudoku.apk on $DEVICES and launched it"
