# Issue #158 — You-win dialog + auto_new concludes the game

## Goal
Winning surfaces as a You-win dialog (reward + next-game decision), not just a status line.
`auto_new` changes the dialog's buttons; the restore-solved question at launch gates on `auto_new`.

## Design (from issue)

### 1. Win is a state transition (not per-method)
- Detect "board just became solved" once in `GameEngine.exec()`: capture `was_solved` before
  routing, compare after. Remove the duplicated `isSolved()`/`WIN_STATUS_MSG` checks in
  `finishOkAfterCellEdit` (line 419-421) and `solveForMe` (line 559-560).
- Keep the "You win!" status line (append `WIN_STATUS_MSG` when the transition fires).
- Expose the transition on the `Event` (a `just_won: bool` field on `.ok`) so
  `CommandFlow.show()` maps it to a You-win `prompt_message` step.

### 2. You-win dialog contract (core-authored)
- **auto_new off:** title "You win!", single OK button (acknowledge, stay on solved board).
- **auto_new on:** title "You win!", buttons ["Keep", "New game"], default "New game".
  "New game" starts the next game; "Keep" stays.
- Reuse existing constants: `RESTORE_SOLVED_OK_LABEL` ("New game") and
  `RESTORE_SOLVED_CANCEL_LABEL` ("Keep"). Title/text authored once in core.

### 3. Restore-solved gating
- `flow/startup.zig` `.showing_restored` (line 140-151): gate the question on `auto_new`.
  - `auto_new` off → no question, just show the solved board (finish done).
  - `auto_new` on → ask (current behaviour).

## Files touched
- `src/core/event.zig` — add `just_won: bool` to `.ok`.
- `src/core/engine/game_engine.zig` — `exec()` captures `was_solved`, compares after; remove
  per-method win checks; append `WIN_STATUS_MSG` on transition; set `just_won`.
- `src/core/flow/command.zig` — `show()` maps `just_won` to a You-win `prompt_message` step;
  add the dialog contract (title/text/buttons) + tests.
- `src/core/flow/startup.zig` — gate restore-solved question on `auto_new`; update tests.
- `src/core/startup/policy.zig` — maybe move/rename constants if shared; keep existing labels.
- Native/web/Android render already route `prompt_message`; confirm + add JS tests for both
  button sets; Android device test update.

## Acceptance criteria (from issue)
AC1 dialog + status line on every front end; AC2 auto_new off → OK; AC3 auto_new on → New game
(default)/Keep; AC4 core-authored text; AC5 restore-solved only when auto_new on.
