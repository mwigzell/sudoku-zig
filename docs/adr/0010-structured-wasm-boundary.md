# ADR-0010 — Structured WASM boundary; engine I/O-free; JSON wire (slice B)

Date: 2026-09-12

## Context

A terminal REPL model (command strings in, a rendered ASCII screen out, a blocking `showError`) assumes a synchronous call stack (stdin blocking). Browser WASM runs to return on each import; it cannot suspend inside an error or filename dialog and resume when the user clicks OK. Mirroring terminal parsing in the browser would also duplicate a terminal-shaped shell there. So the wasm boundary is structured: JSON actions in, JSON events and snapshots out.

Native terminal play remains stack-shaped (blocking facade) for now; revisit when TuiRenderer or a Linux GUI front-end lands (ADR-0008 pattern).

## Decision

### GameEngine (portable core)

- Owns `State`, gameplay `exec` (fill, clear, undo, redo, quit, ...), and the **SUD0 codec** on bytes (`toSaveFormat`, `openFromSave`).
- **No** `FileTransport`, paths, or `std.Io`.
- Session commands (save, save-as, open, new, import, paste) are **not** in `exec`; they run in core's `CommandFlow`, which calls the engine and emits steps for the platform. Each front end only moves bytes.

### WASM boundary

The module has no REPL imports (line in, bytes out, picker, file read/write). It exposes memory exports in `src/entry_wasm.zig`; the list and what each does are in `CONTEXT.md` (**entry_wasm**).

- **Actions in, JSON out.** The page sends a JSON action to `exec` and gets an `Event` JSON that embeds the snapshot. Core drives session flows (start, next, read, fail); the page answers steps.
- **Core owns the words.** The page builds its UI from core's tables and text exports.
- **Opaque files.** SUD0 only: JS reads and writes opaque bytes; no SaveFormat logic in JS. Boot authority and persistence rules: **ADR-0014**.
- **Wire format:** NUL-terminated JSON strings in wasm linear memory (debuggable); save bytes use the same out buffer. Binary layouts are a possible later optimisation.

### Not in the wasm path

- No `WasmRenderer`, `WasmHost`, `WasmTransport`, `step(line)` command loop or ASCII screen feed.
- Kept: embedded web assets (`src/web_host/embed.zig`), `-r web` loopback host (`src/web_host/`), `artifact.wasm` compile gate.

### Testing

- **Native:** existing `native/shell/shell.zig` integrated e2e through `Sudoku` + blocking AsciiRenderer.
- **Wasm:** `src/wasm/artifacts/glue.test.mjs` drives the real `artifact.wasm` in node against the JSON exports (no ASCII grid parsing). Browser DOM e2e remains optional (ADR-0002).

## Consequences

- No command-string ABI: do not reintroduce terminal projection as the browser UI.
- Native runs every parsed command through core's `CommandFlow`; only the engine's own commands reach `exec`.
- The DOM front end (splash, modals, FS Access) is JS-owned; wasm never blocks for UI acknowledgement.
- Parity tests compare native and web through the same shared scenarios.
- Player **`config.json`** and menubar/menu editing are **not** defined in this ADR — see **ADR-0014** and **ADR-0020**.
