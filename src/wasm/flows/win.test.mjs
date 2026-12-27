// win.test.mjs — the You-win dialog: core's reward and next-game decision, one button set per `auto_new`.

import assert from "node:assert/strict";
import * as stepRunnerMod from "./step_runner.js";
import { coreText, loadGame, promptDialogStub, startNewGame } from "../test_support.mjs";

// One gap at row 4, col 4 (digit 6); solved is the same with `...729564138...`.
const NEARLY_SOLVED = "483921657967345821251876493548132976729504138136798245372689514814253769695417382";
// Fake handlers carry only the steps the flow reaches, so the handlers parameter is loosened here.
const stepRunner = {
  runCommand: /** @type {(game: any, action: import("../types").ExecAction, handlers: any) => Promise<any>} */ (
    stepRunnerMod.runCommand
  ),
};
/** @type {import("../types").ExecAction} */
const WIN_FILL = { action: "fill", row: 4, col: 4, digit: 6 };

/** Load a real wasm game with `auto_new`, then the nearly-solved board; the fill completes it. */
async function winningGame(autoNew) {
  const game = await loadGame({ auto_new: autoNew });
  startNewGame(game, NEARLY_SOLVED);
  return game;
}

// auto_new off: the dialog is a single OK that acknowledges and stays on the solved board.
{
  const game = await winningGame(false);
  const prompts = promptDialogStub();
  const outcome = await stepRunner.runCommand(game, WIN_FILL, {
    promptMessage: (step) => prompts.show(step),
    showGame() {},
  });
  assert.equal(outcome.kind, "done");
  assert.equal(prompts.shown.length, 1, "one win dialog, not one per edit");
  const step = prompts.shown[0];
  assert.equal(step.title, coreText.WIN_TITLE);
  assert.equal(step.text, coreText.WIN_TEXT);
  assert.deepEqual(step.buttons, [coreText.OK_LABEL]);
  assert.equal(step.default, 0);
  assert.equal(step.dismiss, 0, "the single OK is what dismissing answers");
}

// auto_new on: the dialog offers Keep / New game, defaulting to New game.
{
  const game = await winningGame(true);
  const prompts = promptDialogStub();
  const outcome = await stepRunner.runCommand(game, WIN_FILL, {
    promptMessage: (step) => prompts.show(step),
    showGame() {},
  });
  assert.equal(outcome.kind, "done");
  assert.equal(prompts.shown.length, 1);
  const step = prompts.shown[0];
  assert.equal(step.title, coreText.WIN_TITLE);
  assert.equal(step.text, coreText.WIN_TEXT);
  assert.deepEqual(step.buttons, [coreText.RESTORE_SOLVED_CANCEL_LABEL, coreText.RESTORE_SOLVED_OK_LABEL]);
  assert.equal(step.default, 1, "New game (rightmost) is the default");
  assert.equal(step.dismiss, 0, "dismissing answers Keep");
}

// auto_new on, answering "New game": core asks to generate the next game.
{
  const game = await winningGame(true);
  let generated = false;
  const outcome = await stepRunner.runCommand(game, WIN_FILL, {
    promptMessage: () => 1, // "New game"
    generateGame: async () => {
      generated = true;
      return { ok: true, line: NEARLY_SOLVED };
    },
    showGame() {},
  });
  assert.equal(generated, true, "New game asks core to generate the next game");
  assert.equal(outcome.kind, "done");
}

// auto_new on, answering "Keep": the solved board stays, no new game is generated.
{
  const game = await winningGame(true);
  let generated = false;
  const outcome = await stepRunner.runCommand(game, WIN_FILL, {
    promptMessage: () => 0, // "Keep"
    generateGame: async () => {
      generated = true;
      return { ok: true, line: NEARLY_SOLVED };
    },
    showGame() {},
  });
  assert.equal(generated, false, "Keep stays on the solved board");
  assert.equal(outcome.kind, "done");
}
// The solved board is drawn before the win dialog: the player sees the completed puzzle,
// not the stale unsolved board, when the dialog appears.
{
  const game = await winningGame(false);
  const order = [];
  let boardBeforeDialogSolved = false;
  const outcome = await stepRunner.runCommand(game, WIN_FILL, {
    promptMessage: () => {
      order.push("dialog");
      return 0;
    },
    showGame: (step) => {
      order.push("board");
      // The board drawn before the dialog must already be the solved board.
      if (order.length === 1) boardBeforeDialogSolved = step.snapshot.cells.every((c) => c.value !== 0);
    },
  });
  assert.equal(outcome.kind, "done");
  assert.deepEqual(order.slice(0, 2), ["board", "dialog"], "the solved board is drawn before the win dialog");
  assert.equal(boardBeforeDialogSolved, true, "the board drawn before the dialog is solved (every cell filled)");
}
