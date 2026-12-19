# Flow steps

The operations a core flow asks a platform to do. The rules for steps are ADR-0016 and ADR-0017; the code definition is `Step` in `src/core/flow/step.zig`. The terms **Flow**, **Step** and **Answer** are defined in `CONTEXT.md`. How a command runs through a flow on each front end, with diagrams, is `docs/command-flow.md`. How a platform carries a step out (the step handler and the step table) is `docs/step-handler.md`.

| Step | The platform… |
|---|---|
| `resolve_default_target` | names the default file |
| `prompt_message` | shows a typed message (information, warning, error) with its title, text and buttons; answers the index of the button pressed (ADR-0017) |
| `save` | writes the saved game to the current file's handle once (web/Android: else a picker) |
| `save_as` | writes the saved game to a file the player picks, suggesting the given name (native: the typed path) |
| `autosave` | writes the saved game to the bound or default file, never through a picker |
| `export_puzzle` | writes the puzzle to a file; the current file is unchanged |
| `reclaim_file` | Android: lets the player pick a file this install may not write (an earlier install wrote it, or its permission is gone), and writes the saved game there |
| `copy_puzzle` | copies the puzzle to the clipboard (native: prints it) |
| `paste_puzzle` | reads the puzzle from the clipboard |
| `restore` | startup: reads the saved game to restore |
| `open` | lets the player choose a saved game (native: reads the typed path) |
| `import_puzzle` | lets the player choose a puzzle file (native: reads the typed path) |
| `show_game` | draws the game with a status line |
| `generate_game` | generates a puzzle at the given difficulty |
| `forget_locator` | stops restoring the file at startup, deleting it when told; core clears the pointer before it deletes; answered with `forgot` |
| `persist_config` | stores the Config in `config.json` |
| `show_status`, `done` | ends the flow |

`save`, `save_as` and `autosave` carry `replace`: a handler writing a fixed file (native path, host default file, the handle's file) answers `exists` without writing when the file is there and `replace` is false; core then reissues with `replace` or asks "Replace file?" first, per the **Lane**. A picker never answers `exists`. A step a platform never receives (e.g. `reclaim_file` on native and web) answers failed with a reason for the log.
