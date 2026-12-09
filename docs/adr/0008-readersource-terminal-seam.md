# ADR-0008 — ReaderSource is the terminal I/O seam; no interceptor layer

Status: accepted
Date: 2026-08-11

## Context

`input_source.ReaderSource` wraps stdin/stdout and supports both real terminal file descriptors and canned mock responses for tests. A proposed deepening suggested extracting a "terminal dialog interceptor" from `AsciiRenderer` — a dedicated seam for prompts, save/open dialogs, and new-game options that sits between the renderer and standard I/O.

At time of review:
- Six existing e2e tests already prove the `ReaderSource` seam works (init with MockSource → canned responses flow through `getCommandInput`, `newGameOptions`, etc.)
- `ReaderSource` is already the designed seam between the renderer and terminal I/O: every prompt and menu reads through it, and `MockSource` replaces it at construction
- The "interceptor" would sit on top of that seam and rearrange the same I/O calls behind another name; it owns no invariant and no decision the seam does not already own

## Decision

**ReaderSource stays as the interception point.** The seam was decided up front (ADR-0003), and it is this one. An "interceptor" between `AsciiRenderer` and terminal I/O is a second seam for the same responsibility, so it is not added. A new seam is added when it gets a responsibility of its own, designed before its first consumer, not when duplication shows up.

## Consequences

- Terminal dialog code lives inside `AsciiRenderer` directly calling through the `ReaderSource`/facade methods — that's fine until it isn't
- The web front end draws from core's wasm JSON and does not use this seam, so a dialog concept there is designed in core's step contract, not extracted from the terminal
- The seam is already testable: `MockSource` replaces real stdin/stdout at construction time, so no additional indirection is needed for coverage
