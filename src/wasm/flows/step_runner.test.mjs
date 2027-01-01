// step_runner.test.mjs — core save/autosave/startup/command flows driven through the web step runner (real wasm).

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as stepRunnerMod from "./step_runner.js";
import * as clientLog from "../client_log.js";
import * as hostApi from "../host_api.js";
import * as saveHandle from "../save_handle.js";
import { textRead } from "./steps.js";
import { asFake, plainRead, loadCoreFlow, loadGame, openAs, PUZZLE_LINE, startNewGame, coreText, fillText, withoutClock } from "../test_support.mjs";

/** A sudoku.coach Current State: 25 givens, 28 digits the player entered, marks on A1 of 2 and 9. */
const COACH_STATE =
  "SCv7_32_f2ebakiddf1j037t5uv3c1npbfkjapfcnrhtg89k4o2440j9afccdvnr4j3uiegqfbd9tc95bcfuuaf4aeq57ltsegfl3r6b88ecevksku9thfuife6c6stc5vnq442jdgbffb8gdlrojgt1detj7p89c1s07o104jft5llkgf3p5329hs33019iri9c5mf4e8egcl30n50691jaikh8kfo6676aee6tho84g1g9u2mb9l302h1cjki8ta6uo32ih4j4r9kme74sroqg0fmko9nous4qlm7nakuj8najjshv6e75kk3eid2an1dtloflfiu3p9t8q95ev99ib834g1l4m4ef1r5qg395n6r22oiucej5qoj2tu452oopvan489nnvhs1b6sdn1kipksnuflb64traoqlp5cbsab9v6j75pejf2eauvv96ra8k1ppus85vnrctiqqc";

/**
 * Record a prompt the way these tests read it: a one-button message as its type and text, a question as
 * `ask` with its title, text and buttons, answered with its default when `yes`, else by dismissing it.
 */
function recordPrompt(log, step, yes) {
  if (step.buttons.length === 1) {
    log.push([step.type, step.text]);
    return step.default;
  }
  log.push(["ask", step.title, step.text, step.buttons]);
  return yes ? step.default : step.dismiss;
}

/** The startup flow's start on a host current file, with the stored target the page restores it as. */
const STARTUP_START = /** @type {import("../types").FlowStart} */ ({
  flow: stepRunnerMod.FLOW_STARTUP,
  path: "/current-file",
  target: saveHandle.init("game.sud", false),
});

/**
 * Handlers that record every step and answer from the options; `exists` makes a write without `replace` find its file there.
 * @param {any} [options]
 * @returns {any}
 */
function recordingHandlers({ exists = false, yes = false, write = (name) => ({ ok: true, name, target: saveHandle.init(name, false) }), defaultName = "sudoku.sud", defaultIsDefault = true } = {}) {
  const log = [];
  const writeStep = (step) => ({ target, replace }) => {
    const name = target.locator;
    log.push([step, name, replace]);
    if (exists && !replace) return { ok: false, exists: true };
    return write(name);
  };
  return {
    log,
    resolveDefaultTarget: () => {
      log.push(["default"]);
      return saveHandle.init(defaultName, defaultIsDefault);
    },
    promptMessage: (step) => recordPrompt(log, step, yes),
    save: writeStep("save"),
    saveAs: writeStep("save_as"),
    autosave: writeStep("autosave"),
    exportPuzzle: (name) => {
      log.push(["export_puzzle", name]);
      return write(name);
    },
    showGame: () => {},
    showStatus: (text) => log.push(["status", text]),
  };
}

/** @type {import("../types").ExecAction & { row: number, digit: number }} */
const FILL = { action: "fill", row: 0, col: 2, digit: 4 };
/** @type {import("../types").ExecAction} */
const SAVE = { action: "save" };
/** @type {import("../types").ExecAction} */
const SAVE_AS = { action: "save_as" };
// Fake handlers carry only the steps the flow reaches, so the handlers parameter is loosened here.
const stepRunner = {
  ...stepRunnerMod,
  runCommand: /** @type {(game: any, action: import("../types").ExecAction, handlers: any, onShown?: any) => Promise<any>} */ (
    stepRunnerMod.runCommand
  ),
};
const DEFAULT = ["default"];

/** Recording handlers whose default target is `game.sud`, a file the platform does not call its default. */
const saveHandlers = (options = {}) => recordingHandlers({ defaultName: "game.sud", defaultIsDefault: false, ...options });

const NOT_SAVED = coreText.WRITE_CANCELLED_MSG;
const REPLACE_BUTTONS = [coreText.REPLACE_CONFIRM_CANCEL_LABEL, coreText.REPLACE_CONFIRM_OK_LABEL];
const REPLACE_ASK = ["ask", coreText.REPLACE_CONFIRM_TITLE, fillText(coreText.REPLACE_CONFIRM_FMT, "game.sud"), REPLACE_BUTTONS];

// Save with no current file names the default target, writes and reports the core status text.
{
  const core = await loadCoreFlow();
  const handlers = saveHandlers({ exists: false });
  const outcome = await stepRunner.runCommand(core, SAVE, handlers);
  assert.deepEqual(handlers.log, [DEFAULT, ["save", "game.sud", false], ["status", fillText(coreText.SAVED_TO_FMT, "game.sud")]]);
  assert.deepEqual(outcome, { kind: "show_status", text: fillText(coreText.SAVED_TO_FMT, "game.sud") });
}

// Save after New onto a file already there asks once; declining writes nothing.
{
  const core = await loadCoreFlow();
  startNewGame(core);
  const handlers = saveHandlers({ exists: true, yes: false });
  const outcome = await stepRunner.runCommand(core, SAVE, handlers);
  assert.deepEqual(handlers.log, [DEFAULT, ["save", "game.sud", false], REPLACE_ASK, ["status", NOT_SAVED]]);
  assert.equal(outcome.kind, "show_status");
}

// Accepting the replace question writes with replace; the next Save continues the file without asking.
{
  const core = await loadCoreFlow();
  const accept = saveHandlers({ exists: true, yes: true });
  await stepRunner.runCommand(core, SAVE, accept);
  assert.deepEqual(accept.log, [DEFAULT, ["save", "game.sud", false], REPLACE_ASK, ["save", "game.sud", true], ["status", fillText(coreText.SAVED_TO_FMT, "game.sud")]]);
  const again = saveHandlers({ exists: true });
  await stepRunner.runCommand(core, SAVE, again);
  assert.deepEqual(again.log, [["save", "game.sud", false], ["save", "game.sud", true], ["status", fillText(coreText.SAVED_TO_FMT, "game.sud")]]);
}

// Save As suggests the opened file and asks before replacing it; after New it asks too.
{
  const core = await loadCoreFlow();
  openAs(core, "game.sud");
  const continuing = saveHandlers({ exists: true, yes: true });
  await stepRunner.runCommand(core, SAVE_AS, continuing);
  assert.deepEqual(continuing.log, [["save_as", "game.sud", false], REPLACE_ASK, ["save_as", "game.sud", true], ["status", fillText(coreText.SAVED_TO_FMT, "game.sud")]]);
  startNewGame(core);
  const detached = saveHandlers({ exists: true, yes: false });
  await stepRunner.runCommand(core, SAVE_AS, detached);
  assert.deepEqual(detached.log, [["save_as", "game.sud", false], REPLACE_ASK, ["status", NOT_SAVED]]);
}

// The name the platform actually wrote becomes the status and the current file.
{
  const core = await loadCoreFlow({ autoSave: true });
  const handlers = saveHandlers({ write: () => ({ ok: true, name: "picked.sud", target: saveHandle.init("picked.sud", false) }) });
  await stepRunner.runCommand(core, SAVE_AS, handlers);
  assert.deepEqual(handlers.log.at(-1), ["status", fillText(coreText.SAVED_TO_FMT, "picked.sud")]);
  const autosave = recordingHandlers({ exists: true });
  await stepRunner.runCommand(core, FILL, autosave);
  assert.deepEqual(autosave.log, [["autosave", "picked.sud", false], ["autosave", "picked.sud", true]], "autosave continues the saved file");
}

// A write answered with a name and no target is shown by that name; the current file is not replaced.
{
  const core = await loadCoreFlow({ autoSave: true });
  await stepRunner.runCommand(core, SAVE_AS, saveHandlers());
  const named = saveHandlers({ write: () => ({ ok: true, name: "picked.sud" }) });
  await stepRunner.runCommand(core, SAVE_AS, named);
  assert.deepEqual(named.log.at(-1), ["status", fillText(coreText.SAVED_TO_FMT, "picked.sud")]);
  const autosave = recordingHandlers();
  await stepRunner.runCommand(core, FILL, autosave);
  assert.deepEqual(autosave.log, [["autosave", "game.sud", false]], "autosave still follows the file it had");
}

// An export answered with a name and no target is shown by that name.
{
  const core = await loadCoreFlow();
  const exported = saveHandlers({ write: () => ({ ok: true, name: "puzzle.txt" }) });
  await stepRunner.runCommand(core, { action: "export" }, exported);
  assert.deepEqual(exported.log.at(-1), ["status", fillText(coreText.EXPORTED_TO_FMT, "puzzle.txt")]);
}

// Each command issues its own step, so the platform needs no knowledge of the command.
{
  const writes = (handlers) => handlers.log.filter(([step]) => step !== "default" && step !== "status").map(([step]) => step);
  const core = await loadCoreFlow({ autoSave: true });
  const saveAs = saveHandlers();
  await stepRunner.runCommand(core, SAVE_AS, saveAs);
  assert.deepEqual(writes(saveAs), ["save_as"]);
  const autosave = recordingHandlers();
  await stepRunner.runCommand(core, FILL, autosave);
  assert.deepEqual(writes(autosave), ["autosave"]);
  const exported = recordingHandlers();
  await stepRunner.runCommand(core, { action: "export" }, exported);
  assert.deepEqual(writes(exported), ["export_puzzle"]);
  const core2 = await loadCoreFlow();
  const save = saveHandlers();
  await stepRunner.runCommand(core2, SAVE, save);
  assert.deepEqual(writes(save), ["save"]);
}

// While Auto Save is on the legend offers no Save, so no front end sends one.
{
  const core = await loadCoreFlow({ autoSave: true });
  assert.equal(core.getSnapshot().legend.save, false);
}

// A picker the user closed ends quietly; a failed write shows core's sentence and only logs the thrown message.
{
  const core = await loadCoreFlow();
  const closed = saveHandlers({ write: () => ({ ok: false, cancelled: true }) });
  assert.deepEqual(await stepRunner.runCommand(core, SAVE, closed), { kind: "done" });
  const failed = saveHandlers({
    write: () => {
      throw new Error("disk full");
    },
  });
  const logged = [];
  const originalError = console.error;
  console.error = (line) => logged.push(line);
  clientLog.useCore(core);
  core.setLogListener(clientLog.coreLine);
  try {
    await stepRunner.runCommand(core, SAVE, failed);
  } finally {
    core.setLogListener(null);
    console.error = originalError;
  }
  assert.deepEqual(failed.log.at(-1), ["error", coreText.SAVE_FAILED_MSG]);
  assert.ok(logged.some((line) => String(line).includes("disk full")), "the thrown message is logged as an error");
}

// A board-changing command says what it did: the fill's own sentence reaches the page's status bar.
{
  const core = await loadCoreFlow({ autoSave: false });
  const handlers = recordingHandlers();
  const shown = [];
  handlers.showGame = (step) => shown.push(step.text);
  await stepRunner.runCommand(core, FILL, handlers);
  assert.deepEqual(shown, [fillText(coreText.FILLED_FMT, "C1", FILL.digit)], "the fill's sentence names the cell first");
}

// A move's first autosave with no current file resolves the default target, then asks when that file is there.
{
  const core = await loadCoreFlow({ autoSave: true, config: { always_replace: false } });
  const handlers = recordingHandlers({ exists: true, yes: false });
  const outcome = await stepRunner.runCommand(core, FILL, handlers);
  assert.deepEqual(handlers.log, [
    ["default"],
    ["autosave", "sudoku.sud", false],
    ["ask", coreText.REPLACE_CONFIRM_TITLE, fillText(coreText.REPLACE_CONFIRM_FMT, "sudoku.sud"), REPLACE_BUTTONS],
  ]);
  assert.deepEqual(outcome, { kind: "done" }, "declined autosave ends without a status");
}

// Autosave off: after showing the move core ends the command before any platform work.
{
  const core = await loadCoreFlow({ autoSave: false });
  const handlers = recordingHandlers();
  assert.deepEqual(await stepRunner.runCommand(core, FILL, handlers), { kind: "done" });
  assert.deepEqual(handlers.log, []);
}

// A handler that throws outside a write ends the flow with core's sentence, not the thrown message; the next flow still runs.
{
  const core = await loadCoreFlow();
  const broken = saveHandlers();
  broken.resolveDefaultTarget = () => {
    throw new Error("host unreachable");
  };
  assert.deepEqual(await stepRunner.runCommand(core, SAVE, broken), { kind: "done" });
  assert.deepEqual(broken.log.at(-1), ["error", coreText.UNEXPECTED_INPUT_MSG]);
  const next = saveHandlers();
  await stepRunner.runCommand(core, SAVE, next);
  assert.deepEqual(next.log.at(-1), ["status", fillText(coreText.SAVED_TO_FMT, "game.sud")]);
}

// Core logs every failure the platform reports, with the platform's reason, once.
{
  /** Core's log lines while `run` drives a flow on a fresh core. */
  async function coreLines(run, options) {
    const core = await loadCoreFlow(options);
    const lines = [];
    core.setLogListener((level, scope, text) => lines.push({ level, scope, text }));
    try {
      await run(core);
    } finally {
      core.setLogListener(null);
    }
    return lines;
  }
  const reason = "platform reason 1";
  const failing = () => ({ ok: false, error: reason });
  const throwing = () => {
    throw new Error(reason);
  };
  const cases = {
    "save write": (core) => stepRunner.runCommand(core, SAVE, saveHandlers({ write: failing })),
    "save write throws": (core) => stepRunner.runCommand(core, SAVE, saveHandlers({ write: throwing })),
    "default target throws": (core) => {
      const handlers = saveHandlers();
      handlers.resolveDefaultTarget = throwing;
      return stepRunner.runCommand(core, SAVE, handlers);
    },
    "export write": (core) =>
      stepRunner.runCommand(core, { action: "export" }, saveHandlers({ write: failing })),
  };
  for (const [name, run] of Object.entries(cases)) {
    const lines = await coreLines(run);
    const hits = lines.filter((l) => l.text.includes(reason));
    assert.equal(hits.length, 1, `${name}: one core line with the reason, got ${JSON.stringify(lines)}`);
    assert.ok(["warn", "err"].includes(hits[0].level), `${name}: logged as a failure, got ${hits[0].level}`);
  }
}

/**
 * Handlers that answer every prompt with its default and keep its text in `texts`.
 * @returns {any}
 */
function promptTexts() {
  const texts = [];
  return {
    texts,
    promptMessage: (step) => {
      texts.push(step.text);
      return step.default;
    },
  };
}

/**
 * Startup handlers that record each step; `read` and `generated` script the platform results.
 * @param {any} [options]
 * @returns {any}
 */
function startupRecorder({ read, generated, yes = false } = {}) {
  const log = [];
  return {
    log,
    restore: (path) => {
      log.push(["read", path]);
      if (read instanceof Error) throw read;
      return read;
    },
    showGame: (step) => log.push(["show", step.text, step.snapshot.file_label]),
    promptMessage: (step) => recordPrompt(log, step, yes),
    generateGame: (difficulty) => {
      log.push(["generate", difficulty]);
      return generated;
    },
    generatedReady: (step) => step.continue,
    forgetLocator: (forget) => log.push(["forget", forget.path, forget.delete]),
  };
}

const WELCOME = coreText.IDLE_STARTUP_STATUS;

// restore bytes go to core through flowRead; the restored game is shown with its file name.
{
  const source = await loadGame();
  startNewGame(source);
  const game = await loadGame({ auto_restore: true });
  const handlers = startupRecorder({ read: plainRead(source.toSaveFormat().bytes) });
  const outcome = await stepRunner.runFlow(game, STARTUP_START, handlers);
  assert.equal(outcome.kind, "done");
  assert.deepEqual(handlers.log[0], ["read", "/current-file"]);
  assert.equal(handlers.log[1][0], "show");
  assert.equal(handlers.log[1][2], "game.sud");
}

// A throwing reader is a failed read: idle board, delete question, forget without deleting.
{
  const game = await loadGame({ auto_restore: true });
  const handlers = startupRecorder({ read: new Error("network down") });
  await stepRunner.runFlow(game, STARTUP_START, handlers);
  assert.deepEqual(handlers.log.map((entry) => entry.slice(0, 2)), [
    ["read", "/current-file"],
    ["show", WELCOME],
    ["ask", "Restore failed"],
    ["forget", "/current-file"],
  ]);
  assert.equal(handlers.log[1][2], coreText.UNSAVED_FILE_LABEL);
  assert.equal(handlers.log[3][2], false);
}

// The page does not judge the host's refusal kind: it hands the value on and core's boundary rejects one
// it does not know, ending the flow on core's unexpected-answer prompt.
{
  const game = await loadGame({ auto_restore: true });
  const handlers = {
    ...startupRecorder({ read: new Error("network down"), yes: true }),
    forgetLocator: () => ({ ok: false, reason: "store_said_no", error: "current-file forget failed: 500" }),
  };
  await stepRunner.runFlow(game, STARTUP_START, handlers);
  assert.deepEqual(handlers.log.at(-1), ["error", coreText.UNEXPECTED_INPUT_MSG], "core is the one that rejects an unknown kind");
}

// generate_game reports the line, cancellation, or failure to core.
{
  const line = "530070000600195000098000060800060003400803001700020006060000280000419005000080079";
  const ok = startupRecorder({ generated: { ok: true, line } });
  assert.equal((await stepRunner.runFlow(await loadGame({ auto_new: true, difficulty: "medium" }), { flow: stepRunner.FLOW_STARTUP }, ok)).kind, "done");
  assert.deepEqual(ok.log[0], ["generate", "medium"]);
  assert.notEqual(ok.log[1][1], WELCOME);

  const cancelled = startupRecorder({ generated: { ok: false, cancelled: true } });
  await stepRunner.runFlow(await loadGame({ auto_new: true }), { flow: stepRunner.FLOW_STARTUP }, cancelled);
  assert.deepEqual(cancelled.log, [["generate", "easy"], ["show", WELCOME, coreText.UNSAVED_FILE_LABEL]]);

  // Retry on the offered puzzle makes core ask for another one at the same difficulty.
  const choices = ["retry", "continue"];
  const retried = startupRecorder();
  retried.generateGame = (difficulty) => {
    retried.log.push(["generate", difficulty]);
    return { ok: true, line };
  };
  retried.generatedReady = (step) => step[choices.shift()];
  await stepRunner.runFlow(await loadGame({ auto_new: true, difficulty: "medium" }), { flow: stepRunner.FLOW_STARTUP }, retried);
  assert.deepEqual(retried.log.slice(0, 2), [["generate", "medium"], ["generate", "medium"]]);
  assert.notEqual(retried.log[2][1], WELCOME);

  // Cancel on the offered puzzle drops it: startup ends on the idle board.
  const dropped = startupRecorder({ generated: { ok: true, line } });
  dropped.generatedReady = (step) => step.cancel;
  await stepRunner.runFlow(await loadGame({ auto_new: true }), { flow: stepRunner.FLOW_STARTUP }, dropped);
  assert.deepEqual(dropped.log, [["generate", "easy"], ["show", WELCOME, coreText.UNSAVED_FILE_LABEL]]);

  // The page's Generating buttons are matched to core's offer by label, so their text must be core's labels.
  let offered = null;
  const probe = startupRecorder({ generated: { ok: true, line } });
  probe.generatedReady = (step) => {
    offered = step;
    return step.continue;
  };
  await stepRunner.runFlow(await loadGame({ auto_new: true }), { flow: stepRunner.FLOW_STARTUP }, probe);
  const pageHtml = readFileSync(new URL("../artifacts/page.html", import.meta.url), "utf8");
  const pageLabels = [...pageHtml.matchAll(/id="generating-modal-(?:cancel|retry|continue)"[^>]*>([^<]*)</g)].map((m) => m[1]);
  assert.deepEqual(pageLabels, offered.enabled);

  const failed = startupRecorder({ generated: { ok: false } });
  const outcome = await stepRunner.runFlow(await loadGame({ auto_new: true }), { flow: stepRunner.FLOW_STARTUP }, failed);
  assert.equal(outcome.kind, "done");
  assert.deepEqual(failed.log.at(-1), ["error", coreText.GENERATE_FAILED_MSG]);
}

// A command runs end to end in core: show_game carries what the adapter draws, then
// persist_config hands core's Config over; failures and throws come back as core's sentence.
{
  const game = await loadGame({ theme: "dark" });
  const shown = [];
  const persisted = [];
  const errors = [];
  const handlers = asFake({
    showGame: (step) => shown.push(step),
    persistConfig: (config) => {
      persisted.push(config.theme);
      return { ok: true };
    },
    promptMessage: (step) => {
      errors.push(step.text);
      return step.default;
    },
  });
  assert.deepEqual(await stepRunner.runCommand(game, { action: "set_config", field: "theme", value: "light" }, handlers), { kind: "done" });
  assert.equal(shown[0].snapshot.config.theme, "light");
  assert.equal(shown[0].snapshot.legend.fill, true);
  assert.equal(shown[0].snapshot.cells.length, 81);
  assert.deepEqual(persisted, ["light"]);

  const failed = await stepRunner.runCommand(game, { action: "set_config", field: "show_region", value: true }, {
    ...handlers,
    persistConfig: () => ({ ok: false }),
  });
  assert.deepEqual(failed, { kind: "done" });

  const thrown = await stepRunner.runCommand(game, { action: "set_config", field: "show_region", value: false }, {
    ...handlers,
    persistConfig: () => {
      throw new Error("offline");
    },
  });
  assert.deepEqual(thrown, { kind: "done" });
  assert.deepEqual(errors, [coreText.PERSIST_FAILED_MSG, coreText.PERSIST_FAILED_MSG]);
  assert.equal(game.getSnapshot().config.show_region, false, "two toggles leave the setting where it started");
}

// A command core rejects ends with its error and shows nothing.
{
  const game = await loadGame();
  const shown = [];
  const prompts = promptTexts();
  const outcome = await stepRunner.runCommand(game, { action: "undo" }, { showGame: (step) => shown.push(step), ...prompts });
  assert.equal(outcome.kind, "done");
  assert.equal(prompts.texts.length, 1);
  assert.equal(shown.length, 0);
}

// open hands core the picked bytes and name; closing the picker clears the status; a failed pick is core's error, then clears it.
{
  const source = await loadGame();
  startNewGame(source);
  const bytes = source.toSaveFormat().bytes;
  const game = await loadGame();
  const shown = [];
  const picks = [];
  const prompts = promptTexts();
  const handlers = (pick) => ({ open: pick, importPuzzle: pick, showGame: (step) => shown.push(step), ...prompts });

  const opened = await stepRunner.runCommand(game, { action: "open" }, handlers((path) => {
    picks.push(path);
    return { ok: true, bytes, source: saveHandle.adopted(saveHandle.init("game.sud", false)) };
  }));
  assert.deepEqual(opened, { kind: "done" });
  assert.deepEqual(picks, [null]);
  assert.equal(shown[0].loaded, true);
  assert.equal(shown[0].snapshot.file_label, "game.sud");
  assert.equal(shown[0].text, fillText(coreText.OPENED_FMT, "game.sud"));

  // A pick answered with a name and no target labels the game by that name and adopts no file.
  const named = [];
  await stepRunner.runCommand(await loadGame(), { action: "open" }, {
    open: () => ({ ok: true, bytes, source: saveHandle.named("picked.sud") }),
    showGame: (step) => named.push(step),
    ...prompts,
  });
  assert.equal(named[0].snapshot.file_label, coreText.UNSAVED_FILE_LABEL);
  assert.equal(named[0].text, fillText(coreText.OPENED_FMT, "picked.sud"));

  const loadEnded = { kind: stepRunner.OUTCOME_SHOW_STATUS, text: coreText.LOAD_ENDED_STATUS };
  assert.deepEqual(await stepRunner.runCommand(game, { action: "import" }, handlers(() => ({ ok: false, cancelled: true }))), loadEnded);
  const failed = await stepRunner.runCommand(game, { action: "import" }, handlers(() => ({ ok: false, error: "unreadable" })));
  assert.deepEqual(failed, loadEnded);
  assert.deepEqual(prompts.texts, [coreText.IMPORT_FAILED_MSG]);
  assert.equal(shown.length, 1, "a cancelled or failed pick shows nothing");
}

// paste_puzzle hands core the clipboard text; a denied read is core's error and keeps the board.
{
  const game = await loadGame();
  const shown = [];
  const pasted = await stepRunner.runCommand(game, { action: "paste" }, {
    pastePuzzle: () => plainRead(new TextEncoder().encode(PUZZLE_LINE)),
    showGame: (step) => void shown.push(step),
  });
  assert.deepEqual(pasted, { kind: "done" });
  assert.equal(shown[0].text, coreText.PASTED_MSG);
  const before = game.getSnapshot();
  const prompts = promptTexts();
  const denied = await stepRunner.runCommand(game, { action: "paste" }, { pastePuzzle: () => ({ ok: false, error: "denied" }), ...prompts });
  assert.deepEqual(denied, { kind: stepRunner.OUTCOME_SHOW_STATUS, text: coreText.LOAD_ENDED_STATUS });
  assert.deepEqual(prompts.texts, [coreText.PASTE_FAILED_MSG]);
  assert.deepEqual(withoutClock(game.getSnapshot()), withoutClock(before));
}

// Paste and Import hand core the text untrimmed: every blank marker reads, surrounding whitespace is a wrong length.
{
  const game = await loadGame();
  const markers = "0.X*_ ";
  const blanks = Array.from({ length: 81 }, (_, i) => markers[i % markers.length]);
  blanks[0] = " ";
  blanks[80] = " ";
  blanks[7] = "5";
  const bytes = new TextEncoder().encode(blanks.join(""));
  const shown = [];
  for (const action of ["paste", "import"]) {
    const outcome = await stepRunner.runCommand(game, asFake({ action }), {
      pastePuzzle: () => plainRead(bytes),
      importPuzzle: () => plainRead(bytes),
      showGame: (step) => shown.push(step),
    });
    assert.deepEqual(outcome, { kind: "done" }, `${action} accepts every blank marker`);
  }
  assert.equal(game.getSnapshot().cells[7].value, 5);

  const padded = new TextEncoder().encode(`${PUZZLE_LINE}\n`);
  const prompts = promptTexts();
  const rejected = await stepRunner.runCommand(game, { action: "paste" }, { pastePuzzle: () => plainRead(padded), ...prompts });
  assert.deepEqual(rejected, { kind: stepRunner.OUTCOME_SHOW_STATUS, text: coreText.LOAD_ENDED_STATUS });
  assert.deepEqual(prompts.texts, [coreText.PUZZLE_LENGTH_MSG]);
}

// Text another app shares reaches Paste as a read answer: core decodes a sudoku.coach state, the page only carries it.
{
  const game = await loadGame();
  const sharedText = `https://sudoku.coach/en/play/${COACH_STATE}`;
  const outcome = await stepRunner.runCommand(game, { action: "paste" }, { pastePuzzle: () => textRead(sharedText), showGame: () => {} });
  assert.deepEqual(outcome, { kind: "done" });
  const cells = game.getSnapshot().cells;
  assert.equal(cells.filter((c) => c.value !== 0).length, 53, "25 givens and 28 digits the player entered");
  assert.equal(cells[0].marks, 258, "A1 keeps the player's marks 2 and 9");
}

// A failure the host could not repair arrives with its system message in a header, and that message
// is what core's one log line carries: the page hands on the host's reason, not only the status.
{
  const game = await loadGame({ auto_restore: true });
  const lines = [];
  game.setLogListener((level, scope, text) => lines.push({ level, scope, text }));
  const headers = { get: (name) => (name === "X-Sudoku-Failure" ? "OutOfMemory" : null) };
  const handlers = {
    ...startupRecorder({ read: new Error("network down"), yes: true }),
    forgetLocator: (forget) => hostApi.forgetLocator(forget.delete, async () => asFake({ ok: false, status: 500, headers })),
  };
  try {
    await stepRunner.runFlow(game, STARTUP_START, handlers);
  } finally {
    game.setLogListener(null);
  }
  const hits = lines.filter((line) => line.text.includes("OutOfMemory"));
  assert.equal(hits.length, 1, `one core line names the host's reason, got ${JSON.stringify(lines)}`);
  assert.ok(hits[0].text.includes("500"), "the status rides with the reason");
  assert.ok(["warn", "err"].includes(hits[0].level), `logged as a failure, got ${hits[0].level}`);
}

console.log("step_runner.test.mjs OK");
