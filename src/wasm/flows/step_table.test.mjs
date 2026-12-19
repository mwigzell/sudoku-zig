// step_table.test.mjs — core's step table (real wasm) against a platform's handlers, and steps carried out through it.

import assert from "node:assert/strict";
import * as stepRunner from "./step_runner.js";
import * as stepTable from "./step_table.js";
import { loadGame } from "../test_support.mjs";

/** Handlers with a function for every method the table names. */
function handlersFor(table) {
  return Object.fromEntries(table.steps.map((entry) => [entry.method, () => ({ ok: true })]));
}

{
  // The table lists the write, read, press and ack families, each step with the method that carries it out.
  const game = await loadGame();
  const table = game.getStepTable();
  const methods = table.steps.map((entry) => [entry.step, entry.method]);
  assert.deepEqual(methods, [
    ["save", "save"],
    ["save_as", "saveAs"],
    ["autosave", "autosave"],
    ["export_puzzle", "exportPuzzle"],
    ["reclaim_file", "reclaimFile"],
    ["restore", "restore"],
    ["open", "open"],
    ["import_puzzle", "importPuzzle"],
    ["paste_puzzle", "pastePuzzle"],
    ["prompt_message", "promptMessage"],
    ["generated_ready", "generatedReady"],
    ["show_game", "showGame"],
  ]);
  assert.equal(stepTable.entryFor(game, "save_as")?.method, "saveAs");
  assert.equal(stepTable.entryFor(game, "generate_game"), undefined, "a step outside the interface has no entry");
}

{
  // A platform with every method registers, and gets its handlers back unchanged.
  const game = await loadGame();
  const handlers = handlersFor(game.getStepTable());
  assert.equal(stepTable.register(game, /** @type {any} */ (handlers), "test"), handlers);
}

{
  // A platform missing methods fails at registration, and the reason names the platform and each method.
  const game = await loadGame();
  const handlers = handlersFor(game.getStepTable());
  delete handlers.saveAs;
  delete handlers.reclaimFile;
  assert.throws(() => stepTable.register(game, /** @type {any} */ (handlers), "test"), {
    message: "test step handlers are missing: saveAs, reclaimFile",
  });
}

{
  // A table step reaches the handler method with the argument its entry says, and the result answers core.
  const game = await loadGame();
  const calls = [];
  const handlers = /** @type {any} */ ({
    ...handlersFor(game.getStepTable()),
    exportPuzzle: (name) => {
      calls.push(name);
      return { ok: true, name };
    },
    showStatus: () => {},
  });
  const outcome = await stepRunner.runCommand(game, { action: "export" }, handlers);
  assert.deepEqual(calls, ["puzzle.txt"]);
  assert.equal(outcome.kind, "show_status");
}
