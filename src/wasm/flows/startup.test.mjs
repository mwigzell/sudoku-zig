// startup.test.mjs — web startup: host config boot and the core startup flow.

import assert from "node:assert/strict";
import * as saveTarget from "../save_target.js";
import * as sessionMod from "./session.js";
import * as startupMod from "./startup.js";
import * as webStepsMod from "./web_steps.js";
import * as board from "../board.js";
import * as support from "../test_support.mjs";
import { asFake, flushDialogPaint, generatingModalStub, hostFetch, loadGame, noPromptDialog, postedCurrentFile, startNewGame, coreText, configTable, fillText } from "../test_support.mjs";

/** A Config in `config.json`'s shape, as the host serves it. */
const PLAYER_CONFIG = {
  difficulty: "medium",
  log_level: "info",
  theme: "dark",
  show_region: false,
  warn_solvability: false,
  auto_restore: false,
  auto_new: false,
  auto_save: false,
  always_replace: true,
  auto_pencil: false,
  show_marks: false,
};

// Fakes carry only the slice the flow reads, so the step builder is loosened here.
const webSteps = /** @type {any} */ (webStepsMod);
const moveWithAutosave = /** @type {any} */ (support.moveWithAutosave);

/**
 * A fake game answering the boot calls with `config`, recording what bootstrap received.
 * @param {any} config
 * @param {any} [recorders]
 * @returns {any}
 */
function bootGame(config, { bootCalls = [], buildInfoCalls = [] } = {}) {
  return {
    bootstrapHostConfig(cfg) {
      bootCalls.push(cfg);
      return { ok: true, msg: "engine ready" };
    },
    logEnabled: () => false,
    setHostBuildInfo: (info) => buildInfoCalls.push(info),
    getState: () => ({ cells: [{ value: 0, given: false, conflict: false }] }),
    getLegend: () => ({ new: true }),
    getConfig: () => config,
    getConfigTable: () => configTable,
  };
}

// ── initializeWebSession: host config boot + host startup policy payload ──
{
  const stored = saveTarget.init("data_dir", "sudoku_save.sud", "other");
  const hostCfg = { config: PLAYER_CONFIG, default_save_filename: "sudoku_save.sud", startup_save_path: "/current-file", startup_target: stored };
  const bootCalls = [];
  const buildInfoCalls = [];
  const game = bootGame(PLAYER_CONFIG, { bootCalls, buildInfoCalls });
  const out = await startupMod.initializeWebSession(game, {
    fetchFn: asFake(async (url) => ({
      ok: true,
      json: async () => (url === "./build-info.json" ? { debug_build: true } : hostCfg),
    })),
  });
  assert.equal(out.ok, true);
  assert.deepEqual(bootCalls, [PLAYER_CONFIG], "the host's config object reaches core unchanged");
  assert.deepEqual(buildInfoCalls, [{ debug_build: true }], "host build facts reach wasm apart from config");
  assert.equal(out.config.difficulty, "medium");
  assert.equal(out.config_table, configTable);
  assert.equal(out.startup_save_path, "/current-file");
  assert.deepEqual(out.startup_target, stored, "the stored target reaches the boot payload");
  assert.equal(out.default_save_filename, "sudoku_save.sud");
}

{
  const hostCfg = { config: PLAYER_CONFIG, default_save_filename: "sudoku_save.sud", startup_save_path: null, startup_target: null };
  const out = await startupMod.initializeWebSession(bootGame(PLAYER_CONFIG), {
    fetchFn: asFake(async () => ({ ok: true, json: async () => hostCfg })),
  });
  assert.equal(out.ok, true);
  assert.equal(out.startup_save_path, null);
}

// ── startup flow: core decides restore / new / idle; the web only fetches, draws and asks ──
const SOLVED_LINE = "483921657967345821251876493548132976729564138136798245372689514814253769695417382";
const OPEN_LINE = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
const WELCOME_STATUS = coreText.IDLE_STARTUP_STATUS;
const HOST_CURRENT_FILE = "/current-file";
/** The pointer route the page itself calls; `HOST_CURRENT_FILE` is core's path for the restore read. */
const CLIENT_CURRENT_FILE = "./current-file";

/** Bytes of a saved game holding `line`. */
async function savedGameBytes(line) {
  const source = await loadGame();
  startNewGame(source, line);
  return source.toSaveFormat().bytes;
}

/**
 * Run the startup flow on a real game with recording handlers.
 * `answers` feeds each `ask`; `generated` answers each `generate_game`.
 */
async function runStartupScenario({ config = {}, currentFile = null, answers = [], generated = [], forgetRefused = null, forgetReason = null, forgetDropped = false } = {}) {
  const game = await loadGame(config);
  const calls = [];
  const fetchFn = async (url, init = {}) => {
    calls.push({ url, init });
    if (url === CLIENT_CURRENT_FILE && init.method === "DELETE") {
      if (forgetDropped) throw new Error("current-file forget failed: dropped connection");
      if (forgetRefused !== null) {
        const refusalHeaders = { get: (name) => (name === "X-Sudoku-Refusal" ? forgetReason : null) };
        return { ok: false, status: 500, text: async () => forgetRefused, headers: refusalHeaders };
      }
      return { ok: true, status: 204 };
    }
    if (url === HOST_CURRENT_FILE) {
      if (!currentFile?.bytes) return { ok: false, status: 404 };
      return { ok: true, arrayBuffer: async () => currentFile.bytes.slice().buffer };
    }
    throw new Error(`unexpected fetch url: ${url}`);
  };
  const shown = [];
  const asked = [];
  const errors = [];
  const generateCalls = [];
  const statusEl = { textContent: "", className: "" };
  const boot = {
    state: game.getState(),
    legend: game.getLegend(),
    config: game.getConfig(),
    config_table: game.getConfigTable(),
    default_save_filename: currentFile?.name ?? "sudoku.sud",
    startup_save_path: currentFile ? HOST_CURRENT_FILE : null,
    startup_target: currentFile ? saveTarget.init("data_dir", currentFile.name) : null,
  };
  const session = sessionMod.createWebSessionFromStartup(boot);
  const promptDialog = {
    show: async (step) => {
      if (step.buttons.length === 1) {
        errors.push(step.text);
        return step.default;
      }
      asked.push(step);
      return answers.shift() === true ? step.default : step.dismiss;
    },
    dismiss() {},
  };
  const steps = {
    ...webSteps.webSteps(game, session, { fetchFn, promptDialog, statusEl }),
    generateGame: async (difficulty) => {
      generateCalls.push(difficulty);
      return generated.shift() ?? { ok: false, error: "no generation scripted" };
    },
  };
  const outcome = await startupMod.runStartupFlow(game, boot, steps, (step) => shown.push({ text: step.text, file: step.file }));
  return { game, session, outcome, calls, shown, asked, errors, generateCalls, fetchFn, statusEl };
}

{
  // No current file and no auto new: the idle board with the welcome line.
  const run = await runStartupScenario({ config: { auto_restore: true } });
  assert.equal(run.outcome.kind, "done");
  assert.deepEqual(run.shown, [{ text: WELCOME_STATUS, file: null }]);
  assert.equal(run.calls.length, 0);
  assert.equal(run.session.boundFilename, null);
}

{
  // Restore: the saved game comes back, labelled with its file, and autosave continues it without asking.
  const bytes = await savedGameBytes(OPEN_LINE);
  const run = await runStartupScenario({
    config: { auto_restore: true, auto_new: true, auto_save: true },
    currentFile: { name: "game.sud", bytes },
  });
  assert.equal(run.outcome.kind, "done");
  assert.equal(run.shown.length, 1);
  assert.equal(run.shown[0].file, "game.sud");
  assert.equal(run.session.boundFilename, "game.sud");
  assert.equal(run.session.state.cells[0].value, 5);
  assert.equal(run.asked.length, 0);
  assert.equal(run.generateCalls.length, 0);

  const host = hostFetch({ exists: true });
  await moveWithAutosave(run.game, run.session, { fetchFn: host.fetchFn, promptDialog: noPromptDialog("a restored game continues its file") });
  assert.equal(postedCurrentFile(host.calls)?.init?.headers?.["X-Sudoku-Filename"], "game.sud");
}

for (const deleteIt of [true, false]) {
  // Restore failure: idle board, one question, then the host forgets (and maybe deletes) the file.
  const run = await runStartupScenario({
    config: { auto_restore: true, auto_new: true },
    currentFile: { name: "game.sud", bytes: null },
    answers: [deleteIt],
  });
  assert.equal(run.outcome.kind, "done");
  assert.deepEqual(run.shown, [{ text: WELCOME_STATUS, file: null }]);
  assert.equal(run.asked.length, 1);
  assert.equal(run.asked[0].title, "Restore failed");
  assert.equal(run.asked[0].text, fillText(coreText.RESTORE_FAILED_FMT, "game.sud"));
  assert.equal(run.asked[0].type, "error");
  assert.deepEqual(run.asked[0].buttons, ["Keep", "Delete"]);
  const forget = run.calls.find((c) => c.init.method === "DELETE");
  assert.ok(forget, "the host must forget the current file");
  assert.equal(forget.init.headers["X-Sudoku-Delete-File"], deleteIt ? "true" : undefined);
  assert.equal(run.generateCalls.length, 0, "a failed restore never falls back to a new game");
}

{
  // Unreadable bytes are a restore failure too.
  const run = await runStartupScenario({
    config: { auto_restore: true },
    currentFile: { name: "game.sud", bytes: new Uint8Array([1, 2, 3]) },
    answers: [false],
  });
  assert.equal(run.asked[0].title, "Restore failed");
}

{
  // Restored game already solved: core asks; New game generates at the saved difficulty.
  const bytes = await savedGameBytes(SOLVED_LINE);
  const run = await runStartupScenario({
    config: { auto_restore: true, auto_new: true, difficulty: "hard" },
    currentFile: { name: "game.sud", bytes },
    answers: [true],
    generated: [{ ok: true, line: OPEN_LINE }],
  });
  assert.equal(run.outcome.kind, "done");
  assert.equal(run.asked[0].title, "Puzzle solved");
  assert.equal(run.asked[0].type, "information");
  assert.equal(run.asked[0].buttons[run.asked[0].default], "New game");
  assert.deepEqual(run.generateCalls, ["hard"]);
  assert.equal(run.shown.length, 2);
  assert.equal(run.session.state.cells[0].value, 5);
}

{
  // Restored game already solved, Keep: the solved board stays.
  const bytes = await savedGameBytes(SOLVED_LINE);
  const run = await runStartupScenario({
    config: { auto_restore: true, auto_new: true },
    currentFile: { name: "game.sud", bytes },
    answers: [false],
  });
  assert.equal(run.outcome.kind, "done");
  assert.equal(run.generateCalls.length, 0);
  assert.equal(run.session.state.cells[0].value, 4);
}

{
  // Restored game already solved with auto_new off: no question, the solved board just shows.
  const bytes = await savedGameBytes(SOLVED_LINE);
  const run = await runStartupScenario({
    config: { auto_restore: true },
    currentFile: { name: "game.sud", bytes },
  });
  assert.equal(run.outcome.kind, "done");
  assert.equal(run.asked.length, 0);
  assert.equal(run.generateCalls.length, 0);
  assert.equal(run.session.state.cells[0].value, 4);
}

{
  // Auto new: core imports the generated line itself.
  const run = await runStartupScenario({ config: { auto_new: true, difficulty: "medium" }, generated: [{ ok: true, line: OPEN_LINE }] });
  assert.equal(run.outcome.kind, "done");
  assert.deepEqual(run.generateCalls, ["medium"]);
  assert.equal(run.shown.length, 1);
  assert.notEqual(run.shown[0].text, WELCOME_STATUS);
  assert.equal(run.session.state.cells[0].value, 5);
}

{
  // Auto new cancelled: straight to the idle board.
  const run = await runStartupScenario({ config: { auto_new: true }, generated: [{ ok: false, cancelled: true }] });
  assert.equal(run.outcome.kind, "done");
  assert.deepEqual(run.shown, [{ text: WELCOME_STATUS, file: null }]);
  assert.equal(run.errors.length, 0);
}

{
  // Auto new failed: the idle board, then the error; boot itself does not fail.
  const run = await runStartupScenario({ config: { auto_new: true }, generated: [{ ok: false, error: "worker crashed" }] });
  assert.equal(run.outcome.kind, "done");
  assert.deepEqual(run.shown, [{ text: WELCOME_STATUS, file: null }]);
  assert.deepEqual(run.errors, [coreText.GENERATE_FAILED_MSG]);
}

{
  // The web generate_game step hands core the line; Continue still closes the modal.
  const game = {
    getConfig: () => ({ difficulty: "easy", log_level: "info" }),
    generatePuzzle: ({ difficulty }) => ({ ok: true, line: (difficulty === "medium" ? "2" : "1").repeat(81) }),
  };
  const modal = generatingModalStub();
  const steps = webSteps.webSteps(game, {}, { generatingModal: modal });
  const running = steps.generateGame("medium");
  await flushDialogPaint();
  assert.equal(modal.el.hidden, false, "startup generation waits for Continue");
  modal.continueBtn.click();
  const out = await running;
  assert.equal(out.ok, true);
  assert.equal(out.line, "2".repeat(81));
}

{
  // Boot needs a value for every row of core's config table.
  for (const row of configTable.rows) {
    const cfg = { ...PLAYER_CONFIG };
    delete cfg[row.field];
    assert.throws(() => startupMod.assertWebBootConfig(cfg, configTable), new RegExp(`missing ${row.field}`));
  }
  assert.doesNotThrow(() => startupMod.assertWebBootConfig(PLAYER_CONFIG, configTable));
}

for (const key of ["config", "default_save_filename", "startup_save_path", "startup_target"]) {
  const hostCfg = { config: PLAYER_CONFIG, default_save_filename: "sudoku_save.sud", startup_save_path: null, startup_target: null };
  delete hostCfg[key];
  assert.throws(() => startupMod.assertHostStartupConfig(hostCfg), new RegExp(`missing ${key}`));
}

// A forget the host refuses: core owns the outcome, so its sentence lands in the status line and the
// startup flow ends; the page neither decides the flow's fate nor words the refusal.
{
  const refused = await runStartupScenario({
    config: { auto_restore: true },
    currentFile: { name: "game.sud", bytes: null },
    answers: [true],
    forgetRefused: coreText.SETTINGS_REFUSED_MSG,
    forgetReason: "settings_unreadable",
  });
  assert.equal(refused.outcome.kind, "show_status", "core ends the flow on its sentence");
  assert.equal(refused.outcome.text, coreText.SETTINGS_REFUSED_MSG, "the flow ends with core's sentence");
  assert.equal(refused.shown.at(-1).text, WELCOME_STATUS, "the idle board is drawn before the forget");
  assert.equal(refused.statusEl.textContent, coreText.SETTINGS_REFUSED_MSG, "the status line shows core's sentence");
  assert.deepEqual(refused.errors, [], "core ends the flow with its sentence, not an error prompt");

  // A forget the host accepts adds nothing: core's own status stands and no failure is reported.
  const healthy = await runStartupScenario({
    config: { auto_restore: true },
    currentFile: { name: "game.sud", bytes: null },
    answers: [true],
  });
  assert.equal(healthy.outcome.kind, "done");
  assert.equal(healthy.statusEl.textContent, WELCOME_STATUS, "an accepted forget leaves core's status alone");
  assert.deepEqual(healthy.errors, []);
}

// A forget that fails without a refusal kind — a bare 500 or a dropped connection — is not a settings
// refusal, so no repair sentence is true of it: core ends the flow on its generic failure, not on a
// repair the player cannot carry out.
/** @type {[string, any][]} */
const FORGET_FAILURES = [
  ["a bare 500", { forgetRefused: "" }],
  ["a dropped connection", { forgetDropped: true }],
];
for (const [what, options] of FORGET_FAILURES) {
  const run = await runStartupScenario({
    config: { auto_restore: true },
    currentFile: { name: "game.sud", bytes: null },
    answers: [true],
    ...options,
  });
  assert.equal(run.outcome.kind, "show_status", `core ends the flow on its own sentence (${what})`);
  assert.equal(run.outcome.text, coreText.FORGET_FAILED_MSG, `core words the failure (${what})`);
  assert.equal(run.statusEl.textContent, coreText.FORGET_FAILED_MSG, `the status line shows the failure (${what})`);
  assert.deepEqual(run.errors, [], `no failure is reported for ${what}`);
  assert.notEqual(run.outcome.text, coreText.SETTINGS_REFUSED_MSG, `no repair sentence for ${what}`);
  assert.notEqual(run.outcome.text, coreText.SETTINGS_WRITE_FAILED_MSG, `no repair sentence for ${what}`);
}

// A media store file the host remembers is made the bridge's current file, whether or not Auto Restore reads it.
{
  const calls = [];
  const bridge = asFake(/** @type {unknown} */ ({ setCurrentFile: (/** @type {string} */ uri, /** @type {string} */ name) => calls.push([uri, name]) }));
  const uri = "content://media/external/file/42";
  startupMod.rememberStartupFile(bridge, saveTarget.init("data_dir", "game.sud", null, uri));
  assert.deepEqual(calls, [[uri, "game.sud"]]);

  startupMod.rememberStartupFile(bridge, saveTarget.init("data_dir", "game.sud"));
  startupMod.rememberStartupFile(bridge, null);
  startupMod.rememberStartupFile(undefined, saveTarget.init("data_dir", "game.sud", null, uri));
  assert.equal(calls.length, 1, "a path target, no target, or no bridge tells the bridge nothing");
}
