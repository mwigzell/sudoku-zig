// parity.test.mjs — cross-front-end parity, web and Android side: every shared scenario runs through the
// real web shell entries (startup flow, board keys, Edit, File, View and Settings menus) with the browser's
// and Android's step handlers over a fake folder, host and file bridge. Each run must meet the scenario's
// expectations and record the same steps and end state as the native run (`test/parity/native.zig`).

import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import * as androidStepsMod from "./android_steps.js";
import * as saveHandle from "../save_handle.js";
import * as sessionMod from "./session.js";
import * as startupMod from "./startup.js";
import * as stepRunnerMod from "./step_runner.js";
import * as stepTableMod from "./step_table.js";
import * as webStepsMod from "./web_steps.js";
import * as boardMod from "../board.js";
import * as fileMenuMod from "../menus/file_menu.js";
import * as helpViewerMod from "../menus/help_viewer.js";
import * as menuMod from "../menus/menu.js";
import * as pencilModule from "../menus/pencil.js";
import * as settingsMenuMod from "../menus/settings.js";
import * as themeModule from "../menus/theme.js";
import { fakeSettingsDialog, generatingModalStub, loadGame, settleFlow } from "../test_support.mjs";

// The scenario drives the real shell with hand-rolled fakes that carry only the slice each seam reads,
// so the seams' parameter types are loosened here.
const androidSteps = /** @type {any} */ (androidStepsMod);
const webSteps = /** @type {any} */ (webStepsMod);
const board = /** @type {any} */ (boardMod);
const fileMenu = /** @type {any} */ (fileMenuMod);
const menu = /** @type {any} */ (menuMod);
const pencilMod = /** @type {any} */ (pencilModule);
const settingsMenu = /** @type {any} */ (settingsMenuMod);
const themeMod = /** @type {any} */ (themeModule);
const stepRunner = {
  ...stepRunnerMod,
  runCommand: /** @type {(game: any, action: import("../types").ExecAction, handlers: any) => Promise<any>} */ (
    stepRunnerMod.runCommand
  ),
};

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FlowStep} FlowStep */

const SCENARIOS_URL = new URL("../../test/fixtures/parity_scenarios.json", import.meta.url);
const NATIVE_TRANSCRIPTS_URL = new URL("../../../.zig-cache/parity/native.json", import.meta.url);
const SCENARIOS = JSON.parse(readFileSync(SCENARIOS_URL, "utf8"));
/** The fields a scenario may carry: the native runner's parse rejects any other, and so does this one. */
const SCENARIO_FIELDS = new Set([
  "name", "summary", "config", "current_file", "files", "puzzle_line", "world", "answers", "offer_answers", "steps", "expect",
]);
/** The fields the fixture may carry at its top level. */
const FIXTURE_FIELDS = new Set(["flowless_commands", "scenarios"]);
for (const field of Object.keys(SCENARIOS)) assert.ok(FIXTURE_FIELDS.has(field), `fixture: unknown field ${field}`);
for (const scenario of SCENARIOS.scenarios) {
  for (const field of Object.keys(scenario)) {
    assert.ok(SCENARIO_FIELDS.has(field), `fixture: scenario ${scenario.name} has unknown field ${field}`);
  }
}
/** The issue whose declared parity window turns this runner off; empty when parity is on. */
const PARITY_OFF_ISSUE = (process.env.SUDOKU_PARITY_OFF ?? "").trim();

/** Native transcripts, read on first use: inside a window the native run that writes them skips too. */
let nativeTranscripts = null;
function nativeRun() {
  if (nativeTranscripts) return nativeTranscripts;
  assert.ok(
    existsSync(NATIVE_TRANSCRIPTS_URL),
    "native parity transcripts missing: the glue step runs the native tests first (zig build glue)",
  );
  nativeTranscripts = JSON.parse(readFileSync(NATIVE_TRANSCRIPTS_URL, "utf8"));
  return nativeTranscripts;
}

const NATIVE_ENTRY = "native";
const WEB = "web";
const ANDROID = "android";
const PLATFORMS = [WEB, ANDROID];
const PROMPT_TYPES = ["information", "warning", "error"];
const DEFAULT_SAVE_NAME = "sudoku.sud";
/** The engine's own default; the test game otherwise starts dark. */
const NATIVE_DEFAULT_THEME = "system";
/** The file an `import` step's text is read from. */
const IMPORT_NAME = "puzzle.txt";
/** Bytes of a file that is no saved game; the native run writes the same. */
const CORRUPT_TEXT = "this is not a saved game";
const CANCEL = Symbol("cancel");
const ABORT_ERROR = "AbortError";
const FAILED_REASON = "parity: the fake failed this on purpose";
const STEP_FLOW_FAILED = "flow_failed";

const CURRENT_FILE = "./current-file";
const CURRENT_FILE_EXISTS = "./current-file-exists";
const CONFIG_BODY = "./config.json";
const FILENAME_HEADER = "X-Sudoku-Filename";
const FOLDER_HEADER = "X-Sudoku-Folder";
const DELETE_FILE_HEADER = "X-Sudoku-Delete-File";
/** Response header naming which refusal stopped a pointer write, as the served host answers it. */
const REFUSAL_HEADER = "X-Sudoku-Refusal";

/** Response headers naming the refusal kind, the way the host's one answer does. */
const refusalHeaders = (reason) => ({ get: (name) => (name === REFUSAL_HEADER ? reason : null) });

const baseName = (path) => (typeof path === "string" ? path.split("/").pop() : path);

/** Status text with every path cut to its file name: arms name files in their own terms (a folder, a bare name). */
const baseNamesIn = (text) => (typeof text === "string" ? text.replace(/\S*\/(?=[^/\s])/g, "") : text);

/** Drop null and undefined fields: the native transcript leaves them out. */
function compact(value) {
  if (Array.isArray(value)) return value.map(compact);
  if (value && typeof value === "object") {
    const out = {};
    for (const [k, v] of Object.entries(value)) if (v !== null && v !== undefined) out[k] = compact(v);
    return out;
  }
  return value;
}

/**
 * What the web recorder writes into the transcript for each step in core's interface: the fields the
 * step carries, in the transcript's terms. Core's step table names the steps, and `requireDescribers`
 * fails when one has no method here. A step that carries nothing the transcript compares has an empty method.
 * @type {Record<string, (event: Record<string, unknown>, step: any) => void>}
 */
const STEP_DESCRIBERS = {
  describeSave: (event, step) => Object.assign(event, { name: baseName(step.target.locator), replace: step.replace }),
  // The terminal types Save As's file where a picker suggests one, so only `replace` is compared.
  describeSaveAs: (event, step) => Object.assign(event, { replace: step.replace }),
  describeAutosave: (event, step) => STEP_DESCRIBERS.describeSave(event, step),
  describeExportPuzzle: (event, step) => Object.assign(event, { name: baseName(step.name) }),
  describeRestore: () => {},
  describeOpen: () => {},
  describeImportPuzzle: () => {},
  describePastePuzzle: () => {},
  describePromptMessage: (event, step) => {
    Object.assign(event, { type: step.type, title: step.title, text: step.text });
    Object.assign(event, { buttons: step.buttons, dismiss: step.dismiss });
    // The shape of each button and whether the text changes while open: core's, so every arm must see the same.
    Object.assign(event, { icons: step.icons, live: step.live });
  },
  describeGeneratedReady: (event, step) => Object.assign(event, { enabled: step.enabled }),
  describeShowGame: (event, step) =>
    Object.assign(event, {
      status: baseNamesIn(step.text) || null,
      loaded: step.loaded ? true : null,
      stopwatch: step.snapshot.stopwatch.label || null,
    }),
  describeResolveDefaultTarget: () => {},
  describeGenerateGame: (event, step) => Object.assign(event, { difficulty: step.difficulty }),
  describeForgetLocator: (event, step) => Object.assign(event, { delete: step.delete }),
  describePersistConfig: () => {},
  describeCopyPuzzle: () => {},
  describeShowHelp: (event, step) => Object.assign(event, { text: step.focus ?? undefined }),
  describeShowGameInfo: (event, step) => Object.assign(event, { text: step.text }),
  describeShowStatus: (event, step) => Object.assign(event, { text: baseNamesIn(step.text) }),
  describeDone: () => {},
};

/**
 * The describer method for a table entry: "describe" and the handler method's name, capitalised.
 * @param {import("../types").StepTableEntry} entry
 */
function describerName(entry) {
  return `describe${entry.method[0].toUpperCase()}${entry.method.slice(1)}`;
}

/** Fails when core's table has a step the recorder has no describer method for. */
function requireDescribers(game) {
  const missing = game
    .getStepTable()
    .steps.map(describerName)
    .filter((name) => typeof STEP_DESCRIBERS[name] !== "function");
  assert.deepEqual(missing, [], `the parity recorder has no describer for: ${missing.join(", ")}`);
}

/** One step core issued, in the native transcript's terms. */
function describeStep(game, step) {
  const event = { step: step.step };
  const entry = stepTableMod.entryFor(game, step.step);
  if (entry) {
    STEP_DESCRIBERS[describerName(entry)](event, step);
    return event;
  }
  // Not a step: core ended the flow with a failure.
  if (step.ok === false) Object.assign(event, { step: STEP_FLOW_FAILED, error: step.error });
  return event;
}

/** The answer the platform gave, in the native transcript's terms. */
function describeAnswer(input) {
  switch (input.input) {
    case "default_target":
      return { name: baseName(input.target.locator) };
    case "pressed":
      return { pressed: input.index };
    case "wrote":
      if (input.ok) return { wrote: "ok", name: baseName(input.name) };
      return { wrote: input.exists ? "exists" : input.cancelled ? "cancelled" : "failed" };
    case "read":
      return { read: input.ok ? "file" : input.cancelled ? "cancelled" : "failed" };
    case "generated":
      return { generated: input.ok ? "line" : input.cancelled ? "cancelled" : "failed" };
    case "persisted":
    case "copied":
      return { outcome: input.ok ? "ok" : "failed" };
    case "forgot":
      // What the forget did, so a front end that forgets differently fails parity here.
      if (input.ok) return { forgot: "forgotten" };
      return { forgot: input.reason ? `refused:${input.reason}` : "failed" };
    default:
      return null;
  }
}

/** Wrap the game's flow calls so every step core issues, and the answer it gets, is recorded. */
function recordSteps(game) {
  requireDescribers(game);
  const recorder = { events: [], recording: true };
  const issued = (step) => {
    if (recorder.recording) recorder.events.push(describeStep(game, step));
    return step;
  };
  const answered = (answer) => {
    if (!recorder.recording) return;
    const last = recorder.events.at(-1);
    if (last && answer) last.answer = answer;
  };
  const flowStart = game.flowStart.bind(game);
  const commandStart = game.commandStart.bind(game);
  const flowNext = game.flowNext.bind(game);
  const flowRead = game.flowRead.bind(game);
  const flowFail = game.flowFail.bind(game);
  game.flowStart = (start) => issued(flowStart(start));
  game.commandStart = (action) => issued(commandStart(action));
  game.flowNext = (input) => {
    answered(describeAnswer(input));
    return issued(flowNext(input));
  };
  game.flowRead = (bytes, target) => {
    answered({ read: "file" });
    return issued(flowRead(bytes, target));
  };
  game.flowFail = (reason) => {
    answered({ flow_failed: true });
    return issued(flowFail(reason));
  };
  return recorder;
}

/** Bytes of a saved game: `puzzle_line` with the player's `moves` on top. */
async function savedGame(file) {
  if (file.corrupt) return new TextEncoder().encode(CORRUPT_TEXT);
  const game = await loadGame();
  await stepRunner.runCommand(game, { action: "new", difficulty: "easy" }, {
    generateGame: async () => ({ ok: true, line: file.puzzle_line }),
    generatedReady: async (step) => step.continue,
    showGame() {},
    resolveDefaultTarget: () => saveHandle.init(DEFAULT_SAVE_NAME, true),
    autosave: async () => ({ ok: true }),
  });
  for (const m of file.moves ?? []) assert.equal(game.exec({ action: "fill", row: m.row, col: m.col, digit: m.digit }).ok, true);
  const saved = game.toSaveFormat();
  assert.equal(saved.ok, true);
  return saved.bytes;
}

const toBytes = (data) => (typeof data === "string" ? new TextEncoder().encode(data) : new Uint8Array(data));

/**
 * The player's folder, the host and the pickers one run shares. Every platform writes and reads the
 * same folder, so "the file is there" means the same thing on each.
 */
async function makeWorld(scenario) {
  const w = scenario.world ?? {};
  const world = {
    /** @type {Map<string, Uint8Array>} */
    files: new Map(),
    /** @type {Map<string, Uint8Array>} */
    restoreCopies: new Map(),
    /** Player files written, in order. */
    written: [],
    failWrites: new Set(w.fail_writes ?? []),
    failReads: new Set(w.fail_reads ?? []),
    generate: w.generate ?? null,
    /** The clock the stopwatch reads; steps move it on. */
    nowMs: 0,
    settingsFail: w.settings_fail === true,
    /** Which settings cause this host refuses a pointer write for: a folder it cannot use, or a file it cannot write. */
    settingsRefusal: w.settings_unwritable === true ? "settings_unwritable" : w.settings_fail === true ? "settings_unreadable" : null,
    settings: null,
    /** The host's current file, restored at startup. */
    current: null,
    /** What the next picker returns: a name, `CANCEL`, or null for the name it suggests. */
    nextPick: null,
    clipboardText: "",
    pasteFails: false,
    copyFails: false,
    /** Android: the file the bridge holds bound; the bridge keeps it across launches and never lets go. */
    bound: null,
  };
  for (const file of scenario.files ?? []) world.files.set(file.name, await savedGame(file));
  if (scenario.current_file) {
    if (!scenario.current_file.missing) {
      world.files.set(scenario.current_file.name, await savedGame(scenario.current_file));
      world.bound = scenario.current_file.name;
    }
    world.current = scenario.current_file.name;
  }
  world.takePick = (suggested) => {
    const pick = world.nextPick ?? suggested;
    world.nextPick = null;
    return pick;
  };
  world.writeFile = (name, bytes) => {
    if (world.failWrites.has(name)) return { ok: false, error: FAILED_REASON };
    world.files.set(name, bytes);
    world.written.push(name);
    return { ok: true, name };
  };
  world.fetchFn = async (url, init = {}) => {
    const headers = init.headers ?? {};
    const name = headers[FILENAME_HEADER];
    if (url === CURRENT_FILE_EXISTS) return { ok: true, json: async () => ({ exists: world.files.has(name) }) };
    if (url === CURRENT_FILE && init.method === "POST") {
      const bytes = toBytes(init.body);
      if (headers[FOLDER_HEADER] === "data_dir") {
        // A pointer write carries no body: the file stays where the bridge holds it.
        if (init.body !== undefined) world.restoreCopies.set(name, bytes);
        return { ok: true, status: 204 };
      }
      return world.writeFile(name, bytes).ok ? { ok: true, status: 204 } : { ok: false, status: 500 };
    }
    if (url === CURRENT_FILE && init.method === "DELETE") {
      // The served host refuses a pointer write its settings store will not take, before the file
      // is touched, and names the cause so core words the outcome.
      if (world.settingsRefusal) return { ok: false, status: 500, headers: refusalHeaders(world.settingsRefusal) };
      if (headers[DELETE_FILE_HEADER] === "true") world.files.delete(world.current);
      world.current = null;
      return { ok: true, status: 204 };
    }
    if (url === CURRENT_FILE) {
      const bytes = world.restoreCopies.get(world.current) ?? world.files.get(world.current);
      if (!bytes) return { ok: false, status: 404 };
      return { ok: true, arrayBuffer: async () => bytes.slice().buffer };
    }
    if (url === CONFIG_BODY && init.method === "POST") {
      if (world.settingsFail) return { ok: false, status: 500 };
      world.settings = JSON.parse(init.body);
      return { ok: true, status: 204 };
    }
    throw new Error(`unexpected host request: ${init.method ?? "GET"} ${url}`);
  };
  return world;
}

const abort = () => Object.assign(new Error("picker closed"), { name: ABORT_ERROR });

/** A browser file handle onto the world's folder. */
function fileHandle(world, name) {
  return {
    kind: "file",
    name,
    createWritable: async () => {
      if (world.failWrites.has(name)) throw new Error(FAILED_REASON);
      let data = new Uint8Array();
      return {
        write: async (bytes) => {
          data = toBytes(bytes);
        },
        close: async () => {
          world.writeFile(name, data);
        },
      };
    },
    getFile: async () => {
      if (world.failReads.has(name)) throw new Error(FAILED_REASON);
      const bytes = world.files.get(name);
      return { name, arrayBuffer: async () => bytes.slice().buffer };
    },
  };
}

/** The browser window the web steps use: file pickers onto the world's folder, and page hide for the flush. */
function browserWindow(world) {
  const listeners = {};
  const win = {
    showSaveFilePicker: async ({ suggestedName } = /** @type {{ suggestedName?: string }} */ ({})) => {
      const pick = world.takePick(suggestedName);
      if (pick === CANCEL) throw abort();
      return fileHandle(world, pick);
    },
    showOpenFilePicker: async () => {
      const pick = world.takePick(null);
      if (pick === CANCEL) throw abort();
      return [fileHandle(world, pick)];
    },
    addEventListener(type, fn) {
      listeners[type] = fn;
    },
    removeEventListener() {},
    dispatch(type) {
      listeners[type]?.();
    },
  };
  return win;
}

/** The SaveHandle the Java bridge answers for a file it bound, by name. */
function boundTarget(name) {
  return { locator: name, is_default: false, scheme: "media_store", uri: mediaUri(name) };
}

/** The Java file bridge's behaviour (`MainActivity.AndroidFileBridge`) over the world's folder. */
function androidBridge(world) {
  const base64 = (b64) => Uint8Array.from(Buffer.from(b64, "base64"));
  const write = (name, b64, { bind }) => {
    const out = world.writeFile(name, base64(b64));
    if (out.ok && bind) world.bound = name;
    return out.ok && bind ? { ...out, target: boundTarget(name) } : out;
  };
  /** The file core's target names, by its Uri; null when it names none. */
  const targetFile = (target) => (target?.scheme === "media_store" ? target.uri.slice(MEDIA_URI_PREFIX.length) : null);
  const createPicked = (b64, suggested, { bind }) => {
    const pick = world.takePick(suggested);
    if (pick === CANCEL) return { ok: false, cancelled: true };
    return write(pick, b64, { bind });
  };
  const readPicked = ({ bind }) => {
    const pick = world.takePick(null);
    if (pick === CANCEL) return { ok: false, cancelled: true };
    if (world.failReads.has(pick)) return { ok: false, error: FAILED_REASON };
    if (bind) world.bound = pick;
    const read = { ok: true, base64: Buffer.from(world.files.get(pick)).toString("base64"), name: pick };
    return bind ? { ...read, target: boundTarget(pick) } : read;
  };
  return {
    save: (b64, name, target) => {
      const bound = targetFile(target);
      return bound ? write(bound, b64, { bind: true }) : createPicked(b64, name, { bind: true });
    },
    saveAs: (b64, name) => createPicked(b64, name, { bind: true }),
    autosave: (b64, name, target) => {
      const bound = targetFile(target);
      if (bound) return write(bound, b64, { bind: true });
      return write(name, b64, { bind: true });
    },
    readCurrentFile: (target) => {
      const file = targetFile(target);
      if (!file || !world.files.has(file)) return { ok: false };
      return { ok: true, base64: Buffer.from(world.files.get(file)).toString("base64") };
    },
    targetFileExists: (target) => {
      const file = targetFile(target);
      return file !== null && world.files.has(file);
    },
    defaultFileExists: (name) => world.files.has(name),
    exportPuzzle: (b64, name) => createPicked(b64, name, { bind: false }),
    open: () => readPicked({ bind: true }),
    importPuzzle: () => readPicked({ bind: false }),
    // The bridge answers "" when the clipboard cannot be read, as the scenario's failing clipboard does.
    readClipboard: () => (world.pasteFails ? "" : world.clipboardText),
  };
}

const MEDIA_URI_PREFIX = "content://parity/";
/** The Uri the fake bridge gives the file `name`. */
const mediaUri = (name) => `${MEDIA_URI_PREFIX}${name}`;

function makeBtn() {
  return {
    handlers: {},
    addEventListener(type, fn) {
      this.handlers[type] = fn;
    },
    async click() {
      await this.handlers.click?.();
    },
    async change() {
      await this.handlers.change?.();
    },
  };
}

const makeMenuItem = () => ({
  ...makeBtn(),
  setAttribute() {},
  classList: { toggle() {}, add() {}, remove() {}, contains: () => false },
});

const themeRoot = () => ({
  documentElement: { dataset: {} },
  defaultView: { matchMedia: () => ({ matches: false, addEventListener() {} }) },
});

const makeBoard = () => ({ children: [], replaceChildren(...nodes) { this.children = nodes; } });
const createElement = (tag) => ({
  tag,
  classList: { add() {}, remove() {} },
  style: {},
  textContent: "",
  dataset: {},
  setAttribute() {},
  appendChild() {},
  navigateTo() {},
});

/** Scenario answer naming the rightmost button, the one Enter chooses. */
const ANSWER_DEFAULT = "default";
/** Scenario answer naming the button that dismissing the prompt presses (the first when none does). */
const ANSWER_DISMISS = "dismiss";

/**
 * The index of the button a scenario answer names: `default`, `dismiss`, or a button's label in lower case.
 * @param {{ buttons: string[], default: number, dismiss?: number | null }} step
 * @param {string} name
 */
function pressNamed(step, name) {
  if (name === ANSWER_DEFAULT) return step.default;
  if (name === ANSWER_DISMISS) return step.dismiss ?? 0;
  const index = step.buttons.findIndex((label) => label.toLowerCase() === name.toLowerCase());
  assert.ok(index >= 0, `scenario answer ${name} names no button of ${step.buttons}`);
  return index;
}

/** A generating dialog answered from the scenario's `offer_answers` (Continue once they run out). */
function scriptedModal(offerAnswers) {
  return { ...generatingModalStub(), waitForContinue: async () => offerAnswers.shift() ?? "continue" };
}

/** First empty cell and the lowest digit that does not repeat in its row, column or box. */
function firstEmptyLegalFill(snapshot) {
  const at = (r, c) => snapshot.cells[r * 9 + c].value;
  for (let r = 0; r < 9; r += 1) {
    for (let c = 0; c < 9; c += 1) {
      if (at(r, c) !== 0) continue;
      for (let d = 1; d <= 9; d += 1) {
        let clash = false;
        for (let i = 0; i < 9 && !clash; i += 1) {
          const br = Math.floor(r / 3) * 3 + Math.floor(i / 3);
          const bc = Math.floor(c / 3) * 3 + (i % 3);
          clash = at(r, i) === d || at(i, c) === d || at(br, bc) === d;
        }
        if (!clash) return { row: r, col: c, digit: d };
      }
    }
  }
  throw new Error("no legal fill");
}

/**
 * One launch of the shell on `platform`: a fresh game and session, the startup flow, and the menus
 * wired to that platform's step handlers. A relaunch calls this again on the same world.
 */
async function launch(platform, cfg, world, ui) {
  const game = await loadGame(cfg, () => world.nowMs);
  game.generatePuzzle = ({ difficulty }) => {
    if (world.generate === "cancelled") return { ok: false, error: "cancelled" };
    if (world.generate === "failed") return { ok: false, error: FAILED_REASON };
    return { ok: true, line: nativeRun().generated_lines[difficulty] };
  };
  const recorder = recordSteps(game);
  const boot = {
    snapshot: game.getSnapshot(),
    config_table: game.getConfigTable(),
    command_table: game.getCommandTable(),
    startup_save_path: world.current ? CURRENT_FILE : null,
    startup_target: world.current ? saveHandle.init(world.current, false, world.bound === world.current ? mediaUri(world.current) : null) : null,
  };
  const session = sessionMod.createWebSessionFromStartup(boot);
  const win = browserWindow(world);
  const doc = {
    defaultView: win,
    createElement,
    body: { appendChild() {}, removeChild() {} },
    execCommand: () => !world.copyFails,
  };
  const clipboard = {
    readText: async () => {
      if (world.pasteFails) throw new Error(FAILED_REASON);
      return world.clipboardText;
    },
    writeText: async () => {
      if (world.copyFails) throw new Error(FAILED_REASON);
    },
  };
  const options = {
    fetchFn: world.fetchFn,
    statusEl: ui.statusEl,
    promptDialog: ui.promptDialog,
    generatingModal: scriptedModal(ui.offerAnswers),
    win,
    doc,
    clipboard,
    // The scenario draws no viewer: core's `show_help` step is carried out and recorded.
    showHelp: () => {},
  };
  const steps = platform === WEB ? webSteps.webSteps(game, session, options) : androidSteps.androidSteps(game, session, androidBridge(world), options);
  await startupMod.runStartupFlow(game, boot, steps);

  const controls = {
    new: makeBtn(),
    open: makeBtn(),
    import: makeBtn(),
    save: makeBtn(),
    saveAs: makeBtn(),
    export: makeBtn(),
    autoSave: makeBtn(),
    gameInfo: makeBtn(),
    viewLight: makeMenuItem(),
    viewDark: makeMenuItem(),
    viewSystem: makeMenuItem(),
  };
  const difficultyButtons = settingsMenu
    .configRow(session.configTable, "difficulty")
    .choices.map((c) => ({ el: makeBtn(), difficulty: c.name }));
  const marks = pencilMod.wirePencilSwitches(game, session, ui.boardEl, { createElement, steps });
  themeMod.wireThemeMenu(controls, game, session, { root: themeRoot(), steps });
  fileMenu.wireFileMenu(controls, game, ui.boardEl, ui.statusEl, session, { sync() {} }, {
    createElement,
    difficultyDialog: { el: { hidden: true }, buttons: difficultyButtons },
    steps,
  });
  const settingsDialog = fakeSettingsDialog();
  const settingsBtn = makeBtn();
  settingsMenu.wireSettingsMenu(settingsBtn, game, session, settingsDialog.modal, {
    steps,
    createElement: settingsDialog.createElement,
  });
  return { platform, game, session, steps, controls, difficultyButtons, settingsField: settingsDialog.field, settingsBtn, win, recorder, marks };
}

/** Carry out one scenario step through the shell's own entry points. */
async function runStep(run, world, ui, step) {
  const { game, session, steps, controls, settingsField, settingsBtn } = run;
  const edit = (action, selected = null) =>
    menu.handleEditAction(action, game, ui.boardEl, { getSelection: () => selected, navigateTo() {} }, session, createElement, { steps }).done;
  /** File → Settings, then pick `value` in the field's select, or click its checkbox when no value is given. */
  const setting = async (field, value) => {
    await settingsBtn.click();
    const el = settingsField(field);
    if (value !== undefined) el.value = value;
    else el.checked = !el.checked;
    await el.onchange();
  };
  if (step.undo) return edit("undo");
  if (step.redo) return edit("redo");
  if (step.bookmark) return edit("bookmark");
  if (step.rewind) return edit("rewind");
  if (step.hint) return edit("hint");
  if (step.hint_at) return edit("hint", step.hint_at);
  if (step.reset) return edit("reset");
  if (step.solve) return edit("solve");
  if (step.time) return edit("time");
  if (step.stopwatch) {
    const payload = { action: "stopwatch", state: step.stopwatch };
    return board.runBoardCommand(game, payload, { boardEl: ui.boardEl, createElement, steps });
  }
  if (step.paste !== undefined) {
    world.clipboardText = step.paste;
    return menu.handlePastePuzzle(game, session, steps).done;
  }
  if (step.paste_fails) {
    world.pasteFails = true;
    return menu.handlePastePuzzle(game, session, steps).done;
  }
  if (step.copy || step.copy_fails) {
    world.copyFails = step.copy_fails === true;
    return menu.handleCopyPuzzle(game, session, steps);
  }
  if (step.help) return helpViewerMod.runHelp(game, steps);
  if (step.game_info) return controls.gameInfo.click();
  if (step.open) {
    world.files.set(step.open.name, await savedGame(step.open));
    world.nextPick = step.open.name;
    return controls.open.click();
  }
  if (step.open_cancel) {
    world.nextPick = CANCEL;
    return controls.open.click();
  }
  if (step.import !== undefined) {
    world.files.set(IMPORT_NAME, new TextEncoder().encode(step.import));
    world.nextPick = IMPORT_NAME;
    return controls.import.click();
  }
  if (step.import_cancel) {
    world.nextPick = CANCEL;
    return controls.import.click();
  }
  if (step.save) return controls.save.click();
  if (step.save_as !== undefined || step.save_as_cancel) {
    world.nextPick = step.save_as_cancel ? CANCEL : step.save_as;
    return controls.saveAs.click();
  }
  if (step.new) {
    await controls.new.click();
    return run.difficultyButtons.find((b) => b.difficulty === step.new).el.click();
  }
  if (step.export) return controls.export.click();
  if (step.export_cancel) {
    world.nextPick = CANCEL;
    return controls.export.click();
  }
  if (step.toggle_auto_save) return controls.autoSave.click();
  if (step.toggle_region) return setting("show_region");
  if (step.toggle_auto_pencil) return setting("auto_pencil");
  // A tap on a cell is `navigateToCell`; a tap on empty space is `navigateEnd`.
  if (step.navigate_absolute) return board.navigateToCell(game, step.navigate_absolute, { boardEl: ui.boardEl, createElement, steps });
  if (step.navigate_end) return board.navigateEnd(game, { boardEl: ui.boardEl, createElement, steps });
  // An arrow key (Ctrl for a box) sends the direction; core picks the cell.
  if (step.navigate_relative) return board.navigateSelection(game, step.navigate_relative, { boardEl: ui.boardEl, createElement, steps });
  // The pad's Pencil button runs `togglePencilMode`.
  if (step.toggle_pencil_mode) return run.marks.togglePencilMode();
  if (step.set_theme) {
    ({ light: controls.viewLight, dark: controls.viewDark, system: controls.viewSystem })[step.set_theme].click();
    return settleFlow();
  }
  if (step.toggle_warn_solvability) return setting("warn_solvability");
  if (step.set_difficulty) return setting("difficulty", step.set_difficulty);
  if (step.set_log_level) return setting("log_level", step.set_log_level);
  if (step.toggle_auto_restore) return setting("auto_restore");
  if (step.toggle_auto_new) return setting("auto_new");
  const move = step.fill ?? step.clear ?? (step.fill_first_empty ? firstEmptyLegalFill(game.getSnapshot()) : null);
  if (!move) throw new Error(`step not carried out on ${run.platform}: ${JSON.stringify(step)}`);
  return playKey(run, ui, move, step.clear ? "Delete" : String(move.digit));
}

/** Press a play key on the cell at `at`, as the board's keydown and the pad's digits do. */
function playKey(run, ui, at, key) {
  const selection = { getSelection: () => ({ row: at.row, col: at.col }), navigateTo() {} };
  const outcome = board.handlePlayKey(run.game, ui.boardEl, selection, key, createElement, "", { steps: run.steps });
  assert.equal(outcome.handled, true);
  return outcome.done;
}

/** The indices (row * 9 + col) of the cells the page draws hilighted, or null when none. */
function hilightedCells(snapshot) {
  const lit = [];
  snapshot.cells.forEach((c, i) => c.hilight && lit.push(i));
  return lit.length ? lit : null;
}

/** The indices (row * 9 + col) of the cells the page draws as conflicting, givens included, or null when none. */
function conflictingCells(snapshot) {
  const bad = [];
  snapshot.cells.forEach((c, i) => c.conflict && bad.push(i));
  return bad.length ? bad : null;
}

/** The game once the steps are done, in the native transcript's terms. */
function finalState(run, ui) {
  const { game, session } = run;
  const line = game.toPuzzle();
  assert.equal(line.ok, true);
  const legend = game.getSnapshot().legend;
  const config = game.getSnapshot().config;
  return compact({
    cells: new TextDecoder().decode(line.bytes),
    givens: game.getSnapshot().cells.map((c) => (c.given ? "1" : "0")).join(""),
    // The marks the page draws: the snapshot's, which core fills from its drawing rule.
    marks: game.getSnapshot().cells.map((c) => c.marks ?? 0),
    undo: legend.undo,
    redo: legend.redo,
    rewind: legend.rewind,
    status: baseNamesIn(ui.statusEl.textContent) || null,
    // The page draws the selection and its region from the session's snapshot.
    selected: session.snapshot.selected,
    region: session.snapshot.region,
    hilight: hilightedCells(session.snapshot),
    is_pencil: session.snapshot.is_pencil,
    dead_cell: session.snapshot.dead_cell,
    config: {
      difficulty: config.difficulty,
      log_level: config.log_level,
      theme: config.theme,
      show_region: config.show_region,
      warn_solvability: config.warn_solvability,
      auto_restore: config.auto_restore,
      auto_new: config.auto_new,
      auto_save: config.auto_save,
    },
  });
}

/** The scenario's own expectations, checked as the native run checks them. */
function checkExpect(expect, events, world, run, final) {
  const prompts = events.filter((e) => e.step === "prompt_message");
  const offers = events.filter((e) => e.step === "generated_ready");
  if (expect.questions !== undefined) assert.equal(prompts.filter((p) => p.buttons.length > 1).length + offers.length, expect.questions, "questions asked");
  if (expect.errors !== undefined) assert.equal(prompts.filter((p) => p.buttons.length === 1).length, expect.errors, "errors shown");
  if (expect.written) assert.deepEqual(world.written, expect.written, "files written");
  if (expect.stopwatch_labels) {
    assert.deepEqual(events.filter((e) => e.stopwatch).map((e) => e.stopwatch), expect.stopwatch_labels, "stopwatch labels shown");
  }
  if (expect.forget !== undefined) {
    const answers = events.filter((e) => e.step === "forget_locator").map((e) => e.answer?.forgot ?? null);
    assert.deepEqual(answers, [expect.forget], "what the forget answered");
  }
  for (const [key, want] of Object.entries(expect.settings ?? {})) assert.equal(world.settings?.[key], want, `stored ${key}`);
  const legend = run.game.getSnapshot().legend;
  if (expect.legend?.undo !== undefined) assert.equal(legend.undo, expect.legend.undo, "legend undo");
  if (expect.legend?.redo !== undefined) assert.equal(legend.redo, expect.legend.redo, "legend redo");
  if (expect.legend?.rewind !== undefined) assert.equal(legend.rewind, expect.legend.rewind, "legend rewind");
  const cells = run.game.getSnapshot().cells;
  for (const p of expect.probes ?? []) {
    const c = cells[p.row * 9 + p.col];
    assert.equal(c.value, p.value, `probe ${p.row},${p.col} value`);
    assert.equal(c.given, p.given, `probe ${p.row},${p.col} given`);
    if (p.marks !== undefined) assert.equal(c.marks, p.marks, `probe ${p.row},${p.col} marks`);
  }
  // The final state's own `marks` array is the field the transcript carries; pin a literal value
  // so the field is proven populated, not only compared arm against arm.
  for (const fm of expect.final_marks ?? []) {
    assert.equal(final.marks[fm.row * 9 + fm.col], fm.marks, `final marks ${fm.row},${fm.col}`);
  }
  const selected = run.session.snapshot.selected ?? null;
  if (expect.help_focus) {
    const helpEvents = events.filter((e) => e.step === "show_help");
    assert.equal(helpEvents.at(-1)?.text, expect.help_focus, "help focus");
  }
  if (expect.selected) assert.deepEqual(selected, expect.selected, "selected cell");
  if (expect.nothing_selected) assert.equal(selected, null, "nothing selected");
  if (expect.is_pencil !== undefined) assert.equal(run.session.snapshot.is_pencil, expect.is_pencil, "pencil mode");
  if (expect.region) assert.deepEqual(run.session.snapshot.region, expect.region, "shaded region");
  if (expect.hilight) assert.deepEqual(hilightedCells(run.session.snapshot), expect.hilight, "hilighted cells");
  if (expect.nothing_hilighted) assert.equal(hilightedCells(run.session.snapshot), null, "nothing hilighted");
  if (expect.conflicts) assert.deepEqual(conflictingCells(run.session.snapshot), expect.conflicts, "conflicting cells");
  if (expect.dead_cell) assert.deepEqual(run.session.snapshot.dead_cell, expect.dead_cell, "dead fill cell");
  if (expect.no_dead_cell) assert.equal(run.session.snapshot.dead_cell, null, "no dead fill cell");
}

const isSolved = (snapshot) => snapshot.cells.every((c) => c.value !== 0 && !c.conflict);

/** Run `scenario` on `platform`; returns its transcript. */
async function runScenario(scenario, platform) {
  const cfg = { theme: NATIVE_DEFAULT_THEME, ...scenario.config };
  const world = await makeWorld(scenario);
  const answers = [...(scenario.answers ?? [])];
  const offerAnswers = [...(scenario.offer_answers ?? [])];
  const ui = {
    answers,
    offerAnswers,
    /** A button the next prompt presses in place of the scenario's answer. */
    pressNext: /** @type {number | null} */ (null),
    /** Clock time that passes after that press, while the dialog it opens stays up. */
    thenMs: 0,
    /** The time owed to the prompt now showing. */
    dialogMs: 0,
    statusEl: { textContent: "", className: "" },
    promptDialog: {
      show: async (step) => {
        // Time passes while the dialog the last press opened stays up.
        world.nowMs += ui.dialogMs;
        ui.dialogMs = 0;
        if (ui.pressNext !== null) {
          const pressed = ui.pressNext;
          ui.pressNext = null;
          ui.dialogMs = ui.thenMs;
          return pressed;
        }
        if (step.buttons.length === 1) return step.default;
        return pressNamed(step, answers.shift() ?? ANSWER_DEFAULT);
      },
      dismiss() {},
    },
    boardEl: makeBoard(),
  };
  const prevFetch = globalThis.fetch;
  globalThis.fetch = world.fetchFn;
  try {
    let run = await launch(platform, cfg, world, ui);
    const events = run.recorder.events;
    if (scenario.expect?.solved_after_startup !== undefined) {
      assert.equal(isSolved(run.game.getSnapshot()), scenario.expect.solved_after_startup, "solved after startup");
    }
    if (scenario.puzzle_line) {
      run.recorder.recording = false;
      // The setup New is not part of the scenario: it must not consume the scenario's answers.
      const scenarioAnswers = answers.splice(0);
      const scenarioOfferAnswers = offerAnswers.splice(0);
      const generatePuzzle = run.game.generatePuzzle;
      run.game.generatePuzzle = () => ({ ok: true, line: scenario.puzzle_line });
      await stepRunner.runCommand(run.game, { action: "new", difficulty: "easy" }, run.steps);
      run.game.generatePuzzle = generatePuzzle;
      answers.push(...scenarioAnswers);
      offerAnswers.push(...scenarioOfferAnswers);
      run.recorder.recording = true;
      world.written.length = 0;
    }
    for (const step of scenario.steps ?? []) {
      if (step.relaunch) {
        assert.ok(world.written.length > 0, "relaunch needs a written file");
        world.current = world.written.at(-1);
        run = await launch(platform, run.game.getSnapshot().config, world, ui);
        events.push(...run.recorder.events);
        run.recorder.events = events;
        continue;
      }
      if (step.advance_ms) {
        world.nowMs += step.advance_ms;
        continue;
      }
      ui.pressNext = step.press ?? null;
      ui.thenMs = step.then_ms ?? 0;
      ui.dialogMs = step.press === undefined ? (step.then_ms ?? 0) : 0;
      await runStep(run, world, ui, step);
    }
    const final = finalState(run, ui);
    checkExpect(scenario.expect ?? {}, events, world, run, final);
    return { name: scenario.name, events: compact(events), final };
  } finally {
    globalThis.fetch = prevFetch;
  }
}

/** Step kinds each front end received, and the prompt types any of them showed. */
const kindsSeen = { [NATIVE_ENTRY]: new Set(), [WEB]: new Set(), [ANDROID]: new Set() };
const promptTypesSeen = new Set();
const noteKinds = (entry, transcript) => {
  for (const e of transcript.events) {
    kindsSeen[entry].add(e.step);
    if (e.type) promptTypesSeen.add(e.type);
  }
};

/** A transcript with its status texts cut to file names, so a folder an arm names does not count as a difference. */
const withBaseNames = (t) => ({
  events: t.events.map((e) => ({
    ...e,
    ...(e.text === undefined ? {} : { text: baseNamesIn(e.text) }),
    ...(e.status === undefined ? {} : { status: baseNamesIn(e.status) }),
  })),
  final: { ...t.final, ...(t.final.status === undefined ? {} : { status: baseNamesIn(t.final.status) }) },
});

/** Where a transcript first departs from the reference: an event index, else the end state. */
function firstDifference(gotRaw, referenceRaw) {
  const got = withBaseNames(gotRaw);
  const reference = withBaseNames(referenceRaw);
  const at = got.events.findIndex((e, i) => JSON.stringify(e) !== JSON.stringify(reference.events[i]));
  if (at >= 0) return { event: at, got: got.events[at], want: reference.events[at] };
  if (got.events.length !== reference.events.length) {
    const n = Math.min(got.events.length, reference.events.length);
    return { event: n, got: got.events[n] ?? null, want: reference.events[n] ?? null };
  }
  const fields = Object.keys({ ...got.final, ...reference.final }).filter(
    (k) => JSON.stringify(got.final[k]) !== JSON.stringify(reference.final[k]),
  );
  if (fields.length === 0) return {};
  return { final: Object.fromEntries(fields.map((k) => [k, { got: got.final[k], want: reference.final[k] }])) };
}

/** True when `firstDifference` finds anything between two transcripts. */
const firstDifferenceFound = (got, reference) => Object.keys(firstDifference(got, reference)).length > 0;

// The comparison must flag a `final.marks` divergence: after both arms read core's drawing rule,
// the only way they can differ is one arm being fed a different source (the player's own planes).
{
  const drawingRule = { events: [], final: { cells: "0", marks: [0, 0, 1] } };
  const playersOwn = { events: [], final: { cells: "0", marks: [0, 0, 0] } };
  assert.deepEqual(firstDifference(drawingRule, drawingRule), {}, "one drawing rule on both arms agrees");
  assert.deepEqual(
    firstDifference(playersOwn, drawingRule),
    { final: { marks: { got: [0, 0, 0], want: [0, 0, 1] } } },
    "an arm reading the player's own marks differs from one reading the drawing rule",
  );
}

/**
 * Compare every shared scenario's web and Android runs against the native transcript, and check that
 * each front end received the step kinds the matrix says it does. Throws on the first drift.
 */
async function checkParity() {
  const nativeByName = new Map(nativeRun().scenarios.map((t) => [t.name, t]));
  for (const transcript of nativeRun().scenarios) noteKinds(NATIVE_ENTRY, transcript);
  const failures = [];

  assert.ok(SCENARIOS.scenarios.length > 0);
  for (const scenario of SCENARIOS.scenarios) {
    const native = nativeByName.get(scenario.name);
    assert.ok(native, `${scenario.name}: no native transcript; rerun the native tests`);
    const ran = {};
    for (const platform of PLATFORMS) {
      try {
        ran[platform] = await runScenario(scenario, platform);
        noteKinds(platform, ran[platform]);
      } catch (err) {
        failures.push(`${scenario.name} on ${platform}: ${err.message}`);
      }
    }
    const label = native ? NATIVE_ENTRY : WEB;
    const reference = native ?? ran[WEB];
    for (const [platform, transcript] of Object.entries(ran)) {
      if (!reference || reference === transcript) continue;
      if (!firstDifferenceFound(transcript, reference)) continue;
      failures.push(`${scenario.name} on ${platform} differs from ${label}: ${JSON.stringify(firstDifference(transcript, reference))}`);
    }
  }
  assert.deepEqual(failures, [], `parity: ${failures.length} front-end differences:\n${failures.join("\n")}`);

  for (const entry of [NATIVE_ENTRY, ...PLATFORMS]) {
    for (const kind of nativeRun().step_kinds) {
      assert.ok(kindsSeen[entry].has(kind), `parity: no scenario issues the ${kind} step on ${entry}`);
    }
  }
  for (const type of PROMPT_TYPES) assert.ok(promptTypesSeen.has(type), `parity: no scenario shows a ${type} prompt`);
}

// A window's arms speak different contracts while they migrate, and the native run that writes the
// transcripts this runner compares against stops too: prove nothing, and leave the reason on the console.
if (PARITY_OFF_ISSUE !== "") console.info(`expected: parity off (#${PARITY_OFF_ISSUE})`);
else {
  await checkParity();
}
