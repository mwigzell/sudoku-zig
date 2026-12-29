// test_support.mjs — node test helpers: real wasm games, the core flow for fake games, and stubs shared by test files.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import * as glue from "./artifacts/glue.js";
import * as saveHandle from "./save_handle.js";
import * as webSteps from "./flows/web_steps.js";
import * as generating from "./dialogs/generating.js";
import * as stepRunner from "./flows/step_runner.js";

const here = dirname(fileURLToPath(import.meta.url));
const wasmBytes = readFileSync(join(here, "artifacts/artifact.wasm"));

const textGame = await glue.loadArtifact(wasmBytes);
/** Core's generating dialog text, read from the real artifact. */
export const genText = textGame.getGenText();
/** Core's dialog and status text by constant name, read from the real artifact. */
export const coreText = textGame.getCoreText();
/**
 * The board a snapshot holds, without each cell's spoken label: the label also depends on the selection and
 * region, so a test that asks whether the board came back unchanged compares this.
 * @param {import("./types").GameSnapshot} snapshot
 */
export function boardCells(snapshot) {
  return snapshot.cells.map(({ label: _label, ...rest }) => rest);
}

/**
 * A snapshot without its stopwatch: the real artifact reads the wall clock, so two reads of the same game
 * differ by the time between them. A test asking whether two snapshots hold the same game compares these.
 * @param {import("./types").GameSnapshot} snapshot
 */
export function withoutClock(snapshot) {
  return { ...snapshot, stopwatch: null };
}

/** Core's config table, read from the real artifact. */
export const configTable = textGame.getConfigTable();

/** Core's command table, read from the real artifact. */
export const commandTable = textGame.getCommandTable();

/** Fill a core `*_FMT` text's `{s}`/`{c}`/`{d}` placeholders in order. */
export function fillText(fmt, ...args) {
  let i = 0;
  return fmt.replace(/\{[scd]\}/g, () => String(args[i++]));
}

/** A real wasm game bootstrapped like the host does; `config` overrides the defaults. */
export async function loadGame(config = {}, now = () => 0) {
  // A fixed clock by default: saves and snapshots of one game are the same bytes however long the test takes.
  const game = await glue.loadArtifact(wasmBytes, { now });
  const boot = game.bootstrapHostConfig({
    difficulty: "easy",
    log_level: "info",
    theme: "dark",
    show_region: false,
    warn_solvability: false,
    auto_restore: false,
    auto_new: false,
    auto_save: false,
    ...config,
  });
  if (!boot.ok) throw new Error(`game bootstrap failed: ${boot.error}`);
  return game;
}

/** Fresh wasm instance bootstrapped with `autoSave` and any other `config` members, for flow exports only. */
export function loadCoreFlow({ autoSave = false, config = {} } = {}) {
  return loadGame({ auto_save: autoSave, ...config });
}

/**
 * Attach real `flowStart` / `flowNext` to a fake game once; returns the game.
 * `opened` opens a file under that name in the core first (with the media store `openedUri` when given);
 * `newGame` starts a New game there.
 */
export async function withCoreFlow(game, { opened = null, openedUri = null, newGame = false, ...options } = {}) {
  if (typeof game.flowStart === "function") return game;
  const core = await loadCoreFlow(options);
  if (opened) openAs(core, opened, openedUri);
  if (newGame) startNewGame(core);
  game.flowStart = (start) => core.flowStart(start);
  game.commandStart = (action) => core.commandStart(action);
  game.flowNext = (input) => core.flowNext(input);
  game.flowFail = (reason) => core.flowFail(reason);
  game.getCurrentTarget = () => core.getCurrentTarget();
  game.getCoreText = () => core.getCoreText();
  game.getStepTable = () => core.getStepTable();
  game.getCommandTable = () => core.getCommandTable();
  return game;
}

/** A valid one-line puzzle for loads in tests. */
export const PUZZLE_LINE = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";

/**
 * Run a load command on a real wasm game, answering its gather step with `answer(step)`.
 * An autosave the load triggers is answered as a write onto a new file that worked. Core's unsaved-game
 * question, when the game holds unsaved play, is answered Don't save, as a player discarding it would.
 */
function loadNow(game, action, answer) {
  let first = game.commandStart(action);
  if (first.step === "prompt_message" && first.text === coreText.NOT_SAVED_TEXT) {
    first = game.flowNext({ input: "pressed", index: first.buttons.indexOf(coreText.NOT_SAVED_DONT_SAVE_LABEL) });
  }
  let step = answer(first);
  let shown = null;
  while (step.step !== "done" && step.step !== "show_status" && step.step !== "prompt_message") {
    // The load's own show carries `loaded`; a later show of the same game (its file now bound) only brings a newer snapshot.
    if (step.step === "show_game") shown = shown ? { ...shown, snapshot: step.snapshot } : step;
    const input = {
      show_game: { input: "ack" },
      generated_ready: { input: "pressed", index: step.continue },
      resolve_default_target: { input: "default_target", target: saveHandle.init("sudoku.sud", true) },
      autosave: { input: "wrote", ok: true, name: step.target?.locator, target: step.target },
    }[step.step];
    if (!input) break;
    step = game.flowNext(input);
  }
  if (step.step !== "done" && step.step !== "show_status") throw new Error(`${action.action} ended with ${JSON.stringify(step)}`);
  return shown;
}

/** Start a New game from `line` on a real wasm game, as File -> New does once generation finishes. */
export function startNewGame(game, line = PUZZLE_LINE, difficulty = "easy") {
  return loadNow(game, { action: "new", difficulty }, () => game.flowNext({ input: "generated", ok: true, line }));
}

/** Open saved-game `bytes` picked as `name` on a real wasm game; returns the `show_game` step. */
export function openBytes(game, bytes, name = null, uri = null) {
  return loadNow(game, { action: "open" }, () => game.flowRead(bytes, name ? saveHandle.adopted(saveHandle.init(name, false, uri)) : saveHandle.unlabelled()));
}

/** Open the game's own bytes under `name` on a real wasm game, as File -> Open does. */
export function openAs(game, name, uri = null) {
  const saved = game.toSaveFormat();
  if (!saved.ok) throw new Error(`toSaveFormat failed: ${saved.error}`);
  return openBytes(game, saved.bytes, name, uri);
}

/**
 * Run a config command on a real wasm game to its end, as the menus do: show the game, then persist the Config.
 * @param {import("./types").ExecAction} action
 * @returns {object} the `show_game` step
 */
export function runConfigCommand(game, action) {
  const shown = game.commandStart(action);
  if (shown.step !== "show_game") throw new Error(`${action.action} began with ${JSON.stringify(shown)}`);
  const persist = game.flowNext({ input: "ack" });
  if (persist.step !== "persist_config") throw new Error(`${action.action} did not persist: ${JSON.stringify(persist)}`);
  const step = game.flowNext({ input: "persisted", ok: true });
  if (step.step !== "done") throw new Error(`${action.action} ended with ${JSON.stringify(step)}`);
  return shown;
}

/**
 * The cell nodes of a fake play grid, whether or not they sit inside row elements.
 * @param {any} grid
 * @returns {any[]}
 */
export function gridCells(grid) {
  const kids = grid.children ?? grid._children ?? [];
  return kids.flatMap((/** @type {any} */ node) => (node.classList?.contains?.("board-row") ? (node.children ?? node._children ?? []) : [node]));
}

/** A node element fake for generated dialogs: children, dataset, class list, text, listeners as `on<type>`. */
export function fakeElement(tag) {
  return {
    tagName: tag.toUpperCase(),
    children: [],
    dataset: {},
    textContent: "",
    className: "",
    classList: { add() {} },
    attributes: {},
    setAttribute(name, value) {
      this.attributes[name] = value;
    },
    append(...nodes) {
      for (const node of nodes) if (typeof node === "object") this.children.push(node);
    },
    replaceChildren() {
      this.children = [];
    },
    addEventListener(type, fn) {
      this[`on${type}`] = fn;
    },
  };
}

/**
 * A fake File → Settings dialog for `settings.wireSettingsMenu`, plus a lookup of the control generated for a field.
 * @returns {{ modal: import("./types").SettingsModal, createElement: (tag: string) => any, field: (name: string) => any }}
 */
export function fakeSettingsDialog() {
  const modal = asFake({ el: Object.assign(fakeElement("div"), { hidden: true }), fieldsEl: fakeElement("div"), dismissEl: fakeElement("button") });
  const field = (name) => {
    for (const label of /** @type {any} */ (modal.fieldsEl).children) {
      const input = label.children.find((c) => c.dataset.field === name);
      if (input) return input;
    }
    throw new Error(`no Settings control for ${name}`);
  };
  return { modal, createElement: asFake(fakeElement), field };
}

/** Fetch fake answering `/current-file-exists` with `exists` and recording every call. */
export function hostFetch({ exists = false, calls = [] } = {}) {
  const fetchFn = async (url, init = {}) => {
    calls.push({ url, init });
    if (url === "./current-file-exists") return { ok: true, status: 200, json: async () => ({ exists }) };
    return { ok: true, status: 204, json: async () => ({}) };
  };
  return { fetchFn, calls };
}

/** The host write in recorded fetch calls, if any. */
export function postedCurrentFile(calls) {
  return calls.find((call) => call.url === "./current-file");
}

/** Let a flow started without `await` run its async steps to the end. */
export async function settleFlow() {
  for (let i = 0; i < 8; i += 1) await new Promise((resolve) => setTimeout(resolve, 0));
}

/** Generating dialog wired to stub elements; `progressRowsEl` turns on the progress rows. */
export function generatingModalStub(/** @type {{ progressRowsEl?: any }} */ { progressRowsEl } = {}) {
  const el = { hidden: true };
  const continueBtn = makeContinueBtn();
  const cancelBtn = makeContinueBtn();
  return generating.wireGeneratingModal(
    asFake({
      genText,
      el,
      continueBtn,
      cancelBtn,
      retryBtn: makeContinueBtn(),
      spinnerEl: { hidden: true },
      msgEl: { textContent: "" },
      progressRowsEl,
      createElement: progressRowsEl ? () => makeRowEl() : undefined,
    }),
  );
}

/** Wait until the dialog has painted (two animation frames, or one macrotask under node). */
export async function flushDialogPaint() {
  if (typeof requestAnimationFrame === "function") {
    await new Promise((resolve) => {
      requestAnimationFrame(() => requestAnimationFrame(resolve));
    });
    return;
  }
  await new Promise((resolve) => setImmediate(resolve));
}

/** @type {{ action: "fill", row: number, col: number, digit: number }} */
export const FILL_MOVE = { action: "fill", row: 0, col: 2, digit: 4 };

/**
 * Prompt dialog stub: records each prompt core shows and answers with `answer` (dismiss, else the default).
 * @param {(step: import("./types").PromptStep) => number} [answer]
 */
export function promptDialogStub(answer = (step) => step.dismiss ?? step.default) {
  /** @type {import("./types").PromptStep[]} */
  const shown = [];
  return {
    shown,
    show: async (step) => {
      shown.push(step);
      return answer(step);
    },
    dismiss() {},
    get lastText() {
      return shown.at(-1)?.text ?? null;
    },
  };
}

/** A prompt dialog that fails the test if core asks anything. */
export function noPromptDialog(why) {
  return promptDialogStub(() => assert.fail(why));
}

/**
 * One move through the core command flow with `steps` (the browser's by default); core decides what is written.
 * @param {any} game
 * @param {any} session
 * @param {import("./types").StepsOptions & { steps?: import("./types").FlowHandlers }} [opts]
 * @param {import("./types").ExecAction} [move]
 */
export function moveWithAutosave(game, session, opts = {}, move = FILL_MOVE) {
  const { steps, ...options } = opts;
  const handlers = steps ?? webSteps.webSteps(game, session, options);
  return stepRunner.runCommand(game, move, { ...handlers, showGame() {} });
}

function makeContinueBtn() {
  return {
    disabled: false,
    handlers: {},
    addEventListener(type, fn) {
      this.handlers[type] = fn;
    },
    click() {
      this.handlers.click?.();
    },
  };
}

function makeRowEl() {
  return {
    className: "",
    textContent: "",
    hidden: false,
    classList: {
      _set: new Set(),
      add(...n) {
        n.forEach((x) => this._set.add(x));
      },
    },
  };
}

/**
 * Casts a hand-rolled fake to the real type a production seam expects. Fakes implement only
 * the slice the code under test touches, so the cast is the one honest place the gap is named.
 * @template T
 * @param {unknown} fake
 * @returns {T}
 */
export function asFake(fake) {
  return /** @type {T} */ (fake);
}

/** A successful read of `bytes` with no file behind it (a paste, the host's copy), as a `PickResult`. */
export function plainRead(bytes) {
  return { ok: true, bytes, source: saveHandle.unlabelled() };
}
