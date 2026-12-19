// step_table.js — core's step table on the page: the steps core's handler interface covers, the
// handler method that carries out each, and what it answers. Core serves it (`getStepTable`); the
// page checks its handlers against it once and the step runner dispatches those steps through it.

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").StepTable} StepTable */
/** @typedef {import("../types").StepTableEntry} StepTableEntry */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */

/** The table `answer` of a step that ends the flow: no handler method must exist, and nothing answers core. */
export const ANSWER_END = "end";

/** Core's table with its entries by step name, read once per game. */
/** @typedef {{ table: StepTable, byStep: Map<string, StepTableEntry> }} IndexedTable */

/** @type {WeakMap<GameApi, IndexedTable>} */
const indexed = new WeakMap();

/**
 * @param {GameApi} game
 * @returns {IndexedTable}
 */
function indexedFor(game) {
  const known = indexed.get(game);
  if (known) return known;
  const table = game.getStepTable();
  const made = { table, byStep: new Map(table.steps.map((entry) => [entry.step, entry])) };
  indexed.set(game, made);
  return made;
}

/**
 * The table entry for a step, or undefined when the interface does not cover that step yet.
 * @param {GameApi} game
 * @param {string} step the step name on the wire
 * @returns {StepTableEntry | undefined}
 */
export function entryFor(game, step) {
  return indexedFor(game).byStep.get(step);
}

/**
 * The one place a platform's handlers are checked against core's table: every method the table names
 * must be a function, and every `arg` and `answer` kind it uses must be one the runner knows. Throws a
 * sentence naming the platform and each missing method or unknown kind, so the boot error and the log
 * say what to add.
 * @param {GameApi} game
 * @param {FlowHandlers} handlers
 * @param {string} platform the platform's name, for the reason
 * @param {{ args: string[], answers: string[] }} vocabulary the kinds the step runner can carry out
 * @returns {FlowHandlers} `handlers`, unchanged
 */
export function register(game, handlers, platform, vocabulary) {
  const steps = indexedFor(game).table.steps;
  const unknown = steps.flatMap((entry) => [
    ...(vocabulary.args.includes(entry.arg) ? [] : [`arg ${entry.arg} (${entry.step})`]),
    ...(vocabulary.answers.includes(entry.answer) ? [] : [`answer ${entry.answer} (${entry.step})`]),
  ]);
  if (unknown.length > 0) throw new Error(`the step runner does not know: ${unknown.join(", ")}`);
  // A step that ends the flow needs no method: the platform may listen for it (`showStatus`) or not.
  const methods = indexedFor(game)
    .table.steps.filter((entry) => entry.answer !== ANSWER_END)
    .map((entry) => entry.method);
  const record = /** @type {Record<string, unknown>} */ (/** @type {unknown} */ (handlers));
  const missing = methods.filter((method) => typeof record[method] !== "function");
  if (missing.length > 0) throw new Error(`${platform} step handlers are missing: ${missing.join(", ")}`);
  return handlers;
}
