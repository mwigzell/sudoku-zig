# How a command runs: engine, flow, adapter

The skeleton every front end shares. Read this before touching a flow, a step or an adapter. Terms **Flow**, **Step** and **Answer** are in `CONTEXT.md`; the step list is `docs/flow-steps.md`; the rules are ADR-0016 and ADR-0017.

Every claim below was read from the code at the path given. Anything not read is under "Not covered".

## The pieces

| Piece | What it is | Where |
|---|---|---|
| **Command** | What the player asked for: a `CommandTag` plus its data. | `src/core/command.zig` |
| **Engine** | Applies a board command to the game and returns an **Event**. Does no I/O. | `src/core/engine/game_engine.zig` (`exec`) |
| **Event** | The engine's result: `ok` (board view, status text, `is_quit`, `just_won`) or `error_msg`. | `src/core/event.zig` |
| **Flow** | A state machine in core that a command starts. It issues **Steps**; the adapter does each step's platform work and answers with an **Input**. | `src/core/flow/` |
| **Adapter** | A front end's I/O: input, drawing, files, pickers. Holds no policy. | `src/native/`, `src/wasm/`, `src/android/` |

Two kinds of command, by how they run (the owner's words: *board* commands and *menu* commands):

- **Board commands** (`fill`, `clear`, `undo`, `hint`, `select`, ...) go straight to the engine inside the flow.
- **Menu commands** (`new`, `open`, `import`, `paste`, `save`, `save_as`, `export`, `copy`, `set_config`) need something from the platform, so the flow issues steps first. `set_config` is the exception that asks the platform for nothing.

`CommandFlow.gather` (`src/core/flow/command.zig`) is the fork: menu commands get their step, and every other command takes `else => self.show(self.engine.exec(self.cmd))`.

## One command, end to end

The flow lives in core and keeps its own phase between calls. The adapter never sees the phase; it only sees the next Step.

```mermaid
%%{init: {"theme": "neutral", "themeVariables": {"signalColor": "#ffffff", "signalTextColor": "#ffffff", "textColor": "#ffffff", "labelTextColor": "#ffffff", "loopTextColor": "#ffffff", "noteTextColor": "#ffffff", "actorTextColor": "#000000"}}}%%
sequenceDiagram
    participant P as Player
    participant A as Adapter
    participant F as CommandFlow (core)
    participant E as Engine (core)

    P->>A: action (key, tap, menu pick)
    A->>F: command (CommandFlow.init, next(.start))
    alt board command
        F->>E: exec(command)
        E-->>F: Event (board view, status)
        F-->>A: Step show_game (board snapshot + status)
    else menu command
        F-->>A: Step open / import_puzzle / generate_game / save ...
        A->>A: platform work (picker, file, clipboard, generate)
        A->>F: Input read / wrote / generated ...
        F->>E: load or write on the engine
        F-->>A: Step show_game
    end
    A->>A: draw the board
    A->>F: Input ack
    F-->>A: Steps persist_config, autosave (only when they apply)
    A->>F: Inputs (wrote, persisted ...)
    F-->>A: Step done
    P->>A: next action
```

After a board command's `show_game`, the flow continues: **persist** the config (`ConfigFlow`), then **autosave** (`AutosaveFlow.afterCommand`), then `done`. A `prompt_message` step can appear at several points (the win dialog, a replace question, an error); the answer is `Input.pressed` with the button index.

The Event is still the engine's result and still carries the board; the flow wraps it into the `show_game` step through `CommandFlow.show`.

## Native

The native shell asks a renderer for a command, then runs a flow, in a loop.

```mermaid
%%{init: {"theme": "neutral"}}%%
flowchart TD
    T["turn()  (src/native/shell/shell.zig)"] --> L["legend from engine"]
    L --> G["renderer.getCommandInput(legend names, cfg)"]
    G --> R["ParseCommandResult"]
    R --> H{"handleResult"}
    H -- ".quit" --> Q["engine.exec(.quit) -> Event is_quit=true"]
    Q --> HE["handleEvent: is_quit ends the loop"]
    H -- "any other command" --> RF["runCommandFlow(cmd)"]
    RF --> RUN["runFlow: Step -> platform work -> Input -> next(Input) ..."]
    RUN --> SG["show_game step: renderer.render(snapshot), legend drawn from the snapshot"]
    SG --> T
```

- The command arrives as the **answer to core's request for input** (`getCommandInput`), not as an event pushed at core.
- `quit` is intercepted in `handleResult` before `runCommandFlow`, so core's flow never sees it. Its result, `Event.ok.is_quit`, is read only here, and it ends the loop. This is a native-only mechanism: the browser has no quit and Android has no quit.
- `runFlow` maps each Step to platform work (`prompt_message` -> `renderer.promptMessage`, `save` -> `storage.saveGame`, `open` -> a typed path, `show_game` -> `showStep`).

## Web

The page starts the same flow through the wasm boundary and drives the step loop in JS.

```mermaid
%%{init: {"theme": "neutral"}}%%
flowchart TD
    A["page action (key, menu, button)"] --> RC["runCommand(game, action, handlers, onShown)  step_runner.js"]
    RC --> CS["game.commandStart(action)  entry_wasm.zig"]
    CS --> S1["first Step as JSON"]
    S1 --> SW["stepThrough: switch on step.step"]
    SW --> H["handler does the platform work (web_steps.js / android_steps.js)"]
    H --> FN["game.flowNext({input ...})"]
    FN --> S2["next Step as JSON"]
    S2 --> SW
    SW -- "show_game" --> DR["handlers.showGame -> renderBoard; flowNext({input: ack})"]
    SW -- "done / show_status" --> END["flow ends"]
```

- `commandStart` builds a `CommandFlow` and keeps it as the one active flow; `flowNext` feeds it the answer and returns the next Step (`src/entry_wasm.zig`).
- Flows run one at a time per game (`enqueueFlow`).
- Startup uses the same shape: `flowStart` builds a `StartupFlow`.
- The engine's own `exec` is also exported, returning the raw Event JSON. The page's play path does not use it: board keys go through `runBoardCommand` -> `runCommand`.
- `prompt_message` steps are drawn by one generic dialog (`src/wasm/dialogs/prompt_dialog.js`, reached from `steps.js`), whichever step caused them.

## Android

Android runs the web page. Its flow is the web flow above.

```mermaid
%%{init: {"theme": "neutral"}}%%
flowchart LR
    subgraph Page["WebView page (wasm + JS)"]
      AS["android_steps.js handlers"] --> AB["window.AndroidFileBridge  (android_bridge.js)"]
    end
    AB --> JB["__SudokuAndroidBridge  (@JavascriptInterface methods)"]
    subgraph Java["MainActivity.java"]
      JB --> M["save, saveAs, autosave, open, importPuzzle, reclaimFile ..."]
      M --> PK["file picker / content resolver"]
      ON["onCreate"]
    end
    ON -.-> HOST["Zig host (web_host) serves the page, started by JniHost.startHost"]
```

- Only the **platform side of the step handlers** differs: `android_steps.js` calls the bridge instead of the browser.
- The bridge is registered once, `webView.addJavascriptInterface(new AndroidFileBridge(), "__SudokuAndroidBridge")` (`MainActivity.java:139`). Each `@JavascriptInterface` method on `AndroidFileBridge` is a callback that answers one kind of step and returns a `BridgeResult` as JSON.
- `JniHost` natives start and stop the host and report boot state. None of them touches the game.
- Java holds no flow logic.

## What is not a command

These reach no flow, and this is why they are not in parity:

- **Native quit.** The renderer answers `getCommandInput` with `.quit`; the shell ends the loop. Web and Android have no counterpart.
- **Android Back.** An Android key. Core has no Back command. The activity sends it to the page (`sendBackToPage` -> `window.__sudokuBack`), which closes an open dialog or menu; otherwise Java calls `super.onBackPressed()`.

## Where the tests sit

- Core flows: unit tests beside each flow in `src/core/flow/`.
- Cross-front-end parity (native, web, Android run the same scenarios and compare step transcripts): `docs/parity-matrix.md`.
- Native end to end by typed input: `src/test/slow/core_e2e.zig` (`zig build verify-slow`).
- Android device scenarios: `src/android/test/FileBridgeTest.java`.

## Not covered (unverified)

- How `StartupFlow` orders restore, new game and idle; read only its header comment.
- The bodies of the individual `AndroidFileBridge` methods.
- The JNI registration code beyond `JniHost`'s method signatures.
- How a new kind of input that no command starts (for example a platform-raised event) would enter a flow. Nothing in the code does this today.
