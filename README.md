# sudoku-zig

A classic 9×9 Sudoku game written in **Zig** (0.17): one engine behind a terminal, a browser UI and an Android app.

© 2026 Mark Wigzell — [MIT licensed](LICENSE)
## Purpose

`sudoku-zig` exists first and foremost as a way to learn **Zig 0.17** through real work — the Sudoku is the excuse, the discipline (test-first iteration, deep modules, honest I/O seams) is the point. It is also intended to be a genuinely playable game, not a tutorial artifact.

The codebase was produced with a local AI agent in a tight loop: Pi (terminal agent harness), Qwen 27b (local LLM, single RTX 3090), Matt Pocock's workflow skills (grill-me, TDD, two-axis code review), with a human gate at every boundary. As the project grew, it outgrew my local LLM's limited context window, so I began to use Cursor.

<img src="docs/assets/play-store/screenshots/01-easy-legal-play.png" alt="sudoku-zig on Android: a board with the digit 3 hilighted, the status line and the play pad" width="320">

## Features

- **Full game loop** — fill, clear, undo/redo, new game, quit
- **Hints and Solve** — a hint names the technique behind it (naked single, hidden single, …); Help explains the rules and techniques
- **Pencil marks** — manual pencil mode and Auto-pencil
- **Stopwatch** — times the game; the pause icon holds it behind a Game Paused dialog, and a saved game restores with its time
- **Game Info** — the puzzle's givens and facts, from core
- **Themes** — light, dark or system, plus a Color Blind setting
- **Three front ends, one core** — terminal, web (`-r web`) and Android share the engine, the save format and every rule; a parity suite keeps them in step
- **Puzzle generation** with easy/medium/hard difficulty (cells removed by a backtracking solver)
- **Conflicts** — the board tracks and displays cell conflicts as you play
- **Command disambiguation** — type partial or prefix-matched commands (`sa` → save-as, `f` → fill)
- **Save & restore** — binary save format with versioned header/trailer, stored under the platform data directory (see below)
- **Persistent Config** — `config.json` beside saves, edited in **Settings**, CLI flags merged at startup
- **ANSI styled** terminal renderer (styler is swappable)
- **Web UI (loopback + WASM)** — `-r web` serves embedded wasm/JS on localhost; same engine and save format as native, no separate web codebase for game logic

## CLI

```
Usage: sudoku [OPTIONS]

  -h, --help              Show this help message
  -V, --version           Show version and exit
  -r, --renderer <kind>   Choose renderer (ansi, ascii, tui, web, android)
  -d, --difficulty <level> Puzzle difficulty (easy, medium, hard)
  -v, --log-level <level>  Minimum log severity (debug, info, warn, err, fatal)
```

## Building & running

Requires **Zig 0.17** and a C library for libc linking.

```sh
zig build            # compiles to zig-out/bin/sudoku
zig-out/bin/sudoku   # interactive game
zig-out/bin/sudoku --version
```

Or run directly: `zig build run`.

Web UI: `zig build web` (or `zig-out/bin/sudoku -r web`) opens/logs a loopback URL.

Android: no-Gradle APK build with SDK/NDK configured — see [docs/android-ndk.md](docs/android-ndk.md) (`zig build android` → `zig-out/android/sudoku.apk`, `zig build android-lib` → `zig-out/lib/libsudoku_zig.so`).

## Config (`config.json`)

The player's Config (difficulty, log level, theme, region shading, pencil marks, solvability warnings, auto restore, auto new, auto save) is stored as `{"config": {…}, "current_file": …}` in the **same data directory** as that front end's save files. Pick the UI with **`-r`** (`ansi`, `web`, …) on each launch — not via `config.json`:

| Front end | `config.json` |
|-----------|-----------------|
| **Terminal**, macOS | `~/Library/Application Support/Sudoku/config.json` |
| **Terminal**, Linux | `~/.local/share/Sudoku/config.json` |
| **Web** (`-r web`), macOS and Linux | `~/Documents/Sudoku/config.json` |
| **Android** | the app's private storage |

On startup the app loads this file, applies CLI overrides, and saves the merged result. In session, **Settings** lists every field with core's labels, and every change is written back to `config.json`.

**Web (`-r web`):** the host serves `/host-config.json` from that file at startup; each change is posted to `/config.json` on the host, which saves it to disk.

## Known to run on

Maintainer-tested native builds; **`zig build verify`** is run on the host OS listed below.

| Front end | Runs on | Saves |
|-----------|---------|-------|
| **Terminal** | macOS, Linux | `~/Library/Application Support/Sudoku/` (macOS), `~/.local/share/Sudoku/` (Linux) |
| **Web** (`-r web`) | macOS, Linux, in a browser | `~/Documents/Sudoku/` |
| **Android app** | Android (a WebView over the same engine) | `Download/Sudoku/` (shared Downloads) |

Windows: not yet.

**Browser:** any modern desktop browser on the **same machine** as the running `sudoku` process when using `-r web` (WASM + static assets served locally).

Native **Windows** is tracked in [issue #60](https://github.com/mwigzell/sudoku-zig/issues/60) (cross-compile, paths, argv, browser open).

## Tests

```sh
zig build verify                      # the cycle gate: tests, fmt check, standards, parity, coverage, wasm glue tests (requires kcov)
zig build verify-slow                 # the costly suites: the player's use cases end to end, live generation
zig build push-gate                   # verify + verify-slow, and the record a push needs; `-- --release` adds the Android device suite
zig build test                        # full suite (silent = pass)
zig build test -Dtest-filter='name'   # single test
zig build cov                         # kcov coverage report
```

`zig build verify` and `zig build cov` require `kcov` on PATH.

Tests use `std.testing.io` for in-process fake I/O — no real terminal
stdin/stdout is ever touched by the suite.

The player's use cases — driven through the terminal — are the core e2e suite,
enumerated in [`docs/testing/core-e2e-cases.md`](docs/testing/core-e2e-cases.md) and run in `zig build verify-slow`.

## Project layout

```
src/
├── entry_native.zig      process entry (CLI → desktop_web | desktop_terminal)
├── entry_wasm.zig        wasm export table (browser build)
├── entry_android.zig     Android JNI export surface
├── entry_verify_slow.zig verify-slow entry aggregator (slow suites only)
├── core/
│   ├── command.zig       command vocabulary + Hint/Fill payloads
│   ├── event.zig         exec results (.ok / .error_msg)
│   ├── solver.zig        backtracking solver (hints, generation, solve-for-me)
│   ├── flow/             command, startup, save and dialog flows: the steps every front end carries out
│   ├── help/             Help contents, rendered once for every front end
│   ├── stopwatch.zig     the stopwatch and its pause rules
│   ├── snapshot.zig      GameSnapshot: the one value core sends every front end to draw
│   ├── config.zig, config_table.zig   the player's Config and the table Settings is drawn from
│   ├── startup/          startup config merge + policy + engine bootstrap helpers
│   ├── puzzle_gen/       live generation + difficulty (+ bench)
│   ├── about.zig         Help/About metadata (native + wasm)
│   ├── board/            cells, validation, conflicts, SUD0 serial codec
│   ├── engine/           GameEngine.exec — fill, clear, undo/redo, hint, save format
│   └── renderer/         Facade vtable + legend (native presentation seam)
├── web_host/             loopback static host (desktop `-r web` + Android)
│   ├── mod.zig           bind, accept thread, settings POST
│   ├── router.zig        path → embedded asset
│   └── embed.zig         @embedFile wasm/JS/HTML bytes
├── android/              Android bootstrap + JNI host bridge
│   ├── jni_host.zig      Android entry bridge into shared web_host runtime
│   └── bootstrap/        Java activity, manifest, icons, splash resources
├── native/
│   ├── desktop_web.zig   `-r web` entry (web_host + open browser)
│   ├── desktop_terminal.zig  terminal play entry (Host + Sudoku)
│   ├── open_browser.zig  desktop browser opener ($BROWSER / open / xdg-open)
│   ├── host.zig          Io session + renderer factory (terminal only)
│   ├── cli.zig           --help / --version / --renderer
│   ├── io_session.zig    stdin/stdout (prod + mock for tests)
│   ├── shell/            Sudoku app loop, save/open/import, paths, FileTransport
│   └── ascii/            terminal renderer, parser, styler, menu dialogs
└── wasm/
    ├── boundary.zig      JSON exec + snapshot encoding (ADR-0010)
    ├── wire.zig          shared wire types / cell JSON
    ├── *.js              browser shell (board, menus, file UX, help)
    └── artifacts/        emitted artifact.wasm, glue.js, page.html, manifest, branding icons

src/test/
├── parity/               native arm of the cross-front-end parity suite (scenarios in fixtures/)
├── matrix/               state-by-setting matrices
├── slow/                 costly suites reached only by entry_verify_slow.zig
├── trials/               manual, random-cost generation trials (in no gate)
└── fixtures/             shared fixture assets and parity scenarios

docs/ — ADRs, agent/verify notes. build.zig — native exe, wasm emit, test, verify, cov.
```

## Issue tracker

Open work lives on **GitHub**: [mwigzell/sudoku-zig](https://github.com/mwigzell/sudoku-zig/issues).
See [`docs/agents/issue-tracker.md`](docs/agents/issue-tracker.md) for agent workflow (`gh issue list`, triage labels, close when done).

[`.scratch/sudoku/issues/closed/`](.scratch/sudoku/issues/closed/) is a **historical archive** from the early local-agent loop (README experiment record). Issue numbers there do not match GitHub IDs — code and tests are the source of truth for shipped work.
