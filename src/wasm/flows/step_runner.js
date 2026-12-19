// step_runner.js — carries out core flow steps on the web: core (wasm) decides
// what happens next; handlers only do the platform work and report back.

import * as saveHandle from "../save_handle.js";
import * as stepTable from "./step_table.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FlowStart} FlowStart */
/** @typedef {import("../types").FlowStep} FlowStep */
/** @typedef {import("../types").ShowGameStep} ShowGameStep */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").FlowOutcome} FlowOutcome */
/** @typedef {import("../types").ExecAction} ExecAction */

/** The `FlowOutcome.kind` values: a flow ends on the step that ends it (`end` rows of core's table). */
export const OUTCOME_SHOW_STATUS = "show_status";
export const OUTCOME_DONE = "done";

export const FLOW_STARTUP = "startup";

/** Input names core's `flowNext` reads (`boundary.zig` `parseFlowInput`). */
const INPUT_DEFAULT_TARGET = "default_target";
const INPUT_PRESSED = "pressed";
const INPUT_WROTE = "wrote";
const INPUT_READ = "read";
const INPUT_GENERATED = "generated";
const INPUT_PERSISTED = "persisted";
const INPUT_COPIED = "copied";
const INPUT_FORGOT = "forgot";
const INPUT_ACK = "ack";


const FLOW_LANE = Symbol("flowLane");
const UNKNOWN_STEP_PREFIX = "unknown flow step: ";
/** Logged when a handler reports failure without saying why; core words what the user sees. */
const NO_REASON = "no reason given";

/**
 * A failed `input` for core; core logs the reason.
 * @param {string} input
 * @param {{ error?: string }} [result]
 */
function failedInput(input, result) {
  return { input, ok: false, error: result?.error ?? NO_REASON };
}

/**
 * Normalize a handler's write outcome to the wasm `wrote` input.
 * A write whose bytes landed but whose pointer write the store refused answers `written_not_current`
 * with the refusal kind, so core words it.
 * @param {import("../types").WriteResult} result
 * @param {string | null} name the target core named, reported when the platform names none
 */
function wroteInput(result, name) {
  if (result?.ok === true) return { input: INPUT_WROTE, ok: true, name: result.name ?? name, target: result.target };
  if (result?.writtenNotCurrent) return { input: INPUT_WROTE, ok: false, written_not_current: true, reason: result.writtenNotCurrent };
  if (result?.exists === true) return { input: INPUT_WROTE, ok: false, exists: true };
  if (result?.cancelled === true) return { input: INPUT_WROTE, ok: false, cancelled: true };
  if (result?.taken) return { input: INPUT_WROTE, ok: false, taken: true, name: result.taken.name };
  return failedInput(INPUT_WROTE, result);
}

/**
 * Normalize a handler's generate outcome to the wasm `generated` input.
 * @param {{ ok?: boolean, line?: string, cancelled?: boolean, error?: string }} result
 */
function generatedInput(result) {
  if (result?.ok === true && typeof result.line === "string") return { input: INPUT_GENERATED, ok: true, line: result.line };
  if (result?.cancelled === true) return { input: INPUT_GENERATED, ok: false, cancelled: true };
  return failedInput(INPUT_GENERATED, result);
}

/**
 * Answer a forget step: the host's refusal kind travels untouched, since core's boundary knows which
 * kinds exist; any other failure carries its reason for the log.
 * @param {{ ok?: boolean, reason?: string | null, error?: string }} result
 */
function forgotInput(result) {
  if (result?.ok === true) return { input: INPUT_FORGOT, ok: true };
  if (typeof result?.reason === "string" && result.reason.length > 0) return { input: INPUT_FORGOT, ok: false, reason: result.reason };
  return failedInput(INPUT_FORGOT, result);
}
/**
 * Normalize a handler's config write outcome to the wasm `persisted` input.
 * @param {{ ok?: boolean, error?: string }} result
 */
function persistedInput(result) {
  return outcomeInput(INPUT_PERSISTED, result);
}

/**
 * Normalize an ok-or-error outcome to the wasm `input` named `input`.
 * @param {string} input
 * @param {{ ok?: boolean, error?: string }} result
 */
function outcomeInput(input, result) {
  if (result?.ok === true) return { input, ok: true };
  return failedInput(input, result);
}

/**
 * The file a read reports: the handler's target (the session adopts it), else only the chosen
 * file's name (core labels the game with it and the current file stays); null when it names no file.
 * @param {import("../types").PickResult & { ok: true }} result
 * @returns {{ target: import("../types").SaveHandle } | { name: string } | null}
 */
function readFile(result) {
  if (result.target) return { target: result.target };
  if (typeof result.name !== "string" || result.name.length === 0) return null;
  return { name: result.name };
}

/**
 * Answer a reading step: bytes go to core through `flowRead`.
 * @param {GameApi} game
 * @param {import("../types").PickResult} result
 * @returns {FlowStep}
 */
function readAnswer(game, result) {
  if (result?.ok === true) return game.flowRead(result.bytes, readFile(result));
  if (result?.cancelled === true) return game.flowNext({ input: INPUT_READ, ok: false, cancelled: true });
  return game.flowNext(failedInput(INPUT_READ, result));
}

/** The fields a table step can carry for its handler's argument. */
/** @typedef {{ target?: import("../types").SaveHandle, replace?: boolean, name?: string, path?: string | null, difficulty?: string, delete?: boolean, config?: import("../types").Config, text?: string }} TableStepFields */

/**
 * What each table `arg` hands the handler method, and the name a result falls back to when the
 * platform names none.
 * @type {Record<string, (step: TableStepFields) => { args: unknown[], name: string | null }>}
 */
const TABLE_ARGS = {
  game_write: (step) => {
    const write = { target: /** @type {import("../types").SaveHandle} */ (step.target), replace: step.replace === true };
    return { args: [write], name: write.target.locator };
  },
  file_name: (step) => ({ args: [step.name], name: step.name ?? null }),
  step: (step) => ({ args: [step], name: null }),
  path: (step) => ({ args: [step.path], name: null }),
  optional_path: (step) => ({ args: [step.path ?? null], name: null }),
  none: () => ({ args: [], name: null }),
  difficulty: (step) => ({ args: [step.difficulty], name: null }),
  forget: (step) => ({ args: [{ path: step.path, delete: step.delete === true }], name: null }),
  config: (step) => ({ args: [step.config], name: null }),
  text: (step) => ({ args: [step.text], name: null }),
};

/**
 * What each table `answer` does with a handler's result: tell core, and return the step core issues next.
 * `name` is what a write falls back to when the platform names none. A handler that reports an outcome
 * (`settled`) has a throw turned into a failed result for core to log; the others (a prompt, a draw) let a
 * throw end the flow.
 * @type {Record<string, { settled: boolean, answer: (game: GameApi, result: any, name: string | null) => FlowStep }>}
 */
const TABLE_ANSWERS = {
  wrote: { settled: true, answer: (game, result, name) => game.flowNext(wroteInput(result, name)) },
  read: { settled: true, answer: (game, result) => readAnswer(game, result) },
  pressed: { settled: false, answer: (game, result) => game.flowNext({ input: INPUT_PRESSED, index: result }) },
  ack: { settled: false, answer: (game) => game.flowNext({ input: INPUT_ACK }) },
  default_target: { settled: false, answer: (game, result) => game.flowNext({ input: INPUT_DEFAULT_TARGET, target: result }) },
  generated: { settled: true, answer: (game, result) => game.flowNext(generatedInput(result)) },
  // Core owns the outcome: a refusal ends the flow on core's sentence, any other failure is logged.
  // A handler that answers nothing reads as a failure with no reason (forgotInput tolerates undefined).
  forgot: { settled: true, answer: (game, result) => game.flowNext(forgotInput(result)) },
  persisted: { settled: true, answer: (game, result) => game.flowNext(persistedInput(result)) },
  copied: { settled: true, answer: (game, result) => game.flowNext(outcomeInput(INPUT_COPIED, result)) },
};

/**
 * The `arg` and `answer` kinds this runner can carry out, for `register` to check core's table against:
 * a kind core adds that the page lacks fails the boot with its name, not a flow later.
 */
export const VOCABULARY = {
  args: Object.keys(TABLE_ARGS),
  answers: [...Object.keys(TABLE_ANSWERS), stepTable.ANSWER_END],
};

/**
 * Carry out a step through its table entry: call the named handler method with the argument the entry
 * says, and answer core with the result normalized the way the entry says.
 * @param {GameApi} game
 * @param {FlowHandlers} handlers
 * @param {import("../types").StepTableEntry} entry
 * @param {FlowStep} step
 * @returns {Promise<FlowStep>}
 */
async function answerFromTable(game, handlers, entry, step) {
  const { args, name } = TABLE_ARGS[entry.arg](/** @type {TableStepFields} */ (/** @type {unknown} */ (step)));
  const method = /** @type {(...args: unknown[]) => unknown} */ (handlers[entry.method]);
  const { settled, answer } = TABLE_ANSWERS[entry.answer];
  const result = settled ? await settle(() => method.apply(handlers, args)) : await method.apply(handlers, args);
  return answer(game, result, name);
}

/**
 * Run a handler, turning a throw into a failed result.
 * @template T
 * @param {() => T | Promise<T>} fn
 * @returns {Promise<T | { ok: false, error: string }>}
 */
async function settle(fn) {
  try {
    return await fn();
  } catch (err) {
    return { ok: false, error: /** @type {Error | undefined} */ (err)?.message ?? String(err) };
  }
}

/**
 * Run one flow to its end. Flows on the same game run one at a time (wasm holds one flow).
 * `onShown` redraws once the session holds the game core showed.
 * @param {GameApi} game
 * @param {FlowStart} start
 * @param {FlowHandlers} handlers
 * @param {(step: ShowGameStep) => void} [onShown]
 * @returns {Promise<FlowOutcome>}
 */
export function runFlow(game, start, handlers, onShown) {
  return enqueueFlow(game, () => game.flowStart(start), withShown(handlers, onShown));
}

/**
 * Run one player command end to end: core applies it, then drives every follow-up as steps.
 * @param {GameApi} game
 * @param {ExecAction} action
 * @param {FlowHandlers} handlers
 * @param {(step: ShowGameStep) => void} [onShown]
 * @returns {Promise<FlowOutcome>}
 */
export function runCommand(game, action, handlers, onShown) {
  return enqueueFlow(game, () => game.commandStart(action), withShown(handlers, onShown));
}

/**
 * @param {FlowHandlers} handlers
 * @param {(step: ShowGameStep) => void} [onShown]
 * @returns {FlowHandlers}
 */
function withShown(handlers, onShown) {
  if (!onShown) return handlers;
  return {
    ...handlers,
    showGame: async (step) => {
      await handlers.showGame?.(step);
      onShown(step);
    },
  };
}

/**
 * @param {GameApi} game
 * @param {() => FlowStep} begin
 * @param {FlowHandlers} handlers
 * @returns {Promise<FlowOutcome>}
 */
function enqueueFlow(game, begin, handlers) {
  const laneGame = /** @type {GameApi & Record<symbol, Promise<unknown> | undefined>} */ (game);
  const previous = laneGame[FLOW_LANE] ?? Promise.resolve();
  // The previous flow's own caller gets its outcome or error; this flow only waits for it to settle.
  const start = () => driveFlow(begin, game, handlers);
  const run = previous.then(start, start);
  laneGame[FLOW_LANE] = run;
  return run;
}

/**
 * @param {() => FlowStep} begin
 * @param {GameApi} game
 * @param {FlowHandlers} handlers
 * @returns {Promise<FlowOutcome>}
 */
async function driveFlow(begin, game, handlers) {
  try {
    return await stepThrough(game, begin(), handlers);
  } catch (err) {
    return failFlow(game, handlers, /** @type {Error | undefined} */ (err)?.message ?? String(err));
  }
}

/**
 * The web side could not carry the flow on: core logs why and ends it with its own sentence.
 * @param {GameApi} game
 * @param {FlowHandlers} handlers
 * @param {string} reason
 * @returns {Promise<FlowOutcome>}
 */
function failFlow(game, handlers, reason) {
  return stepThrough(game, game.flowFail(reason), handlers);
}

/**
 * A step that ends the flow: its handler method (if the platform has one) sees what the step carries,
 * and the outcome names the step.
 * @param {FlowHandlers} handlers
 * @param {import("../types").StepTableEntry} entry
 * @param {FlowStep} step
 * @returns {FlowOutcome}
 */
function endFlow(handlers, entry, step) {
  const { args } = TABLE_ARGS[entry.arg](/** @type {TableStepFields} */ (/** @type {unknown} */ (step)));
  const method = /** @type {((...args: unknown[]) => unknown) | undefined} */ (/** @type {Record<string, unknown>} */ (/** @type {unknown} */ (handlers))[entry.method]);
  method?.apply(handlers, args);
  return /** @type {FlowOutcome} */ ({ kind: entry.step, ...(entry.arg === "text" ? { text: args[0] } : {}) });
}

/**
 * @param {GameApi} game
 * @param {FlowStep} first
 * @param {FlowHandlers} handlers
 * @returns {Promise<FlowOutcome>}
 */
async function stepThrough(game, first, handlers) {
  let step = first;
  while (true) {
    if ("ok" in step && step.ok === false) return failFlow(game, handlers, step.error ?? NO_REASON);
    // Every step core issues has a row in core's table; one without is core and page out of step.
    const entry = stepTable.entryFor(game, /** @type {string} */ (step.step));
    if (!entry) {
      return failFlow(game, handlers, `${UNKNOWN_STEP_PREFIX}${/** @type {{ step: string }} */ (/** @type {unknown} */ (step)).step}`);
    }
    if (entry.answer === stepTable.ANSWER_END) return endFlow(handlers, entry, step);
    step = await answerFromTable(game, handlers, entry, step);
  }
}
