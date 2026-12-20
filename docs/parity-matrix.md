# Cross-front-end parity matrix

Native, web and Android drive core's flows through different adapters, but must issue and answer the same steps and end in the same state. Every scenario in `src/test/fixtures/parity_scenarios.json` runs through each front end's real entry points:

- **Native:** `src/test/parity/native.zig` drives `Sudoku` (`runStartupFlow`, then `turn()` per step) with a scripted renderer and `MemoryTransport`. The shell's `step_observer` records every step core issues and the answer it gets, and the run writes them as transcripts to `.zig-cache/parity/native.json`.
- **Web and Android:** `src/wasm/flows/parity.test.mjs` drives the real wasm through `startup.js`, `board.js`, `menu.js`, `file_menu.js`, `region.js`, `marks.js`, `theme.js` and `settings.js`, with the browser's step handlers (`web_steps.js`) over fake pickers and host, and Android's (`android_steps.js`) over a fake Java file bridge. It records the same transcript and compares it with native's, field for field. A scenario that native does not run is compared between web and Android.

Core's sentences are never copied into the fixture: the transcripts compare the text core issued on each front end.

`zig build glue` runs the native tests first, then the JS runner. `zig build parity` (part of `zig build verify`) fails when a scenario is missing from this table, a `not_on` entry gives no reason, or a skip names no open issue.

Inside a declared parity window (`zig build verify -Dparity=off -Dparity-off-issue=N`, ADR-0022 §3) the drift check is omitted and both runners stop before reading the fixture: each logs `expected: parity off (#N)` — the native one to the host log, the JS one to the console — so a run that proved nothing never reads as one that proved parity. The drift check also fails when a runner stops accepting that window, or stops saying so.

## Transcript

Each event is one step core issued, with the fields that matter for it, and the platform's answer:

| Step | Recorded |
|---|---|
| `prompt_message` | `type`, `title`, `text`, `buttons`, `dismiss`; the button `pressed` |
| `save`, `autosave` | `name`, `replace`; `wrote` (`ok` with the file's name, `exists`, `cancelled`, `taken`, `failed`) |
| `save_as` | `replace`; the answer (the picked name differs by platform until it is written) |
| `export_puzzle` | `name`; the answer |
| `show_game` | status text, the file core names, `loaded` |
| `generate_game` | difficulty; `generated` (`line`, `cancelled`, `failed`) |
| `generated_ready` | `enabled`, the Generating dialog's lit buttons by label; the button `pressed` (Retry, Continue) |
| `open`, `import_puzzle`, `paste_puzzle`, `restore` | `read` (`file`, `cancelled`, `failed`) |
| `forget_locator` | `delete` |
| `show_status` | `text` |

The final state is the board's cells and givens, whether Undo, Redo and Rewind are offered, the session's file, the status bar, the selected cell, the shaded region and the hilighted cells the board is drawn with, and every setting. Native reads the selection and region from the last frame the terminal drew; web and Android from the snapshot the page draws.

## Expectations

Each scenario's `expect` is checked on every front end that runs it, on top of the transcript comparison:

| Field | Meaning |
|---|---|
| `questions` | Prompts with more than one button, and each `generated_ready` offer. |
| `errors` | Prompts with one button. |
| `solved_after_startup` | Board solved once the startup flow finished. |
| `written` | Player files written, in order, by bare name. |
| `forget` | What the one forget step answered: `forgotten`, `refused:<reason>`, or `failed`. |
| `settings` | Stored settings fields after the steps. |
| `legend` | Whether Undo, Redo and Rewind are offered after the steps. |
| `probes` | Cell value and given flag after the steps. |
| `selected` | The cell drawn as selected after the steps. |
| `nothing_selected` | No cell is drawn as selected after the steps. |

## Completeness

- Native fails when a `Command` reaches no scenario; `flowless_commands` lists those that never reach core, with the reason.
- The JS runner fails when a front end receives no scenario's step of some kind core can issue, unless `steps_not_received` lists that kind for that front end with the reason; a listed kind the front end does receive fails as stale. It also fails when no scenario shows an information, warning or error prompt.
- A front end a scenario cannot reach is named in `not_on` with the reason.

## Scenarios

| Scenario | What it shows | Runs on | Not on |
|---|---|---|---|
| `restore_solved_keep` | With Auto Save on, restoring a solved game and keeping it continues the file: the next autosave writes it without asking. | native, web, android | — |
| `restore_solved_new_game` | With Auto Save on, restoring a solved game and starting a new one writes the new game to that file before the first move, so the next launch no longer offers the solved game. | native, web, android | — |
| `auto_save_toggle_then_autosave` | Turning Auto Save on persists the setting; the next move writes the default file without asking and makes it the current file. | native, web, android | — |
| `restore_unsolved_moves` | Restoring an unfinished game brings back the player's moves and their undo history without asking. | native, web, android | — |
| `autosave_then_relaunch_restores_moves` | Moves autosaved with Auto Save on come back on the next launch: givens stay givens, the player's moves stay moves, an undone move stays undone, and both Undo and Redo are still offered. | native, web, android | — |
| `history_branch_discards_redo` | A move after Undo discards the undone branch: Redo is no longer offered and the undone move stays gone. | native, web, android | — |
| `bookmark_rewind_then_undo_below` | A fill puts the bookmark at move 1, two more fills leave it behind the pointer, and Rewind returns the board to the bookmarked move and reports it; the next Undo steps below the bookmark, which forgets it, so Rewind is no longer offered while Redo still is. | native, web, android | — |
| `relaunch_restores_the_bookmark_and_rewind` | A bookmark autosaved with Auto Save on comes back on the next launch: Rewind is offered again and returns the board to the bookmarked move. | native, web, android | — |
| `paste_valid_resets_history` | Pasting a valid puzzle replaces the board with new givens and clears undo history. | native, web, android | — |
| `paste_invalid_keeps_board` | Pasting an invalid line shows an error and leaves the board and undo history as they were. | native, web, android | — |
| `settings_change_does_not_autosave` | With Auto Save on, View and Settings changes persist the settings but never write the game file. | native, web, android | — |
| `auto_pencil_setting_turns_on` | Auto Pencil turns on through Settings and the stored value follows. | native, web, android | — |
| `auto_pencil_setting_turns_off` | Auto Pencil turns off again through Settings and the stored value follows. | native, web, android | — |
| `auto_pencil_draws_candidates` | With Auto Pencil and Pencil on, a fill draws the board's candidates for the cell's peers and none for the filled cell itself. | native, web, android | — |
| `auto_pencil_undo_and_off_clear_marks` | Undoing the fill and turning Auto Pencil off leaves no drawn marks; the steps walked are proven by the transcript. | native, web, android | — |
| `pencil_mark_replaces_digit_undo_restores` | In Pencil mode a digit on the player's digit replaces it with that mark and autosaves; Undo puts the digit back without the mark. | native, web, android | — |
| `pencil_command_toggles_mark` | The pencil command toggles one mark on and off in an empty cell; each toggle autosaves. | native | web: The page marks a cell through Pencil mode and a digit; it sends no pencil command.; android: The page marks a cell through Pencil mode and a digit; it sends no pencil command. |
| `pencil_mode_digit_marks_cell` | In Pencil mode a digit toggles that mark instead of filling the cell; each mark autosaves, the mode toggle does not. | native, web, android | — |
| `mark_undo_redo` | Each mark is one Undo and Redo step: undoing two marks removes both, and Redo brings back the first; each autosaves. | native, web, android | — |
| `fill_clears_peer_marks` | A fill replaces the cell's marks and removes its digit's marks from the cell's row, column and box; marks elsewhere stay. | native, web, android | — |
| `fill_undo_restores_marks` | Undo of a fill that cleared marks puts back the cell's own marks and its row, column and box marks. | native, web, android | — |
| `solve_clears_marks` | Solve fills every empty cell and clears every mark, as player fills would. | native, web, android | — |
| `solve_undo_restores_marks` | Undo of a Solve empties the cells it filled and puts back the marks it cleared. | native, web, android | — |
| `hint_leaves_marks` | A hint on a marked cell leaves its marks as they were. | native, web, android | — |
| `select_deselect_writes_the_game` | Selecting and deselecting a cell runs through core and writes the game file each time, with Auto Save on, because the saved game holds the selection. | native, web, android | — |
| `fill_selects_cell_and_shades_region` | A fill selects its cell; with Show Region on, its row, column and box are shaded. | native, web, android | — |
| `hilight_digit_marks_every_cell_holding_it` | Hilight Digit on a placed digit marks every cell holding it and selects nothing; an empty cell hilights nothing. | native, web, android | — |
| `hilight_digit_clears_on_select_and_on_clear` | Selecting a cell drops the hilight; a press on nothing drops one too. | native, web, android | — |
| `press_ends_hilight_before_it_selects` | With a hilight on, a press on a cell only ends the hilight and selects nothing; the next press on that cell selects it, and a press on the selected cell deselects it. | native, web, android | — |
| `mark_selects_cell` | In Pencil mode a digit selects the cell it marks. | native, web, android | — |
| `undo_redo_select_cell_they_change` | Undo and Redo of a move select the cell they change, wherever the selection was. | native, web, android | — |
| `hint_leaves_selection` | A board-wide hint leaves the selected cell selected. | native, web, android | — |
| `solve_and_its_undo_leave_selection` | Solve and the Undo of a Solve leave the selected cell selected. | native, web, android | — |
| `refused_move_leaves_selection` | A move refused on a given shows core's error and leaves the selection where it was. | native, web, android | — |
| `paste_drops_selection` | Pasting a puzzle loads a new game with nothing selected. | native, web, android | — |
| `open_restores_selection` | Opening a saved game restores the selection the save was left with. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `restore_keeps_pencil_and_selection` | A relaunch restores the Pencil switch and the selected cell, so the saved view comes back whole. | native, web, android | — |
| `relaunch_restores_marks_and_their_undo` | Marks autosaved with Auto Save on come back on the next launch, and undoing a fill made before it puts back the marks the fill cleared. | native, web, android | — |
| `clear_removes_marks` | Clear on an empty cell with marks removes them all and autosaves. | native, web, android | — |
| `hint_reports_and_autosaves` | A hint shows its text in the status line, leaves the hinted cell empty, and autosaves like any other command. | native, web, android | — |
| `solve_then_rejected_fill` | Solve fills the board, reports the win and autosaves; a move on a given cell is then rejected with an error and changes and writes nothing. | native, web, android | — |
| `open_then_move_continues_file` | Opening a saved game with Auto Save on writes nothing at load; the next move continues that file without asking. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `web_open_binds_nothing` | On the web, Opening a saved game binds no file: the game is written to the default file at load, and the next move writes it again. | web | native: Native Open binds the opened file.; android: Android Open binds the opened file. |
| `web_save_as_binds_nothing` | On the web, Save As writes the player's file once and binds nothing: the next Save writes the default file. | web | native: Native Save As binds the saved file.; android: Android Save As binds the saved file. |
| `import_starts_unsaved_game` | Importing a puzzle file with Auto Save on makes its line the givens and writes the game to the default file. | native, web, android | — |
| `import_over_restored_file_unbinds_it` | With Auto Save on, importing a puzzle over a restored game leaves that file alone and writes the imported game to the default file. | native, web, android | — |
| `paste_over_restored_file_unbinds_it` | With Auto Save on, pasting a puzzle over a restored game leaves that file alone and writes the pasted game to the default file. | native, web, android | — |
| `import_invalid_keeps_board` | Importing a file that is not a puzzle shows one error and leaves the board and its history alone. | native, web, android | — |
| `save_names_default_then_continues` | With Auto Save off, the first Save names the default file and writes it without asking; the next Save continues that file. | native, web, android | — |
| `copy_reports_and_writes_nothing` | Copy hands the puzzle over, reports it, and writes no file even with Auto Save on. | native, web, android | — |
| `new_after_open_asks_before_replacing` | New after Open replaces the board and detaches the opened file: the next autosave asks before overwriting it. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `export_names_default_and_reports` | Export writes the puzzle text to the default export file and reports it; the game file is only written by autosave. | native, web, android | — |
| `startup_idle` | With nothing to restore and Auto New off, startup shows the empty board and its idle status. | native, web, android | — |
| `startup_new_game` | With Auto New on and Auto Save off, startup generates a new game and writes nothing. | native, web, android | — |
| `startup_generated_retry` | With Auto New on, Retry on the generated puzzle generates another at the same difficulty; Continue shows it. | native, web, android | — |
| `startup_generated_cancel` | With Auto New on, Cancel on the generated puzzle drops it and starts on the idle board; nothing is written. | native, web, android | — |
| `startup_new_game_auto_saves` | With Auto New and Auto Save on, a fresh install's generated game is written to the default file before the first move. | native, web, android | — |
| `startup_new_onto_a_remembered_file_asks` | With Auto Save on, Auto New without restore onto a file the player named earlier asks once before replacing it, then writes the new game. | native, web, android | — |
| `startup_new_onto_an_existing_default_file_replaces` | With Auto Save and Always Replace on, a new game at startup replaces the existing default file without asking. | native, web, android | — |
| `startup_new_onto_an_existing_default_file_declined` | With Auto Save on and Always Replace off, declining the replace of the existing default file leaves it untouched and the new game unbound. | native, web, android | — |
| `startup_generation_failed` | When startup's generation fails, core shows its error and the empty board. | web, android | native: Terminal generation always produces a puzzle and has no cancel. |
| `startup_restore_failed_delete` | A current file that is no saved game: startup shows the empty board, asks, and deletes it on Delete. | native, web, android | — |
| `startup_restore_failed_delete_settings_refused` | A current file that is no saved game, with a settings folder the store cannot use: Delete is refused before the save is touched, so startup ends on core's sentence. | native, web, android | — |
| `startup_restore_failed_delete_settings_unwritable` | A current file that is no saved game, with a settings file that reads and refuses writes: Delete is refused before the save is touched, so startup ends on that cause's sentence. | native, web, android | — |
| `startup_restore_failed_keep` | A current file that is no saved game: startup asks, and Keep forgets it without deleting. | native, web, android | — |
| `startup_restore_missing` | A current file that is gone: startup reports the failed restore and asks whether to delete it. | native, web, android | — |
| `new_generated_retry` | New: Retry on the generated puzzle generates another at the chosen difficulty; Continue replaces the board. | native, web, android | — |
| `new_generated` | New generates a game at the chosen difficulty and replaces the board. | native, web, android | — |
| `new_generated_cancel` | New: Cancel on the generated puzzle drops it and keeps the board as it was. | native, web, android | — |
| `new_puzzle_line` | New with a puzzle line typed on the command loads it without generating. | native | web: Web and Android New always generates; only the terminal can type a puzzle line.; android: Web and Android New always generates; only the terminal can type a puzzle line. |
| `new_cancelled` | Cancelling generation keeps the board as it was. | web, android | native: Terminal generation always produces a puzzle and has no cancel. |
| `new_failed` | A failed generation shows core's error and keeps the board. | web, android | native: Terminal generation always produces a puzzle and has no cancel. |
| `open_cancelled` | Backing out of Open's picker changes nothing. | native, web, android | — |
| `open_read_failed` | A saved game that cannot be read shows core's error and keeps the board. | native, web, android | — |
| `open_bad_content` | A file that is no saved game shows core's error and keeps the board. | native, web, android | — |
| `import_cancelled` | Backing out of Import's picker changes nothing. | native, web, android | — |
| `import_unsaved_asks_first` | With Auto Save off and unsaved changes, Import first asks that the game is not saved; Don't save writes nothing, then the import replaces the board. | native, web, android | — |
| `new_unsaved_save_writes_first` | With Auto Save off and unsaved changes, New first asks that the game is not saved; Save writes the default file, then New generates a game. | native, web, android | — |
| `import_read_failed` | A puzzle file that cannot be read shows core's error and keeps the board. | native, web, android | — |
| `paste_read_failed` | A clipboard that cannot be read shows core's error and keeps the board. | native, web, android | — |
| `save_bound_file_continues` | Save after Open writes the opened file without asking. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `save_after_new_on_opened_file_asks` | After Open then New, Save names the opened file but asks before replacing it; Cancel writes nothing. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `save_default_exists_asks` | With Always Replace off, an unbound Save names the default file; when it is already there core asks first, and OK replaces it. | native | web: An unbound Save or a Save As opens a picker, which asks its own replace question; core's question is the terminal's.; android: An unbound Save or a Save As opens a picker, which asks its own replace question; core's question is the terminal's. |
| `save_default_exists_cancel` | With Always Replace off, an unbound Save onto an existing default file: Cancel writes nothing. | native | web: An unbound Save or a Save As opens a picker, which asks its own replace question; core's question is the terminal's.; android: An unbound Save or a Save As opens a picker, which asks its own replace question; core's question is the terminal's. |
| `save_refused_while_auto_save` | With Auto Save on, Save is refused with core's message and writes nothing. | native | web: The File menu greys Save out while Auto Save is on; only the terminal can type it.; android: The File menu greys Save out while Auto Save is on; only the terminal can type it. |
| `save_write_failed` | A Save whose write fails shows core's error. | native, web, android | — |
| `save_as_picked` | Save As writes the file the player names and makes it the current file. | native, android | web: The browser holds no path, so Open and Save As bind nothing on the web. |
| `save_as_cancelled` | Backing out of Save As's picker writes nothing. | native, web, android | — |
| `save_as_failed` | A Save As whose write fails shows core's error. | native, web, android | — |
| `autosave_default_exists_replaces` | With Always Replace on, turning Auto Save on for a new game whose default file is already there: the next move replaces it without asking. | native, web, android | — |
| `autosave_default_exists_asks` | With Always Replace off, turning Auto Save on for a new game whose default file is already there: the next move asks before replacing it. | native, web, android | — |
| `autosave_default_exists_cancel` | With Always Replace off, declining to replace the existing default file: the move stays and nothing is written. | native, web, android | — |
| `autosave_failed` | An autosave whose write fails shows core's error; the move stays. | native, web, android | — |
| `save_taken_reclaim` | Android: the restored game's file belongs to an earlier install; Save asks, and choosing the file lets this install write it again. | android | native: Only Android's file bridge reports a file this install may not write (taken).; web: Only Android's file bridge reports a file this install may not write (taken). |
| `save_taken_save_as` | Android: the restored game's file belongs to an earlier install; choosing a new name saves the game there. | android | native: Only Android's file bridge reports a file this install may not write (taken).; web: Only Android's file bridge reports a file this install may not write (taken). |
| `autosave_taken_reclaim` | Android: the default file belongs to an earlier install; core asks, and picking it lets this install write it again. | android | native: Only Android's file bridge reports a file this install may not write (taken).; web: Only Android's file bridge reports a file this install may not write (taken). |
| `autosave_taken_save_as` | Android: the default file belongs to an earlier install; choosing a new name saves the game there. | android | native: Only Android's file bridge reports a file this install may not write (taken).; web: Only Android's file bridge reports a file this install may not write (taken). |
| `export_cancelled` | Backing out of Export's picker writes nothing. | native, web, android | — |
| `export_failed` | An Export whose write fails shows core's error. | native, web, android | — |
| `copy_failed` | A clipboard that cannot be written shows core's error. | native, web, android | — |
| `undo_redo_and_targeted_hint` | Undo then Redo brings a move back; a hint on a chosen cell reports that cell. | native, web, android | — |
| `settings_dialog_changes` | Each Settings change runs through core and stores the settings. | native, web, android | — |
| `settings_persist_failed` | Settings that cannot be stored show core's error. | native, web, android | — |

## Adding a scenario

Add it to `parity_scenarios.json` and a row here. A step a runner does not know fails that runner. If a front end cannot reach the branch at all, name it in `not_on` with the reason. If it should but cannot yet, add `"skip": { "entry": "native" | "web" | "android", "gap": "<what is missing>", "issue": <open issue number> }`; the drift check fails once that issue is closed.
