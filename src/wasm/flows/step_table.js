// step_table.js — core's step table on the page: the steps core's handler interface covers, the
// handler method that carries out each, and what it answers. Core serves it (`getStepTable`); the
// page checks its handlers against it once and the step runner dispatches those steps through it.

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").StepTable} StepTable */
/** @typedef {import("../types").StepTableEntry} StepTableEntry */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */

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
 * must be a function. Throws a sentence naming the platform and each missing method, so the boot error
 * and the log say what to add.
 * @param {GameApi} game
 * @param {FlowHandlers} handlers
 * @param {string} platform the platform's name, for the reason
 * @returns {FlowHandlers} `handlers`, unchanged
 */
export function register(game, handlers, platform) {
  const methods = indexedFor(game).table.steps.map((entry) => entry.method);
  const record = /** @type {Record<string, unknown>} */ (/** @type {unknown} */ (handlers));
  const missing = methods.filter((method) => typeof record[method] !== "function");
  if (missing.length > 0) throw new Error(`${platform} step handlers are missing: ${missing.join(", ")}`);
  return handlers;
}
