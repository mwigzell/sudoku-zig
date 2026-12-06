# CONTEXT — Sudoku in Zig (WASM)

## Project Goal

A playable Sudoku game as a WASM module compiled from Zig, running in the browser with a thin vanilla JS shell. A terminal front-end (AsciiRenderer) proves the architecture first; every front-end entry shares the same portable GameEngine core. (Note: a true TUI is an ncurses front-end — not implemented yet.)

See `.scratch/sudoku/prd.md` for full PRD and user stories.

## Coding Standards
See `AGENTS.md` ("Coding standards") for all coding, testing, TDD methodology, and project architecture guidelines.

### JS flow-comment convention

For web-shell JS modules, comments should orient by **runtime flow and seam role**:

- Prefer short phase/signpost comments (e.g. startup phase boundaries, command lifecycle phases).
- Describe what the code is doing in the current architecture ("who owns what seam"), not commit history.
- Keep comments local and concise; avoid narrating obvious statements.
- Do not encode historical/process metadata in code comments (issue numbers, session/chunk references, dates).

### JS typedef convention

For web-shell JS modules, prefer explicit JSDoc typing to improve hover/help and cross-file navigation:

- Use shared aliases from `src/wasm/types.d.ts` for core seams (`GameApi`, session/startup/modal shapes).
- Annotate exported seam functions with `@param`/`@returns` when type intent is non-trivial.
- Avoid leaving broad `any` option fields when a concrete typedef exists or can be introduced cheaply.

## Language

### Board Layer

**Board**:
The outermost domain object holding the mutable game state: grid topology, timer, and derived conflict marks. Owns a Grid.
_Avoid_: Puzzle (that is the 81-character text Export and Import carry), GameState (implies framework)

**Cell**:
A single position on the board holding a value (empty or digit 1–9), locked/given flag, pencil marks (empty cells only), and per-cell conflict flags. Total: 81 cells across the full board.
_Avoid_: Tile, space, slot

### Grid Topology

**Box**:
The canonical owner of Cell[3][3]. Each Box knows its (boxRow, boxCol) position in the 3×3 meta-grid, which determines global (row, col) for each of its cells. Boxes contain; other structures derive.
_Avoid_: Region, square, block (unless used alongside "Box" as synonym)

**Grid**:
Immutable topology engine defining how 81 cells relate to one another — which belong together as a row, column, or Box. Contains the authoritative box[3][3] arrangement and provides RowView and ColView lenses across that owned data. The Grid never mutates; Board does.
_Avoid_: Layout matrix (implies rendering concern), Table

**RowView**:
A computed lens across three Boxes sharing a horizontal band, yielding 9 cell references corresponding to a global row index 0–8. Not an owned array — it assembles references from the Boxes that own the cells.
_Avoid_: Row slice (implies copying)

**ColView**:
A computed lens across three Boxes sharing a vertical band, yielding 9 cell references corresponding to a global column index 0–8. Like RowView, not an owned array.
_Avoid_: Column slice (implies copying)

### Rendering & Interaction

**Renderer** (native):
Interface for presenting Board state in the terminal. AsciiRenderer (ANSI or plain) is the concrete implementation today; it draws core's **Frame** (`Facade.render(frame)`) and never reads Board internals directly. **All native terminal output** (board, prompts, session dialogs, **live puzzle-gen progress**) goes through the renderer **`Facade`** and its session **`Io.Writer`** — not stdout or `Io` hooks from domain modules. Gen progress: `Facade.reportGenProgress(GenProgressEvent)`. The browser does **not** use a Zig renderer — JS builds the DOM from wasm JSON (`GameSnapshot`).
_Avoid_: View (conflicts with RowView/ColView), UI, TUI (TUI = an ncurses front-end, not the current AsciiRenderer); parallel `Sudoku.out` / domain stdout for progress

**Frame** (`core/frame.zig`):
One draw's state, built by core from one builder (`frame.build(engine, status)`): the board, the status line, the selected cell, its region (`conflict.unitsMask` while Show Region is on, else none), `marks_visible`, `is_pencil` and `auto_pencil`. The terminal's `render` takes it as its only drawing argument; the wasm snapshot is serialized from it (`GameSnapshot.fromFrame`). New drawing state is a frame field (ADR-0019). Which marks a cell shows comes from one function, `Frame.drawnMarks()` — the whole board in one pass, so no front end derives the rule.
_Avoid_: front ends working out the region or the selection; a new `render` argument per piece of state

**Selected cell** (`GameEngine.selected`):
Core's selected cell, or none; session state, never saved. A select (web and Android: tap, arrow keys), a fill, clear or mark, and Undo or Redo of a single-cell change set it; Hint, a refused move, Solve and its Undo or Redo leave it; a deselect (tap the selected cell again, Esc, Edit → Deselect Cell) and every load clear it. Web and Android mark it, Show Region or not; Show Region adds its row, column and box. The terminal has no select or deselect command, so it marks the selected cell only while Show Region is on (ADR-0019).
_Avoid_: a selection kept by the shell or the page; Hint reading its target from the selection

**Event**:
Output of `GameEngine.exec()` after a gameplay command — `.ok` carries a `BoardView`, optional message, and `is_quit`; `.error_msg` carries a reason string. Native `Sudoku` draws the result as a **Frame** built from the engine and the event's message. The wasm boundary serializes the same semantics as JSON (`boundary.zig` / `glue.js`). **Status copy is Event-sourced only**: `.ok.msg` → web status bar; `.error_msg` → acknowledgement modal (native `showError` analogue).
_Avoid_: Payload (ambiguous), State dump

**Command**:
Player action vocabulary (`fill`, `clear`, `undo`, `redo`, `bookmark`, `rewind`, `quit`, plus session tags parsed but not executed in `GameEngine.exec`). Native: parsed from a terminal line, where **Bookmark** and **Rewind** are typed words. Wasm: JSON action payloads (`{"action":"fill","row":…}`), with the two bookmark controls on web and Android as Edit → **Set Bookmark** and Edit → **Rewind to Bookmark**. Carries intent, not state.
_Avoid_: Input action (framework term)

**Durable status** (`State.status`):
The one sentence the player sees about their last command, kept until another command speaks: drawn below the terminal board, in the page's status bar, and saved in the game file so it survives a relaunch. Core writes it from one rule, on the seam `beginEventMsg` / `appendEventMsg` / `finishOkEvent`: a command that appends sets the line to what it appended; a command that appends nothing leaves the line alone. There is no clear-or-keep argument, and no route — gameplay command or menu action — assigns it directly. A command that changes the board must speak; a command that adds something special (a clash, a win) appends it after its own sentence. Front ends draw what they are handed and never word it themselves (ADR-0023).
_Avoid_: clearing the line from a front end; a per-call flag deciding whether silence clears or keeps; wording a status in an adapter

**GameEngine**:
Portable orchestrator. Gameplay `exec` (fill, clear, undo, redo, quit) mutates `State`, runs validation, and returns `Event`. Owns the SUD0 codec (`toSaveFormat` / `fromSaveFormat` on bytes). **No** `FileTransport`, paths, or `std.Io`. Session persistence is **not** in `exec`. Single cross-cutting native test seam: Command → GameEngine → Event.
_Avoid_: Engine alone (ambiguous — Solver Service also contains "engine" semantics), Controller (MVC framework term)

**Legend**:
State-aware command availability flags (`fill`, `clear`, `quit`, `undo`, `redo`, `rewind`, session commands). Native renderer formats these for the terminal; wasm exposes them as JSON via `getLegend()`.
_Avoid_: AvailableCommands (retired name)

### Validation & Solving

**Validator**:
Given a Board state, reports which cells conflict with the digit in their row (9-cell RowView), column (9-cell ColView), or Box (owned 3×3). Rules enforced at command time after every mutation.
_Avoid_: Checker (implies boolean only)

**PuzzleGen**:
Play path: **live generation** for `easy` / `medium` / `hard` via `generateForPlay` (fast strip, then dig-hole fallback), with **unique-solution** checks through **`solver.countSolutions`**. Optional **`GenProgressEvent`** callbacks during `generate()` — **no I/O inside this module**; hosts wire sinks (native Facade, wasm import, tests). **Test binary only:** fixed one-line fixtures (`useGenerateFixtures` / `builtin.is_test`). Legacy **`default`** remains a dot-blanked fixture string. Used by native startup/New, wasm `init`, and tests.
_Avoid_: stdout, threadlocal `Io`, or platform-specific generator policy inside `puzzle_gen`; treating canned lines as the play path outside tests

**Puzzle Repository** (domain slot):
Where puzzle data comes from. **`PuzzleGen` is the only implementation shipped** — live gen for play, fixtures for deterministic tests; no `PuzzleSource` trait yet. The wasm boundary passes difficulty by name in the **Config JSON**; generated grids load as engine state (not a separate puzzle export on New). One-line strings cross to JS only as opaque text — picked or pasted puzzles go in through the core command flow (`flowRead`), `toPuzzle` brings them out — never by reimplementing the codec in JS.
_Avoid_: Puzzle store, PuzzleSource (name reserved for a future interface)

**Solver Service**:
Backtracking solver (`solver.zig`): completes boards, **`countSolutions`** (cap 2) for **generation uniqueness** and solvability probes, plus solve-for-me / hint paths. Pure — no I/O.
_Avoid_: Engine (collides with GameEngine)

### Hints (issue #48)

**Hint** (one command, one engine operation):
Digit advice backed by the **Solver Service**: a digit that appears in at least one solution of the board *as it stands* — a solvability query, **not** a candidate/constraint check (which can mislead or induce a dead end). Display-only: never writes cells, no history impact. If the board is in a no-solution state, hint answers that honestly instead of a digit — conflicts cannot express it; hint is the first feature that can.
_Avoid_: "suggestion", bare legal-digit check, a hint that could lead to an unsolvable state; separate "Board Hint" / "Cell Hint" menu items — one `hint` with an optional target

**Blocker**:
A cell you filled with a digit that **can't belong to any solution** of the board *as played* — the solver's no-solution verdict, pinpointed. **Global** violation: the board may show zero conflict flags yet a blocker exists, because conflicts are local (row/col/box) and blockers are solution-level. With unique-solution puzzles (all PuzzleGen output) blocker ⇔ a wrong player entry. Engine-pick hint ranks blockers first — the hint is the only feature that can name the culprit; the bit-mask conflict validator cannot.
_Avoid_: using "blocker" for conflict-flagged cells; a blocker is invisible to the validator

**Engine-pick mode** (`hint` with no target):
Engine picks the cell by locked ranking (issue #48): **(a) blocker** (name it) → **(b) empty cell with fewest local candidates** (solver-verified digit) → **(c) row-major tie-break**. Native: bare `hint` / `h` and **Menu → Hint**, whatever is selected; web and Android: **Edit → Hint** or the pad's Hint while nothing is selected (deselect / Esc). The "what should I do next?" form.
_Avoid_: treating `hint` as always needing a named cell; answering a hint from local constraints alone

**Targeted mode** (`hint` with `{row, col}`):
User names the cell — native: `hint e5`; web and Android: the selected cell, read from core's frame and sent as the command's target. The command carries its target; core never takes it from the selection. Engine answers that cell's solution-consistent digit (or the no-solution status).
_Avoid_: "hint at position", implying local-constraint derivation; a permanent auto-selected cell that silently forces targeted mode

### Pencil marks

**Pencil mark**:
A small digit in an empty cell meaning "this digit might go here"; a cell can hold all nine. Each digit has a fixed spot in the cell's 3×3 grid (1 top left … 9 bottom right). Core stores them as nine bit-planes on `Board` (`mark_bits`, one `CellMask` per digit); `marksAt` reads one cell's `MarkSet`. Marks are the player's notes and are never checked: a contradicting mark is allowed. A cell never holds a digit and marks at once — marking a player digit replaces it (`REPLACED_BY_MARK_FMT`); marking a given is refused. Each toggle is one Undo step; marks are saved in the game file (marks section, mark-toggle history entry) but never in a puzzle line (Copy, Export).
_Avoid_: notes, corner/centre marks

**Candidates**:
The digits 1–9 not placed in a cell's row, column or box (`Board.candidates`) — its simple candidates, with no further elimination. Computed from the cells on every read and never stored, so a conflicting board still answers; reading one for a filled cell is allowed.
_Avoid_: storing a second mark set or saving candidates; treating them as the player's marks (`mark_bits`)

**Pencil** (`is_pencil`, `toggle_pencil_mode`):
Core session state, off at each start and not saved: it shows and hides the marks. In the manual game — Auto Pencil off — it also makes a digit in the selected cell toggle that mark instead of filling; with Auto Pencil on a digit always fills, because the marks are the board's candidates. Web and Android: the pad's Pencil button and P. The terminal keeps no switch; it marks with the `pencil` command (`p A1 5`).
What a digit does is decided in one place, the engine's `.fill` arm: it hands the digit to the mark toggle only while `is_pencil` is on and Auto Pencil is off. The engine takes `auto_pencil` beside the other fields it plays by (`useConfig`).
_Avoid_: a front-end-held switch flag; reading "mode" as the Auto Pencil setting

**Auto-clear**:
Placing a digit (player fill or Solve) replaces the cell's marks and removes that digit's mark from every cell in its row, column and box — one mask operation per plane (`clearPeerMarks`). Undo restores both. Hint never writes, so it leaves marks alone; Clear on a marked empty cell removes all its marks (`clearable`).
_Avoid_: having a front end remove marks itself

**Show Pencil Marks** (`show_marks`), **`marks_visible`** and **`drawnMarks`**:
`show_marks` is a saved setting (on by default) edited from View on web and Android and the Menu in the terminal; hiding never removes marks. While Auto Pencil is on it is greyed everywhere and its pick does nothing — the terminal's Menu draws `15) Show Pencil Marks (unavailable)` and ignores the number, as Solve does, and the page disables View → Show Pencil Marks — and its saved value is left alone, so turning Auto Pencil off gives the item its pick back. `marks_visible` = `show_marks` or Pencil or the last command set/removed a mark (incl. its Undo/Redo): it is the board's size, so nobody enters a mark they cannot see, and the terminal draws its large board (3×5 cells; the styled renderers draw marks in their own colour, unlike a player's digit or a dim given, and leave an unset mark blank; plain `ascii` shows `·`). Which marks each cell shows is core's `Frame.drawnMarks()`: Auto Pencil on draws the board's candidates wherever Pencil is on, Auto Pencil off draws the player's marks wherever Pencil or Show Pencil Marks asks for them, and a cell holding a digit draws none. Front ends draw what it hands them; the page does not gate on `marks_visible`.
The greyed item is the one place a front end reads the setting for itself: whether a pick it owns can act is a property of that pick, and the words stay core's (the terminal's row label and `(unavailable)` come from the config table and the renderer's menu, the page's from the config row it already draws).
_Avoid_: front ends deciding visibility from `show_marks` alone; a page that draws `marks_visible` itself

### Undo history

**Bookmark**:
The one history position the player pins, a move number (`State.bookmark`; null when none). **Set Bookmark** pins the current move, replacing any earlier bookmark, and names it in the status line; **Rewind** returns to it in one step, and Redo still replays the undone moves one at a time. Never ahead of the history pointer: it is set at the pointer, an Undo that steps below it discards it, and Redo leaves it alone. It rides the game file (bookmark section), so reopening that game brings it back; New, Import and Paste have no history to point into and clear it.
_Avoid_: mark (pencil marks own that word in code and in the player's vocabulary), checkpoint, save point, snapshot

**rewind**:
The command that undoes back to the bookmark, however many steps that takes, and answers one confirmation naming its move. Offered only when a bookmark sits behind the current move (`Legend.rewind`; the terminal lists `Rewind` in its legend line only then, and web and Android grey Edit → Rewind to Bookmark from that flag). A rewind that is not offered changes nothing and reports nothing — it is no refusal.
_Avoid_: rollback (implies undoing a transaction); restore (that is reading a file); undo (that is one step)

### Flows and steps

**Flow**:
One piece of core behaviour run to its end: a command (Save, Save As, Export, Open, …), autosave, or startup. Core decides every move (`src/core/flow/`).
_Avoid_: naming a flow after one platform's handler

**Step**:
One operation a flow asks the platform to do, such as "ask this question" or "write the saved game to the current file". Named for what it achieves, not for the platform call that carries it out; a command's own step takes the command's name, and steps about the puzzle say `_puzzle` (ADR-0016). Each platform has one handler per step, used by every flow.
_Avoid_: generic steps told apart by a flag; a handler set per flow; bare "step" in harness prose (that is an **Issue step**)

| Step | The platform… |
|---|---|
| `resolve_default_target` | names the default file |
| `prompt_message` | shows a typed message (information, warning, error) with its title, text and buttons; answers the index of the button pressed (ADR-0017) |
| `save` | writes the saved game to the current file (web/Android: the bound file, else a picker), keeps the restore copy |
| `save_as` | writes the saved game to a file the player picks, suggesting the given name (native: the typed path) |
| `autosave` | writes the saved game to the bound or default file, never through a picker |
| `flush` | app closing (web: page hide; Android: the activity stops): writes the saved game to the restore copy only |
| `export_puzzle` | writes the puzzle to a file; the current file is unchanged |
| `reclaim_file` | Android: lets the player pick a file this install may not write (an earlier install wrote it, or its permission is gone), and writes the saved game there |
| `copy_puzzle` | copies the puzzle to the clipboard (native: prints it) |
| `paste_puzzle` | reads the puzzle from the clipboard |
| `restore` | startup: reads the saved game to restore |
| `open` | lets the player choose a saved game (native: reads the typed path) |
| `import_puzzle` | lets the player choose a puzzle file (native: reads the typed path) |
| `show_game` | draws the game with a status line |
| `generate_game` | generates a puzzle at the given difficulty |
| `forget_current_file` | stops restoring the file at startup, deleting it when told; core clears the pointer before it deletes; answered with `forgot` |
| `persist_config` | stores the Config in `config.json` |
| `show_status`, `done` | ends the flow |

`save`, `save_as` and `autosave` carry `replace`: a handler writing a fixed file (native path, host default file, bound file) answers `exists` without writing when the file is there and `replace` is false; core then reissues with `replace` or asks "Replace file?" first, per the **Lane**. A picker never answers `exists`. A step a platform never receives (e.g. `reclaim_file` on native and web) answers failed with a reason for the log.

**Flow step**:
A **Step** qualified when the context could also mean an **Issue step**; prefer the bare word in core documentation and the qualified one in harness documentation.

**Answer**:
What the platform reports back after a step (`Input`): the result, or a failure with a reason for the log. Writes answer `wrote` (`ok`, `exists`, `cancelled`, `taken`, `failed`); `restore`, `open`, `import_puzzle` and `paste_puzzle` share one `read` answer (bytes and an optional name, `cancelled`, or `failed`). `prompt_message` answers `pressed`, the index of the button. `forget_current_file` answers `forgot`: `forgotten`, or `refused` with the settings refusal core keeps (`settings_unreadable` / `settings_unwritable`), or `failed` with a reason — a store error that is no refusal, or an adapter's own failure. The startup flow logs a `failed` reason once and ends on core's generic failure sentence, because no settings repair is true of it.

**Adapter**:
The platform code that carries out steps: native `Storage` and renderer; on web `flows/web_steps.js`, on Android `flows/android_steps.js` over the Java file bridge, both built on `flows/steps.js` and run by `step_runner.js`. It does mechanics only and decides nothing.

### What gets written

**Saved game**:
The full game (board, givens, history, status, and the bookmark when one is pinned) in the SUD0 format, written by Save, Save As and autosave. The bookmark rides this file, so reopening the game brings back the same one. SUD0 is sectioned: a reader skips sections and history entries it does not know, so new data is a new section, not a new version (**ADR-0018**).
_Avoid_: platform function names (`toSaveFormat`, `fromSaveFormat`) when describing behaviour

**Puzzle**:
The board's cell values as text in **Simple Line Format**. Import and Paste read Simple Line Format; Export and Copy write it with `0` for an empty cell. Nothing is trimmed: any text that is not exactly 81 characters is rejected.
_Avoid_: "line" or "puzzle line"; platform function names (`toPuzzle`, `fromPuzzle`)

**Simple Line Format**:
A puzzle as 81 characters, one per cell, row by row: the digits 1 to 9 for filled cells, and `0`, `.`, `X`, `*`, `_` or a space for an empty cell (`0` is the least ambiguous).

### Files

**Current file**:
The file the current game belongs to (`FileSession`), set by Open, Save and Save As, and written by autosave.

**Real file**:
The file the app saves to and restores from. Native: the visible file. Web and Android: the host's copy in the **data dir** whenever a bound file is in play (always on Android). Core names it by a **Save target**.

**Bound file**:
On web and Android, the player's own file (a browser file handle or an Android document), written with the same bytes as the real file by the page or bridge. A mirror for the player: nothing restores from it, and core holds only its kind, never its locator.

**Default file / default folder**:
`sudoku.sud` in the default folder (`Documents/Sudoku` on desktop, `Download/Sudoku` on Android). Autosave writes it when there is no current file. Core owns the file name and the **default folder name** `Sudoku` (`save_defaults.zig`); each platform chooses only the parent folder (Android reads the name through `JniHost.defaultFolderName`). A picked file counts as the default file by platform: Android by folder and name (ownership not required), web by name alone because the browser never reveals a folder; on web `other` therefore means an unknown place, not a known one.

**Data dir**:
The app's private folder beside `config.json`, not browsed by the player.

**Restore copy**:
The real file when it sits in the data dir: the host's private copy of the game, which Auto Restore reads at startup.

**Save target**:
Where the real file lives: a kind of place (the default folder, the data dir, or other) and an opaque locator in it. The platform reports the kind and core never rewrites the locator. Core does no I/O, so it cannot learn a file's folder from its path: the platform classifies and reports, and core holds the kind and applies the rules. Other is the safe value for a place a platform cannot classify. The bound file's kind rides along with it; its locator does not.

**Picker**:
The platform's own file chooser (browser or Android). It asks its own replace question. On Android every picker starts in the bound file's folder, else in the default folder; the player can still browse away.

**Lane**:
Whether the next write continues the current file (continuation: no question) or starts fresh (detached: "Replace file?" when the file exists). Save As always starts a new lane.

### App Shell & Deployments

Front-end **entries** share one core; **shell** and **host** mean different layers. Use this table before inventing a new folder (e.g. an “Android shell” that duplicates JS UI):

| Term | Meaning in this repo | Android (ADR-0013) |
|------|----------------------|---------------------|
| **Native app shell** | `src/native/shell/` — terminal command loop, menu, `FileTransport` | Not used |
| **Web app shell** | `src/wasm/**/*.js`, `page.html`, `glue.js` — DOM, menubar, `exec` | **Same files**, loaded in WebView |
| **`web_host`** | Zig loopback HTTP + embedded bytes (`src/web_host/`) | Same module, background thread |
| **Android platform entry** | `src/android/` — JNI + minimal Java/DEX bootstrap (Activity, WebView, manifest) | Lifecycle + WebView; **not** a second JS shell |

There is **no** separate Android app shell beside native and wasm. Informal “Android shell” in ADRs means the thin **process host** (lifecycle + WebView + JNI), not new game UI.

**N front-end entries** (ADR-0011; `main` dispatches only):

| Entry | Wiring |
|--------|--------|
| Native terminal | `desktop_terminal` → `Host` + `Sudoku` |
| Desktop web | `desktop_web` → `web_host` + browser |
| Android host | `src/android/` → `web_host` + WebView (ADR-0013) |

**Sudoku** (`native/shell/shell.zig`, native app shell):
Owns the command loop and the renderer facade. Each command runs through the core command flow (`runCommandFlow` → `runFlow`); `runFlow` hands each step to the renderer (prompt, show, generate progress, copy output) or to **Storage**. This is the native integrated e2e seam.
_Avoid_: folding session I/O into GameEngine

**Storage** (`native/shell/storage.zig`, native app shell):
Carries out the native file and config steps: name the default target, `save` / `save_as` / `autosave` (`saveGame`), `export_puzzle`, `restore`, `open` / `import_puzzle` (the typed path), forget the current file, persist the Config and the current-file pointer. Owns the `FileTransport` and `ConfigPersist`; supplies the delete to core's forget (`src/core/flow/forget.zig`), which owns the order of the two writes; a pointer write the settings store refuses answers `written_not_current` with its cause, since the bytes are on disk either way, and a loaded game it cannot remember draws the game and shows core's `LOADED_SETTINGS_*` sentence (`src/core/flow/command.zig`); decides nothing.
_Avoid_: policy here (which file, when to ask, what status to show — core decides)

**Web app shell** (`page.html`, `glue.js` and the `src/wasm/` modules, one concern each, grouped by role: `menus/` (menubar and each menu), `flows/` (`step_runner.js`, the step handlers `steps.js` / `web_steps.js` / `android_steps.js`, `startup.js`, `autosave.js`, `session.js`), `dialogs/`, `gen/` (worker generation and progress), with `app_boot.js`, `app_wire.js`, `board.js`, `status_bar.js`, `host_api.js`, `files.js`, `clipboard.js`, `client_log.js` at the top):
JS owns fetch, DOM, file UX, and user acknowledgement. Calls wasm exports; never parses SUD0 or projects a terminal screen. Gameplay goes through `exec(action_json)`; file and config commands run core flows. File → Settings is generated from the **Config table**; every Config control sends `set_config`. A tap, an arrow key, tapping the selected cell again or Esc sends `select` / `deselect` to core; the page draws the selection and its region from core's snapshot, and **Edit → Hint** sends the selected cell as the hint target when there is one. A refused `/current-file` write names its cause in the host's `X-Sudoku-Refusal` header: a save's answer carries `written_not_current` with that cause, so core's `WRITTEN_SETTINGS_*` sentence is the only status the player sees, and a refusal with no header keeps the host's body plus core's failure prompt. A forget's answer carries that header value the same way; the page passes it on untouched, because the wasm boundary is the only place a kind is judged — an unknown one ends the flow on core's failure prompt.
_Avoid_: reintroducing a wasm REPL or ASCII screen feed

**RendererKind** (`-r`, native only):
The user-facing renderer *place*: `ansi`, `ascii`, `tui`, `web`. `-r web` runs a loopback static server for embedded assets until the process stops (Ctrl+C); there is no native `Sudoku` play loop — the browser + JS shell is the runtime. Renderer selection is native-only; the wasm deployment is web by construction.
_Avoid_: calling the browser renderer "wasm"

**Host** (`native/host.zig`, terminal only):
Native terminal substrate — builds `IoSession`, selects AsciiRenderer facade arms. Not loopback web serving; that is **`web_host`**. Wasm has no `Host` type; the JS page is the substrate.
_Avoid_: folding `serve` / loopback into `Host`; "session" (that's the terminal substrate under it)

**web_host** (`src/web_host/`):
Loopback static server for the **web app shell** — routes, embedded page/JS/wasm, `host-config.json`, `POST /config.json`, `POST /current-file`. Desktop `-r web` and Android WebView both use this layer; desktop browser open stays in **`native/desktop_web.zig`** (`open_browser`), not inside `web_host`. A pointer write or forget the settings store refuses answers 500 with core's sentence in the body, one per cause: `SETTINGS_REFUSED_MSG` when the settings read was refused, `SETTINGS_WRITE_FAILED_MSG` when the settings write failed (the file is sound; the disk or the permission is not). A refused forget touched nothing, so it answers those as they stand; a refused save has already put the game file on disk, so it answers `WRITTEN_SETTINGS_REFUSED_MSG` / `WRITTEN_SETTINGS_WRITE_FAILED_MSG` (`src/core/flow/save.zig`), which say the game file was written, keep that cause's repair and never call the save the current file. The store's log line keeps the technical reason, and a store error maps to its refusal once (`forget_mod.refusalFor`), only for the two causes core knows (`System`, `WriteFailed`); any other store error is a failure carrying its name — answered with core's generic failure (`SAVE_FAILED_MSG` on a save, `FORGET_FAILED_MSG` on a forget) and no refusal header, since no settings repair is true of it, with its system message in the `X-Sudoku-Failure` header so the page hands core the reason and the one line core's flow (or the save's `writeFailed`) logs carries the cause; the host writes no line of its own for that event. The forget itself runs core's one order (`src/core/flow/forget.zig`): clear the pointer, then delete, so a refused clear leaves the save on disk and the session naming it; the host only supplies the delete. The answer names the refusal kind in the `X-Sudoku-Refusal` header on both arms, so the page hands core that reason and core words the outcome — the page never decides the flow's fate or words the refusal. A delete that fails after the clear answers `204` with core's one log line (the file and the reason), because the requested state was reached. A forget that failed without a refusal kind (a bare 500, a dropped connection) reaches core as `failed`: the startup flow logs the reason once and ends on that generic sentence. A healthy settings file leaves the status line to core's own text.
_Avoid_: duplicating menubar/DOM in native or Java; calling it `native/host`

### Platform thinness contract (all front-end entries)

Front-end layers are adapters. They do I/O, lifecycle, and presentation; shared seams own behavior.

| Concern | Authority | Front-end role | Never in front-end |
|---|---|---|---|
| Domain rules and state semantics | `src/core/engine/`, `src/core/board/`, shared codecs | submit commands, render returned state | reimplementing game behavior |
| Session semantics (save/open/restore/new, conflict rules) | shared policy modules + host/domain seams | issue intent requests, present user prompts/results | local policy forks in JS/Java/renderer |
| Startup behavior | `src/core/startup/policy.zig` + `src/core/flow/startup.zig` (`StartupFlow`) | read the current file, draw, ask, generate, forget the file when told | per-platform startup decision trees |
| Configuration meaning and persistence schema | `src/core/config.zig` + `src/core/config_table.zig` + `src/core/config_store.zig` + host persistence seam | draw Settings from core's config table; send `set_config` | parallel config schemas or defaults that override host contract |
| Cross-platform command availability semantics | engine/legend + shared contracts | wire controls to existing contracts | feature-specific rule variants per platform |
| Text the user sees (dialogs, status line, generation progress) | whoever implements the behaviour: core for engine, flows and generation (`src/core/`), the platform only for what it alone does | show core's text as-is; report a failure with a reason for the log | wording, fallback messages or raw error text for behaviour core owns; copies of core's formatters |

Rule: every supported front-end entry must remain transport-thin and behavior-consistent by consuming shared contracts, not redefining them.
Policy centralization is mandatory: in this shared-core multi-front-end architecture, front ends transport/render only; they do not fork rule decisions (persistence/autosave semantics, startup policy, or log filtering policy).
Dependency direction: no file-scope import under `src/core/` reaches `src/native/` — core is compiled by every front end, the native adapters by the desktop entry alone. A test that needs a native helper imports it inside its own `test { … }` block (`src/test/layering.zig` enforces the rule).
Text ownership follows the behaviour: if core implements it, core writes the words and adapters pass their technical reason to core for the log. A platform writes its own text only for something core does not handle (e.g. the web boot dialog when wasm fails to load). Either way, dialog and status text is full sentences. Generation is core behaviour on every platform: progress lines are core's `formatProgressEvent` text, native and web alike, and the web generating dialog's messages and method label come from core through `getGenText`.

### Policy authority map (core vs platform call sites)

Use this as a quick audit table when reviewing changes. Core owns policy; platform entries call into it.

| Policy | Core authority | Platform call sites |
|---|---|---|
| Command semantics + `Event` meaning | `src/core/command.zig`, `src/core/engine/game_engine.zig` | Native: `src/native/shell/shell.zig` (`engine.exec`). Web/Android: wasm API in `src/entry_wasm.zig`, called by `src/wasm/board.js`, `src/wasm/menus/{menu,file_menu}.js`. |
| Startup choreography (restore / new / idle, restore failure, solved restore, generation failure, refused forget) | `src/core/startup/policy.zig` (`evaluate`), `src/core/flow/startup.zig` (`StartupFlow`) | Native: `src/native/shell/shell.zig` (`runStartupFlow` → `runFlow`). Web/Android: `src/wasm/flows/startup.js` (`runStartupFlow`) with the platform's step handlers after `app_boot.js` wires the idle session. Host JSON carries config and `startup_save_path` only; `DELETE /current-file` forgets (optionally deletes) the host's current file, and core's `src/core/flow/forget.zig` owns the two writes' order and the outcome every front end reports. |
| Autosave trigger set (which commands autosave) | `src/core/file_policy.zig` (`commandTriggersAutoSave`), applied by `src/core/flow/autosave.zig` | Play, edit, settings and load commands: the core command flow (`src/core/flow/command.zig`) runs autosave after the command; native `runCommandFlow`, web `runBoardCommand` / `runSessionCommand` → wasm `commandStart`. |
| Overwrite/replace lane policy (`detached` vs `continuation`) | `src/core/file_policy.zig`; state in `src/core/flow/file_session.zig` (`FileSession`) | Core records each load inside the command (`FileSession.noteLoad` for New/Open/Import/Paste). Native and web/Android run New/Open/Import/Paste through the core command flow (`open`, `import_puzzle`, `paste_puzzle`, `generate_game` steps); no adapter or host-side context. |
| Save / Save As / autosave choreography (name the target: typed path, else current file, else the platform default → write without `replace` → on `exists` reissue or ask → status; Save refused while Auto Save is on; Android "Can't save" ask (`taken`) → `reclaim_file` / `save_as`) | `src/core/flow/{step,save,autosave}.zig` (`Step` / `Input`); Save / Save As run inside `CommandFlow` | Native: `src/native/shell/shell.zig` (`runCommandFlow` → `runFlow`), file steps in `src/native/shell/storage.zig` (`Storage`). Web/Android: `src/wasm/flows/step_runner.js` (`runCommand`) with the handlers in `web_steps.js` / `android_steps.js`. Fixed-file writes answer `exists`; pickers own their own overwrite question. |
| Export / Copy (puzzle to a file or clipboard, default export name, status text) | `src/core/flow/export.zig` (`ExportFlow` → `export_puzzle` / `copy_puzzle`), run inside `CommandFlow` | Native: `src/native/shell/shell.zig` (`runCommandFlow`; Copy prints the puzzle). Web/Android: `file_menu.js` Export and `menu.js` `handleCopyPuzzle` via `runCommand`. |
| Config fields, labels, values and persistence (`set_config` checked against the config table; which commands persist; the `config.json` body) | `src/core/config.zig`, `src/core/config_table.zig`, `src/core/config_store.zig`, `src/core/flow/config.zig` (`ConfigFlow` → `persist_config`, run as a phase of `src/core/flow/command.zig` `CommandFlow`) | Native: Menu → Settings drawn from the table (`src/native/ascii/renderer.zig`); `src/native/shell/shell.zig` (`runCommandFlow` → `runFlow`) → `src/native/shell/storage.zig` (`Storage.persistConfig` → `config_store.save`). Web/Android: File → Settings generated from `getConfigTable` (`src/wasm/menus/settings.js`); the shared `persistConfig` handler (`src/wasm/flows/steps.js`) posts core's body as-is through `host_api.js`; `src/web_host/mod.zig` saves via `config_store`. |
| Save format (SUD0 codec) | `src/core/engine/game_engine.zig` (+ wasm export surface in `src/entry_wasm.zig`) | Native: `src/native/shell/storage.zig` (`Storage.saveGame` for Save, Save As and autosave, `open` for Open) via `FileTransport`. Web/Android: wasm `toSaveFormat` out; picked bytes in through `flowRead`. |
| Log-level filtering policy | `src/core/logger.zig` (`shouldEmit`: `min_level`, and debug only for a debug build — on wasm the host's build mode) + startup/config wiring | Native: CLI/startup + engine config updates. Web/Android: core's wasm lines reach `client_log.js` through the `sudoku_log` import; JS lines ask core (`logEnabled`); both go to the console and `/client-log` (`src/web_host/mod.zig`, terminal or logcat). |

Startup outcomes, the same on every platform: a failed restore shows the idle board, asks "The file {file} could not be restored. Do you want to delete it?" (Delete / Keep) and always forgets the current file; a forget the settings store refuses leaves the save on disk, ends startup on core's sentence (`SETTINGS_REFUSED_MSG` or `SETTINGS_WRITE_FAILED_MSG`) and shows it as a status line on the terminal; a restored solved game asks "Puzzle solved" (New game / Keep), and New game generates at the saved difficulty; a generated game (from New game or Auto New) is written through the autosave lane as soon as its board is acknowledged when Auto Save is on — the restored file silently, a detached remembered or default file after its replace question — and the write's outcome is core's sentence (`SAVED_TO_FMT`, or `WRITE_CANCELLED_MSG` when the player declines), so the next launch restores the new game; with Auto Save off nothing is written and the new game stays detached; a failed generation shows the idle board then the error; a cancelled one goes straight to idle.

**Desktop web entry** (`native/desktop_web.zig`):
Wires **`web_host.runWithHostConfig`**, fatal bind errors, and **`whenHostReady`** → **`open_browser`**. Called from `main` when `-r web`.
_Avoid_: loopback or embed logic here; folding terminal `Host` into this module

**Desktop terminal entry** (`native/desktop_terminal.zig`):
Wires **`Host`**, renderer facade, and **`Sudoku`** play loop. Called from `main` for non-web renderers.
_Avoid_: web_host or browser open here

**Android platform entry** (`src/android/`, issue #64):
Minimal Java/DEX + JNI (`jni_host.zig`) — package **`com.wigzell.sudoku_zig`**, `MainActivity`, WebView, permissions, cleartext localhost. Its boot reads Config through core's startup seam, the one the desktop entry uses: a refused settings read starts no server and records the failure, so nothing is served from a file nobody could read. A refused boot has a sentence, and it is core's (`src/core/startup/config.zig` `ANDROID_SETTINGS_REFUSED_MSG`: clear the app's data in the Android Settings app); one JNI accessor returns it and an empty string when startup did not fail, and `MainActivity` shows it on the boot-failure page and in the toast, keeping its own WebView advice only for the failures core did not word. Starts **`web_host`** on a background thread; **`loadUrl`** when the port is bound. Launch: a splash stays up until the page reports boot-ready (at least 2 s). From Android 12 the window draws its own splash, because the system splash appears only for launcher launches (not a shell or sideload start), and keeps the system splash on top when there is one; before Android 12 the window's draws are held so the theme's starting window stays; the system bars stay dark until the splash is gone, then take the theme (`setSystemBars` calls are held until then).
_Avoid_: `android/shell` JS, Gradle app layer (default path), EGL UI in the same entry

**FileTransport** (`native/shell/file_transport.zig`, native arm):
Fn-pointer vtable for file read/write/delete/resolve. **Owned by native `Storage`** (held by `Sudoku`) — not by `GameEngine`. The wasm path passes opaque bytes instead (`toSaveFormat` out, `flowRead` in); no wasm transport arm. The delete goes through this arm, so a run with no settings location (`ConfigPersist` null) still deletes the file a forget asks for; a file already gone is success, and each delete arm (this one and the host's) says so in one `expected:` line, because core's forget does not add a second.
_Avoid_: "transport" alone, io (the point is GameEngine carries none)

**Config** (`config.zig`):
The player's configuration: difficulty, log level, theme, show region, show pencil marks, warn solvability, auto restore, auto new, auto save, auto pencil, plus a `renderers` section (CLI per run, native only, never saved). Stored in `config.json` as `{"config": …, "current_file": …}`. Startup: `config.json` → CLI overrides → save, on `Config.default()` only when there is no file yet (one info line); a file that exists but cannot be read, does not parse, or holds a value the config table rejects is refused with `Error.System` and one log line naming the reason (`config_store`), never replaced by the defaults; a write the system refuses (a full disk, a folder this user may not write) answers `Error.WriteFailed`, with its own one line, so no caller reports it as a file to repair. Held beside the engine, like `FileSession`; changed only by `set_config`. Not puzzle cells or undo history; not in `Legend`, `State`, or SUD0.
_Avoid_: "settings" or "prefs" for Config or its fields; folding Config into Legend or save files; JS boot defaults that override host-resolved config

**Settings**:
The menu where the player edits Config (terminal Menu → Settings, web File → Settings). It shows every Config field; other menus may repeat a field as an extra (View → Show Region, File → Auto Save). Terminal: it ends with the Menu's `Enter) Back` row and a bare Enter leaves the menu, as does a bare Enter in a setting's choice list (which changes nothing); the web dialog is a DOM dialog with its own close control.
`always_replace` ("Always Replace Default File", on by default): a write that would ask "Replace file?" goes straight through when the file the player sees is the app's own default file (`DEFAULT_SAVE_FILE` in the default folder; on web, a file with that name). Any other file, and Save As, still ask; off asks as before.
_Avoid_: Settings as a name for the data

**Config table**:
Core's read-only list of Config fields, one row each: label, kind (on/off or fixed choices) and choices (`config_table.zig`). Every Settings menu is drawn from it (the page gets it once at boot through `getConfigTable`); its labels are the only labels a field has. `set_config { field, value }` and every Config read (`config.json`, host config, CLI choices) are checked against it, so only the values Settings offers are accepted. Adding a field touches only `Config` and the table in production code (tests that spell out the whole config JSON list it too); test builds carry one (`test_probe`) to prove it.
_Avoid_: per-front-end field lists or labels

**State**:
Board (flat 81 incl. given bits) + mutation history + the one bookmark. No I/O. The unit the SUD0 codec and wasm boundary deal in. `GameEngine` wraps `State`; Config is held beside it and the engine is given the fields it plays by.
_Avoid_: Engine (engine is a runtime object)

### WASM Wire (`wasm/wire.zig`, `wasm/boundary.zig`, `entry_wasm.zig`)

**Config JSON**:
The Config on the wire, in the same shape as `config.json`'s `config` object: bools, choices by name (`"easy"`, `"info"`, `"dark"`). `getConfig()`, the host config, `persist_config` and `bootstrapHostConfig` all use it; `renderers` stays off the wire.
_Avoid_: passing puzzle bytes across the boundary; numeric choice values; per-field wire structs

**GameSnapshot**:
JSON-serializable display twin of the **Frame** (`GameSnapshot.fromFrame`) — per-cell `value`, `given`, `conflict`, `clearable`, `fillable`, `marks`; `is_pencil`, `marks_visible`, `selected` (`{row, col}` or null) and `region` (cell indices or null). A cell's `marks` are the ones `Frame.drawnMarks()` draws there, already 0 for a cell that draws none. Returned by `getState()` and embedded in successful `exec` responses. DOM shell renders from this shape.
_Avoid_: duplicating SaveFormat fields in JS; a page that re-derives which cells show marks

**entry_wasm**:
Second entry point (not `entry_native.zig`). Exports structured API: `init`, `exec`, `getLegend`, `getConfig`, `getConfigTable`, `getState`, `toSaveFormat`, `toPuzzle`, and the core flow (`commandStart` / `flowNext` / `flowRead`, and `flowFail` when the web side cannot carry a flow on). JSON strings in linear memory (NUL-terminated); SUD0 bytes for save/load. Contract tested by `glue.test.mjs`.
_Avoid_: `step(line)`, `page_bytes_out`, or other REPL imports (removed — see ADR-0010)

**glue.js**:
Thin loader/instantiator — marshals JSON and byte buffers across the wasm export table. Shared by the served page and node contract tests.
_Avoid_: embedding game rules or SaveFormat parsing

### Sandcastle (issue → branch)

The words the run harness, the issue bodies and ADR-0022 use. They describe how work is carried out; none of them names app behaviour.

**Project config**:
The facts a project hands the harness — gate command, standards file and section, tracker readiness label, agent model, paths, docs — as a typed `ProjectConfig`. Generic harness modules take it as a value and never name a repository; the project adapter (`.sandcastle/project.mts`) and the entry (`main.mts`) are the only places that know which project this is.
_Avoid_: harness settings, env config (it is a value passed in, not ambient state)

**Tracker**:
The issue tracker — GitHub (`mwigzell/sudoku-zig`) — and the only issue surface. Read and written through `gh` by the run host and the human's accept command; never a local file.
_Avoid_: a local issue list, a `.scratch` ledger

**Run**:
One sandcastle execution aimed at one issue: one branch, one worktree, one run directory, one tick ledger. A repository holds one unaccepted run at a time; aiming at the same issue continues it.
_Avoid_: job, session (see **Agent session**)

**Run host**:
The harness process on the developer's machine (`.sandcastle/main.mts` → `loop.mts`), outside the agent's sandbox. It runs the loop, inspects the branch's commits, reads the verdicts, runs `gh`, writes the tracker, and decides pass or stop from a verdict.
_Avoid_: host (that is the app's platform entry, `src/native/host.zig`), orchestrator

**Agent session**:
One fresh agent process inside the sandbox — an **implementer** or a **reviewer**. It writes only its commit (implementer) or its verdict file (reviewer); it has no tracker write path.
_Avoid_: worker (the model's role name, not the actor), run

**Implementer**:
The agent session that performs one issue step: red test, green, verify, docs, one commit.
_Avoid_: coder, author

**Reviewer**:
The agent session that tries to falsify one issue step and writes `.sandcastle/verdict.json`. It may not commit and may not write the tracker; its verdict is evidence, not a decision.
_Avoid_: judge (the host decides from the verdict)

**Issue step**:
One `- [ ]` checkbox under an issue's `## Steps` — the unit a run executes, an implementer performs and a reviewer judges. Always qualify it as an issue step in harness prose.
_Avoid_: bare "step" in harness prose; that is a **Step** (flow step) in `src/core/flow/`. Write **flow step** when the core one is meant.

**Acceptance criterion**:
One `- [ ]` under an issue's `## Acceptance criteria`. The whole-branch review judges every one with evidence; the run host ticks the ones it proved.
_Avoid_: AC as a synonym for an issue step

**Verdict**:
A reviewer's structured answer — one issue step's verdict, or the whole-branch acceptance-criteria matrix — written to `.sandcastle/verdict.json` and copied into the run directory. The host decides pass or stop from it; the reviewer does not.
_Avoid_: decision, approval

**Tick**:
The run host's edit that flips one checkbox in the issue body (an issue step or an acceptance criterion). Every tick is recorded in the run's ledger so a drop can take back exactly those it wrote.
_Avoid_: marking done, closing (closing is accept)

**Parity**:
The check that compares the front ends against each other on the same scenarios. It observes shared contracts: a `CommandTag`, a flow `Step` kind, a fixture `expect` field, a runner step. It does not observe adapter classification: each adapter decides the `SaveTarget` and its `Folder` in its own terms (native path compare, web `folderOf`, Android `boundKind`), so `Folder` is not a parity-checked value. Each adapter's classification is proved in that adapter's own tests (Zig, JS fakes, Android scenarios); core proves what it does with each `Folder`.
_Avoid_: expecting parity to prove `Folder` or `SaveTarget` classification

**Parity window**:
A step-scoped, issue-declared period in which `verify` runs with `-Dparity=off`, because the first arm of a change to a parity-observed contract is red even when correct, so a cross-arm change cannot be green arm by arm. A windowed step is handed `zig build verify -Dparity=off -Dparity-off-issue=<N>`; every later step and the whole-branch review run plain `zig build verify`, the proof parity is back on. See `docs/agents/sandcastle.md` ("The parity window"). It names an open issue, ends at the first post-window issue step (plain verify), and the whole-branch review runs plain verify too and must prove parity restored — it is recorded in ADR-0022.
_Avoid_: turning parity off without a declared window

**Run record**:
The copy accepting a run leaves beside its issue, under `.scratch/sudoku/issues/<number>-<slug>/`: the step verdicts, the whole-branch matrix and standards lens, the shotgun count, and a README naming the branch, its commits, the judged criteria and the concerns not fixed. It exists because the run directory is gitignored and would not survive a clone; accept commits it on the accepted branch.
_Avoid_: run log (that stays in `.sandcastle/logs/<stamp>/`)

**Accept / Drop**:
The human's decision on a finished run: accept merges the run branch, files its record and closes the issue; drop reverts the run's ticks and deletes its commits. The agent never runs either.
_Avoid_: the agent accepting, ticking acceptance criteria or closing the issue

**Human** (the owner):
The person who decides accept or drop, triages issues, can stop a run at any moment, and is the only actor who may commission or settle one. Not an agent session or the model's role.
_Avoid_: "the user" (ambiguous with the player)

## Architectural Decisions

See `docs/adr/` for numbered ADRs as cross-cutting decisions are recorded (e.g., ADR-0010 structured wasm boundary, ADR-0011 layer ownership, ADR-0014 persistent settings and in-app editing, ADR-0013 Android entry options, ADR-0019 core owns the selection and the frame, ADR-0023 core owns the status line).
