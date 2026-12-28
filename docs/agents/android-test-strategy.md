# Android device tests: start-state strategy

`src/android/test/FileBridgeTest.java`. Run: `zig build android-test [-Dtest-filter=<method>]`. It always runs on the agent's emulator (`emulator-5556`), starting it when it is not up, and refuses any `ANDROID_SERIAL` that is not an emulator: a phone is never used.

## Rule: no test plays on a random puzzle

The shipped app generates a random puzzle on New (the fixed fixtures are test-build only). A test that
fills a digit on a random board can clash with a given; that greys Edit → Solve and the autosave never
rewrites the file. Flaky by construction. So:

1. **Every test starts from one known puzzle.** `@Before` (`freshAppWithAutoSave`) clears the app, sets
   Auto New off, writes `KNOWN_PUZZLE` (core's `easy_str`, 81 chars, **no trailing newline** — use `printf '%s'`,
   core rejects 82) to `KNOWN_PUZZLE_PATH` in the default folder `/sdcard/Download/Sudoku/`, where both pickers open.
2. **`startKnownGame()`** = File → Import → pick `known-puzzle.txt` → wait for `KNOWN_GIVENS` filled cells.
   Use it as the first step of any test that plays.
3. **`fillAnEmptyCell()`** enters the cell's solution digit from `KNOWN_SOLUTION` (`solutionDigit`). A solution digit
   never clashes, so Solve stays enabled and every autosave happens. It asserts `knownGame`.
4. **`newEasyGame()`** (File → New → Easy → `continueGeneration`) is only for tests *of* New/generation. The board
   is random, so never use `fillAnEmptyCell` or Solve after it (`knownGame=false`). `moveOnGeneratedGame()` enters
   any digit when a test just needs "a move" on such a board.
5. **Import writes nothing.** The default file and binding appear after the first move, so
   tests that expect `sudoku.sud` call `fillAnEmptyCell()` first.

6. **Questions that open over the import** (e.g. a taken default file after a reinstall): use
   `importKnownPuzzle()` (no board wait), then answer the question; `startKnownGame()` waits for the board.
7. **Save As with Auto Save on writes the default file first**, then re-binds. A test that must see
   "no default file" afterwards deletes `DEFAULT_PATH` after the Save As.

## Do not
- Patch a single test (Undo after a fill, retries) to survive a random board; fix the start state.
- Add a test that calls `file-new` for its precondition; use `startKnownGame()`.
- Run another `zig build` while a gate or android-test run is in progress (`zig-out` is shared).

## Device notes
- Emulator: `scripts/android-emulator-start.sh` (default `emulator-5556`, AVD `Agent_API_30`). It is the one place that names the target: `ANDROID_SERIAL=emulator-<port>` and `ANDROID_AVD=<name>` override it, anything that is not an emulator serial is refused, and `--serial` / `--ensure` let other scripts ask it (`zig build android-test`, `zig build android`, `memory-check.mjs` all do), so an attached phone is ignored. It is the only way to start one. Ready means the boot animation has stopped, and every start (also a reused emulator) resets to a defined state: accessibility off, font scale `FONT_SCALE` (default 1.0), the app's data cleared. It never wipes userdata, which holds the WebView install. All scripts share `scripts/android-emulator-ready.sh`.
- If install fails with `INSTALL_FAILED_UPDATE_INCOMPATIBLE`, the wrong device was targeted.
- Failures: `zig-out/android-test/failure/<test>.png|.xml`, log `zig-out/android-test/instrument.txt`.
- Full suite ~20 min.
