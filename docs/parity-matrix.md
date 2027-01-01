# Cross-front-end parity matrix

Native, web and Android drive core's flows through different adapters, but must issue and answer the same steps and end in the same state. Every scenario in `src/test/fixtures/parity_scenarios.json` runs through each front end's real entry points:

- **Native:** `src/test/parity/native.zig` drives `Sudoku` (`runStartupFlow`, then `turn()` per step) with a scripted renderer and `MemoryTransport`. The shell's `step_observer` records every step core issues and the answer it gets, and the run writes them as transcripts to `.zig-cache/parity/native.json`.
- **Web and Android:** `src/wasm/flows/parity.test.mjs` drives the real wasm through `startup.js`, `board.js`, `menu.js`, `file_menu.js`, `region.js`, `marks.js`, `theme.js` and `settings.js`, with the browser's step handlers (`web_steps.js`) over fake pickers and host, and Android's (`android_steps.js`) over a fake Java file bridge. It records the same transcript and compares it with native's, field for field.

Core's sentences are never copied into the fixture: the transcripts compare the text core issued on each front end.

`zig build glue` runs the native tests first, then the JS runner. `zig build parity` (part of `zig build verify`) fails when a scenario is missing from this table. Every scenario runs on native, web and Android.

Inside a declared parity window (`zig build verify -Dparity=off -Dparity-off-issue=N`, ADR-0022 §3) the drift check is omitted and both runners stop before reading the fixture: each logs `expected: parity off (#N)` — the native one to the host log, the JS one to the console — so a run that proved nothing never reads as one that proved parity. The drift check also fails when a runner stops accepting that window, or stops saying so.

## Transcript

Each event is one step core issued, with the fields that matter for it, and the platform's answer:

| Step | Recorded |
|---|---|
| `prompt_message` | `type`, `title`, `text`, `buttons`, `dismiss`; the button `pressed` |
| `save`, `autosave` | `name`, `replace`; `wrote` (`ok` with the file's name, `exists`, `cancelled`, `failed`) |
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
| `conflicts` | The cells (board order) drawn as conflicting after the steps, givens included. |
| `dead_cell` | The cell drawn as the fill that killed the board after the steps. |
| `no_dead_cell` | No cell is drawn as the fill that killed the board after the steps. |

## Completeness

- Native fails when a `Command` reaches no scenario; `flowless_commands` lists those that never reach core, with the reason.
- The JS runner fails when a front end receives no scenario's step of some kind core can issue. It also fails when no scenario shows an information, warning or error prompt.

## Scenarios

| Scenario | What it shows |
|---|---|
| `restore_solved_keep` | With Auto Save on, restoring a solved game and keeping it continues the file: the next autosave writes it without asking. |
| `restore_solved_new_game` | With Auto Save on, restoring a solved game and starting a new one writes the new game to that file before the first move, so the next launch no longer offers the solved game. |
| `auto_save_toggle_then_autosave` | Turning Auto Save on persists the setting; the next move writes the default file without asking and makes it the current file. |
| `restore_unsolved_moves` | Restoring an unfinished game brings back the player's moves and their undo history without asking. |
| `autosave_then_relaunch_restores_moves` | Moves autosaved with Auto Save on come back on the next launch: givens stay givens, the player's moves stay moves, an undone move stays undone, and both Undo and Redo are still offered. |
| `history_branch_discards_redo` | A move after Undo discards the undone branch: Redo is no longer offered and the undone move stays gone. |
| `bookmark_rewind_then_undo_below` | A fill puts the bookmark at move 1, two more fills leave it behind the pointer, and Rewind returns the board to the bookmarked move and reports it; the next Undo steps below the bookmark, which forgets it, so Rewind is no longer offered while Redo still is. |
| `relaunch_restores_the_bookmark_and_rewind` | A bookmark autosaved with Auto Save on comes back on the next launch: Rewind is offered again and returns the board to the bookmarked move. |
| `reset_restarts_from_the_clues` | Reset asks first; answering Yes leaves only the clues on the board with no history and no bookmark: Undo, Redo and Rewind are all gone. |
| `reset_declined_changes_nothing` | Answering No to the Reset question leaves the board and its history as they were. |
| `reset_writes_the_current_file` | With Auto Save on, Reset on a restored game writes the restarted game into the file it came from, even with no move made since. |
| `paste_valid_resets_history` | Pasting a valid puzzle replaces the board with new givens and clears undo history. |
| `paste_invalid_keeps_board` | Pasting an invalid line shows an error and leaves the board and undo history as they were. |
| `paste_coach_state_loads_as_played` | Pasting a sudoku.coach Current State loads its givens as fixed, the player's digits and the player's pencil marks. |
| `paste_broken_coach_keeps_board` | Pasting a damaged sudoku.coach string shows core's error and leaves the board and undo history as they were. |
| `settings_change_does_not_autosave` | With Auto Save on, View and Settings changes persist the settings but never write the game file. |
| `auto_pencil_setting_turns_on` | Auto Pencil turns on through Settings and the stored value follows. |
| `auto_pencil_setting_turns_off` | Auto Pencil turns off again through Settings and the stored value follows. |
| `auto_pencil_draws_candidates` | With Auto Pencil on, a fill draws the board's candidates for the cell's peers and none for the filled cell itself. |
| `auto_pencil_pencil_strikes_a_candidate` | With Auto Pencil and Pencil on, a digit strikes that candidate from the cell's drawn marks instead of filling it. |
| `auto_pencil_undo_and_off_clear_marks` | Undoing the fill and turning Auto Pencil off leaves no drawn marks; the steps walked are proven by the transcript. |
| `pencil_mark_replaces_digit_undo_restores` | In Pencil mode a digit on the player's digit replaces it with that mark and autosaves; Undo puts the digit back without the mark. |
| `pencil_mode_digit_marks_cell` | In Pencil mode a digit toggles that mark instead of filling the cell; each mark autosaves, the mode toggle does not. |
| `mark_undo_redo` | Each mark is one Undo and Redo step: undoing two marks removes both, and Redo brings back the first; each autosaves. |
| `fill_clears_peer_marks` | A fill replaces the cell's marks and removes its digit's marks from the cell's row, column and box; marks elsewhere stay. |
| `fill_undo_restores_marks` | Undo of a fill that cleared marks puts back the cell's own marks and its row, column and box marks. |
| `solve_clears_marks` | Solve fills every empty cell and clears every mark, as player fills would. |
| `solve_undo_restores_marks` | Undo of a Solve empties the cells it filled and puts back the marks it cleared. |
| `hint_leaves_marks` | A hint on a marked cell leaves its marks as they were. |
| `select_deselect_writes_the_game` | Selecting and deselecting a cell runs through core and writes the game file each time, with Auto Save on, because the saved game holds the selection. |
| `a_digit_clashing_with_a_given_marks_both` | A fill that repeats a given's digit in its row marks the fill and the given as conflicting. |
| `fill_selects_cell_and_shades_region` | A fill selects its cell; with Show Region on, its row, column and box are shaded. |
| `entering_a_dismissed_hilights_digit_lights_it_again` | After a hilight ends by selecting an empty cell, entering the same digit hilights every cell holding it, the new one too. |
| `navigate_end_leaves_a_lit_hilight_and_the_selection_alone` | A navigate to nowhere (a tap on empty space) changes nothing: the hilight stays lit and the cell stays selected. |
| `navigate_moves_selection_and_clamps` | A direction starts at A1 when nothing is selected, then moves one cell and stays at the edge; a box move keeps the position in the neighbouring box; a move ends a lit hilight. |
| `navigate_to_selected_cell_with_hilight_deselects` | With a cell selected and a hilight lit, a navigate to the selected cell ends the hilight and deselects the cell. |
| `navigate_to_cell_with_hilight_ends_it_and_selects` | With a hilight on, a navigate to another empty cell ends the hilight and selects that cell; nothing is hilighted after. |
| `navigate_to_other_digit_cell_moves_the_hilight` | With a hilight lit, a navigate to another unselected cell holding a digit moves the hilight to that digit and selects the cell. |
| `navigate_to_digit_cell_selects_and_hilights` | A navigate to an unselected cell holding a digit selects it and hilights every cell holding that digit. |
| `navigate_to_empty_cell_selects_only` | A navigate to an unselected empty cell selects it and hilights nothing. |
| `mark_selects_cell` | In Pencil mode a digit selects the cell it marks. |
| `undo_redo_select_cell_they_change` | Undo and Redo of a move select the cell they change, wherever the selection was. |
| `hint_leaves_selection` | A board-wide hint leaves the selected cell selected. |
| `solve_and_its_undo_leave_selection` | Solve and the Undo of a Solve leave the selected cell selected. |
| `refused_move_leaves_selection` | A move refused on a given shows core's error and leaves the selection where it was. |
| `paste_drops_selection` | Pasting a puzzle loads a new game with nothing selected. |
| `open_restores_selection` | Opening a saved game restores the selection the save was left with. |
| `restore_keeps_pencil_and_selection` | A relaunch restores the Pencil switch and the selected cell, so the saved view comes back whole. |
| `relaunch_restores_marks_and_their_undo` | Marks autosaved with Auto Save on come back on the next launch, and undoing a fill made before it puts back the marks the fill cleared. |
| `clear_removes_marks` | Clear on an empty cell with marks removes them all and autosaves. |
| `hint_reports_and_autosaves` | A hint shows its text in the status line, leaves the hinted cell empty, and autosaves like any other command. |
| `solve_then_rejected_fill` | Solve fills the board, reports the win and autosaves; a move on a given cell is then rejected with an error and changes and writes nothing. |
| `open_loads_saved_game` | Opening a saved game loads its board and its moves. |
| `import_starts_unsaved_game` | Importing a puzzle file with Auto Save on makes its line the givens and writes the game to the default file. |
| `import_over_restored_file_unbinds_it` | With Auto Save on, importing a puzzle over a restored game leaves that file alone and writes the imported game to the default file. |
| `paste_over_restored_file_unbinds_it` | With Auto Save on, pasting a puzzle over a restored game leaves that file alone and writes the pasted game to the default file. |
| `import_invalid_keeps_board` | Importing a file that is not a puzzle shows one error and leaves the board and its history alone. |
| `save_names_default_then_continues` | With Auto Save off, the first Save names the default file and writes it without asking; the next Save continues that file. |
| `help_opens_and_shows_the_board_again` | Help asks the front end to show its viewer, then core shows the board again with nothing written. |
| `help_opens_on_the_last_command_used` | After the player used Pencil, Help lists Pencil's entry first: core names it, no front end does. |
| `hint_then_help_opens_the_technique` | A hint that gives a logical reason (E6 is a naked single) makes Help list that technique's entry first: core names it, no front end does. |
| `help_with_unsaved_changes_asks_nothing` | With Auto Save off and an unsaved move, Help opens without the unsaved-changes question and writes nothing; the move stays. |
| `game_info_shows_the_facts_and_changes_nothing` | Game Info after a move and its undo shows core's sentences for the unsaved game, then the board again with nothing written; the undone move stays undone. |
| `time_shows_the_stopwatch_and_changes_nothing` | Time pauses the counting stopwatch behind core's Game Paused dialog, which offers Play only; Play returns to the board with nothing written and the move kept. |
| `time_dialog_pause_and_stopwatch_play_change_no_board` | The Time command pauses it behind the Time dialog, and a stopwatch play from outside the dialog leaves that pause to the dialog; the board, the move and the files stay as they were. |
| `play_writes_the_game_so_a_relaunch_comes_up_running` | With Auto Save on, pausing writes the game; Play writes it again so the file no longer says paused, and the next launch restores it counting, with no Time dialog and the move kept. |
| `the_stopwatch_pauses_from_the_time_dialog_and_resumes` | The label counts the clock; Time pauses it behind the Game Paused dialog, which holds the time while the clock moves on, and Play counts again from there. |
| `the_stopwatch_holds_while_paused_by_the_time_dialog` | Time that passes while the Time dialog is up is not counted: the label after Play is the time before the pause plus what followed. |
| `the_stopwatch_stops_on_a_win_and_restarts_on_its_undo` | Solving stops the clock at the time of the win; undoing the win starts it again from there. |
| `game_info_rates_a_puzzle_logic_stalls_on` | Game Info for a puzzle the logic techniques cannot finish shows core's level and how many cells they fill before they stall, the same words on every front end. |
| `copy_reports_and_writes_nothing` | Copy hands the puzzle over, reports it, and writes no file even with Auto Save on. |
| `export_names_default_and_reports` | Export writes the puzzle text to the default export file and reports it; the game file is only written by autosave. |
| `startup_idle` | With nothing to restore and Auto New off, startup shows the empty board and its idle status. |
| `startup_new_game` | With Auto New on and Auto Save off, startup generates a new game and writes nothing. |
| `startup_generated_retry` | With Auto New on, Retry on the generated puzzle generates another at the same difficulty; Continue shows it. |
| `startup_generated_cancel` | With Auto New on, Cancel on the generated puzzle drops it and starts on the idle board; nothing is written. |
| `startup_new_game_auto_saves` | With Auto New and Auto Save on, a fresh install's generated game is written to the default file before the first move. |
| `startup_new_onto_a_remembered_file_asks` | With Auto Save on, Auto New without restore onto a file the player named earlier asks once before replacing it, then writes the new game. |
| `startup_new_onto_an_existing_default_file_replaces` | With Auto Save and Always Replace on, a new game at startup replaces the existing default file without asking. |
| `startup_new_onto_an_existing_default_file_declined` | With Auto Save on and Always Replace off, declining the replace of the existing default file leaves it untouched and the new game unbound. |
| `startup_generation_failed` | When startup's generation fails, core shows its error and the empty board. |
| `startup_restore_failed_delete` | A current file that is no saved game: startup shows the empty board, asks, and deletes it on Delete. |
| `startup_restore_failed_delete_settings_refused` | A current file that is no saved game, with a settings folder the store cannot use: Delete is refused before the save is touched, so startup ends on core's sentence. |
| `startup_restore_failed_delete_settings_unwritable` | A current file that is no saved game, with a settings file that reads and refuses writes: Delete is refused before the save is touched, so startup ends on that cause's sentence. |
| `startup_restore_failed_keep` | A current file that is no saved game: startup asks, and Keep forgets it without deleting. |
| `startup_restore_missing` | A current file that is gone: startup reports the failed restore and asks whether to delete it. |
| `new_generated_retry` | New: Retry on the generated puzzle generates another at the chosen difficulty; Continue replaces the board. |
| `new_generated` | New generates a game at the chosen difficulty and replaces the board. |
| `new_generated_cancel` | New: Cancel on the generated puzzle drops it and keeps the board as it was. |
| `new_cancelled` | Cancelling generation keeps the board as it was. |
| `new_failed` | A failed generation shows core's error and keeps the board. |
| `open_cancelled` | Backing out of Open's picker changes nothing. |
| `open_read_failed` | A saved game that cannot be read shows core's error and keeps the board. |
| `open_bad_content` | A file that is no saved game shows core's error and keeps the board. |
| `import_cancelled` | Backing out of Import's picker changes nothing. |
| `import_unsaved_asks_first` | With Auto Save off and unsaved changes, Import first asks that the game is not saved; Don't save writes nothing, then the import replaces the board. |
| `open_unsaved_asks_first` | With Auto Save off and unsaved changes, Open first asks that the game is not saved; Don't save writes nothing, then the opened game replaces the board. |
| `new_unsaved_save_writes_first` | With Auto Save off and unsaved changes, New first asks that the game is not saved; Save writes the default file, then New generates a game. |
| `import_read_failed` | A puzzle file that cannot be read shows core's error and keeps the board. |
| `paste_read_failed` | A clipboard that cannot be read shows core's error and keeps the board. |
| `save_write_failed` | A Save whose write fails shows core's error. |
| `save_as_cancelled` | Backing out of Save As's picker writes nothing. |
| `save_as_failed` | A Save As whose write fails shows core's error. |
| `autosave_default_exists_replaces` | With Always Replace on, turning Auto Save on for a new game whose default file is already there: the next move replaces it without asking. |
| `autosave_default_exists_asks` | With Always Replace off, turning Auto Save on for a new game whose default file is already there: the next move asks before replacing it. |
| `autosave_default_exists_cancel` | With Always Replace off, declining to replace the existing default file: the move stays and nothing is written. |
| `autosave_failed` | An autosave whose write fails shows core's error; the move stays. |
| `export_cancelled` | Backing out of Export's picker writes nothing. |
| `export_failed` | An Export whose write fails shows core's error. |
| `copy_failed` | A clipboard that cannot be written shows core's error. |
| `undo_redo_and_targeted_hint` | Undo then Redo brings a move back; a hint on a chosen cell reports that cell. |
| `warning_marks_the_fill_that_killed_the_board` | With Solvability Warnings on, the first fill after which the board has no solution is the cell drawn as the dead fill; an earlier safe fill is not. |
| `clearing_the_dead_fill_removes_its_mark` | Clearing the fill that killed the board revives it, so the mark and the warning go. |
| `a_cleared_dead_fill_is_not_blamed_for_a_later_one` | D1 kills the board and is cleared; F1 then kills it again, so F1 is marked, not D1. |
| `warning_off_marks_no_dead_fill` | With Solvability Warnings off, the same killing fill is drawn with no mark. |
| `undo_of_the_dead_fill_removes_its_mark` | Undo takes back the fill that killed the board, so the mark goes with the warning. |
| `redo_of_the_dead_fill_brings_its_mark_back` | Redo puts the killing fill back, so the warning and the mark return on the same cell. |
| `a_loaded_dead_board_has_no_dead_fill_mark` | A puzzle that is dead when loaded, with no history, gets the warning but no mark. |
| `settings_dialog_changes` | Each Settings change runs through core and stores the settings. |
| `settings_persist_failed` | Settings that cannot be stored show core's error. |

## Adding a scenario

Add it to `parity_scenarios.json` and a row here. A step a runner does not know fails that runner. Every scenario runs on every front end; there is no exemption.
