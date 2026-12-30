# Android NDK setup (host)

Sudoku Zig’s Android path builds an APK with **`zig build android`** (no Gradle). You need a standard SDK install plus one **NDK (Side by side)**.

## Install (Android Studio)

1. **Settings → Languages & Frameworks → Android SDK → SDK Tools**
2. Enable **NDK (Side by side)** and **Android SDK Command-line Tools (latest)**.
3. Apply — one NDK version under `~/Library/Android/sdk/ndk/<version>` is enough.

CMake is **not** required; native code is built by Zig.

## Environment

| Variable | Purpose |
|----------|---------|
| `ANDROID_HOME` or `ANDROID_SDK_ROOT` | SDK root (e.g. `~/Library/Android/sdk`) |
| `ANDROID_NDK_HOME` | NDK root (e.g. `$ANDROID_HOME/ndk/30.0.16248370`) |
| `JAVA_HOME` | JDK 17+ (required for `javac` + debug keystore tooling) |

Optional: add `$ANDROID_HOME/platform-tools` and `$ANDROID_HOME/cmdline-tools/latest/bin` to `PATH` for `adb` / `sdkmanager`.

Override roots for one build:

```bash
zig build android -Dndk=/path/to/ndk
zig build android -Dsdk=/path/to/sdk
```

## Build artifacts (Step 3 + Step 4)

Default native API: **`aarch64-linux-android`** API **30** (arm64-v8a); the manifest targets Android API **37** (minimum 30). Android 10 (API 29) is not supported: its app sandbox kills the process on `statx`, which Zig's file I/O calls.

Library-only build (Step 3):

```text
zig-out/lib/libsudoku_zig.so
```

Full APK build (Step 4):

```text
zig-out/android/sudoku.apk
```

Use `zig build android-lib` when you only want the `.so`.

## Release bundle for Google Play (`zig build android-bundle`)

Google Play takes an Android App Bundle, not an APK. This step builds the native library with `ReleaseSmall`, links the resources and manifest with `aapt2` in proto format, builds the bundle with `bundletool`, signs it with your upload key (`jarsigner`) and runs `bundletool validate`. Version code and name come from the same build values as the debug APK.

The signed AAB is named `sudoku-<version>.aab` (e.g. `sudoku-0.1.2.aab`). It ships the **stripped** `.so` — that is what users install, unchanged.

The step also builds a second, unstripped `.so` (`ReleaseSafe`) and packages it into `symbols-<version>.zip`, laid out by ABI (`arm64-v8a/libsudoku_zig.so`). Upload that zip to Play Console to resolve the "Native code, no debug symbols" warning; it is never bundled into the AAB and never installed on a device.

```text
zig-out/android-bundle/sudoku-0.1.2.aab
zig-out/android-bundle/symbols-<version>.zip
```

Both files are also copied into `.releases/` (untracked), so each version keeps its own pair.

Signing comes from the environment; the step fails with a clear error when a variable is missing or the keystore does not open with it. Keep the keystore and its passwords out of the repo.

| Variable | Purpose |
|----------|---------|
| `ANDROID_RELEASE_KEYSTORE` | Path to the upload keystore (`.jks`) |
| `ANDROID_RELEASE_STORE_PASS` | Keystore password |
| `ANDROID_RELEASE_KEY_ALIAS` | Key alias inside the keystore |
| `ANDROID_RELEASE_KEY_PASS` | Key password (defaults to the keystore password) |

**bundletool** is not part of the SDK. `scripts/android-sdk-tools.sh` pins its version and SHA-256, downloads the jar from GitHub into `third_party/bundletool/` (git-ignored) on first use, and fails on a hash mismatch.

**Installing from the bundle.** `adb install` cannot install an `.aab`. `scripts/android-run-bundle.sh [aab]` unpacks the bundle into one universal `zig-out/android-bundle/apk/sudoku.apk` with `bundletool`, installs it on the one connected device or emulator and launches it. With several attached, pass `-s <serial>` (or set `ANDROID_SERIAL`): `scripts/android-run-bundle.sh -s <serial> [aab]`. It never starts an emulator. That APK is signed with the debug keystore, the same key as `zig build android`, so it installs over the debug build and keeps the app data; no signing variables are needed.

```bash
scripts/android-run-bundle.sh
```

## Runtime wiring (Step 5)

- `MainActivity.onCreate` starts the JNI host on a background thread.
- Bootstrap polls native `bootState()` — `0` while starting, `-1` when the boot refused its settings (core's sentence is shown at once), otherwise the port it serves — and loads that port in WebView on the UI thread.
- `MainActivity.onDestroy` calls `stopHost()` to shut down the loopback server cleanly.

## Verify on host

With SDK + NDK configured:

```bash
zig build android-lib
file zig-out/lib/libsudoku_zig.so
zig build android
ls zig-out/android/sudoku.apk
```

Expect `ELF 64-bit LSB shared object, ARM aarch64`.

## Emulator tests (`zig build android-test`)

UiAutomator tests that drive the real app (menus, dialogs, play pad, system pickers) and check what the file bridge did: MediaStore rows under `Download/Sudoku/`, the `sudoku_file_binding` prefs, the saved file. Not part of `zig build verify`; it needs a running emulator.

**Prerequisites** (SDK Manager; Android Studio itself is not needed): build-tools, platform-tools (`adb`), an Android platform, the Android Emulator and an arm64 system image, plus the NDK and `JAVA_HOME` as above.

Start an emulator, then run:

```bash
emulator -list-avds
emulator -avd <name> &
adb devices            # one device in state "device"; ANDROID_SERIAL picks among several
zig build android-test
zig build android-test -Dtest-filter=<method>   # one FileBridgeTest method
```

The step builds the app APK and a separate, self-instrumenting test APK (`com.wigzell.sudoku_zig.test`, `src/android/test/`), installs both, runs `am instrument` with `AndroidJUnitRunner`, and fails on any failed test, printing the full instrumentation output. Each test's result is printed as it finishes; a run still going after 10 minutes is stopped and fails (a frozen emulator never fails a UiAutomator wait — cold boot it from Device Manager). A failed test leaves a screenshot and window hierarchy in `zig-out/android-test/failure/`. The earlier-install scenarios uninstall and reinstall the app during the run (from a copy pushed to `/data/local/tmp`); a full run takes about two minutes.

**Device state is put back afterwards:** the app's private data is backed up (`run-as … tar`) and restored; the user's `Download/Sudoku/sudoku.sud` and any `sudoku (N).sud` are moved to `Download/sudoku-test-hold/` for the run and moved back (a move keeps their MediaStore rows and owners); other files in the folder are not touched. A copy of the folder is also kept in `zig-out/android-test/backup/`. If the device could not be fully restored (for example the emulator crashed), the backup is kept and the next run restores from it.

**Libraries:** the androidx test jars are committed in `third_party/androidx-test/` with their licences, pinned by version and SHA-256 in `scripts/android-test.sh`. A missing file is downloaded from Google Maven / Maven Central on the next run; a hash mismatch fails the step. The pins are the newest releases that need no Kotlin runtime (monitor 1.6.1 and later do).

## Device gate (`zig build android-gate`)

One instrumented run for exactly the scenarios a branch must prove, recorded as evidence:

```bash
zig build android-gate -Dandroid-methods=<method>[,<method>...] -Devidence-out=<path>
```

The methods become one `-e class` list, so two scenarios cost one run, not two. `-Devidence-out` defaults to `zig-out/android-evidence.json`; `-Dandroid-issue=<n>` labels the record with the issue, and `-Dandroid-why=<text>` says why the branch requires those scenarios.

The record is the JSON `{issue?, required, methods, command, result, device, duration_s, commit, clean_tree, at}`. It **refuses** rather than skips: uncommitted changes are rejected before the run (`git status --porcelain`), and no device — or more than one — is a failure naming `scripts/android-emulator-start.sh` / `scripts/android-emulator-stop.sh`. A failed run still writes its record, marked `failed`. Every failure the tool exits on names its reason on stderr — an allocation failure included — so a refusal is never a bare non-zero exit. The tool's own suite (`src/android/gate.zig`) runs in `zig build verify`; only the device run needs a device.
