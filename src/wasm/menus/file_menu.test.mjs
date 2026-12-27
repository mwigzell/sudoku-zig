// file_menu.test.mjs — File menu session contract on the browser's step handlers.

import assert from "node:assert/strict";
import * as saveHandle from "../save_handle.js";
import * as fileMenu from "./file_menu.js";
import * as sessionMod from "../flows/session.js";
import * as webSteps from "../flows/web_steps.js";
import { asFake, plainRead, PUZZLE_LINE, noPromptDialog, promptDialogStub, hostFetch, loadGame, moveWithAutosave, openAs, postedCurrentFile, startNewGame, withCoreFlow, coreText, configTable, fakeElement, fillText } from "../test_support.mjs";
import * as settings from "./settings.js";
import * as menuBar from "./menu_bar.js";

function makeBtn() {
  return {
    disabled: false,
    handlers: {},
    addEventListener(type, fn) {
      this.handlers[type] = fn;
    },
    async click() {
      const r = this.handlers.click?.();
      if (r != null && typeof r.then === "function") await r;
      return r;
    },
  };
}

function makeBoard() {
  return { children: [], replaceChildren(...nodes) { this.children = nodes; } };
}

function makeRenderElement() {
  return asFake((tag) => ({ tag, classList: { add() {}, remove() {} }, textContent: "", dataset: {}, setAttribute() {}, appendChild() {} }));
}

/**
 * File menu over `game` with the browser's step handlers; `generated` answers New and records
 * the difficulty, the rest of `options` reach `webSteps` (pick, download, exportText, ...).
 */
/** @param {any} controls @param {any} game @param {any} session @param {{ statusEl?: any, difficultyDialog?: any, generated?: any[], [option: string]: any }} [opts] */
function wireFile(controls, game, session, { statusEl = makeStatus(), difficultyDialog = { el: { hidden: true }, buttons: [] }, generated = [], ...options } = {}) {
  const difficulties = [];
  const steps = {
    ...webSteps.webSteps(game, session, {
      statusEl,
      download() {},
      pick: async () => ({ ok: false, cancelled: true }),
      ...options,
    }),
    generateGame: async (difficulty) => {
      difficulties.push(difficulty);
      return generated.shift() ?? { ok: true, line: PUZZLE_LINE };
    },
    generatedReady: async (step) => step.continue,
  };
  fileMenu.wireFileMenu(controls, game, asFake(makeBoard()), statusEl, session, asFake({ sync() {} }), {
    difficultyDialog,
    createElement: makeRenderElement(),
    steps,
  });
  return { difficulties, steps };
}

/** New's difficulty buttons as the page wires them: one per choice of the table's difficulty row, by name. */
const DIFFICULTY_BUTTONS = settings
  .configRow(configTable, settings.DIFFICULTY_FIELD)
  .choices.map((c) => ({ label: c.label, difficulty: c.name }));

// ── New's buttons are generated from the table: core's label, the choice's name ──
{
  const container = fakeElement("div");
  const buttons = fileMenu.buildDifficultyButtons(asFake(container), configTable, asFake(fakeElement));
  assert.deepEqual(buttons.map((b) => [b.difficulty, b.el.textContent]), DIFFICULTY_BUTTONS.map((d) => [d.difficulty, d.label]));
  assert.equal(container.children.length, buttons.length);
  assert.equal(buttons[0].el.className, "new-difficulty-btn");
}

function makeStatus() {
  return { textContent: "", className: "" };
}

function easyDialog() {
  return { el: { hidden: true }, buttons: DIFFICULTY_BUTTONS.map((d) => ({ ...d, el: makeBtn() })) };
}

{
  // New then Save: the generated game goes through the host to the handle's file; no picker, one write.
  const game = await loadGame();
  const session = { legend: { new: true, save: true }, snapshot: { cells: [] } };
  let downloaded = null;
  const statusEl = makeStatus();
  const controls = { new: makeBtn(), save: makeBtn() };
  const difficultyDialog = easyDialog();
  wireFile(controls, game, session, {
    statusEl,
    difficultyDialog,
    download(bytes, name) {
      downloaded = { bytes, name };
    },
  });
  controls.new.click();
  assert.equal(difficultyDialog.el.hidden, false);
  await difficultyDialog.buttons[0].el.click();
  assert.equal(difficultyDialog.el.hidden, true, "difficulty dismissed after the pick");
  assert.equal(session.snapshot.cells[0].value, 5, "board shows the generated puzzle");
  const host = hostFetch();
  const prevFetch = globalThis.fetch;
  globalThis.fetch = asFake(host.fetchFn);
  await controls.save.click();
  globalThis.fetch = asFake(prevFetch);
  assert.equal(downloaded, null, "Save never opens a picker or downloads");
  const hosted = postedCurrentFile(host.calls);
  assert.deepEqual([...hosted.init.body], [...game.toSaveFormat().bytes], "one write of the game through the host");
  assert.equal(hosted.init.headers["X-Sudoku-Filename"], coreText.DEFAULT_SAVE_FILE);
  assert.equal(host.calls.filter((call) => call.url === "./current-file").length, 1, "no second copy");
  assert.equal(game.getCurrentTarget()?.locator, coreText.DEFAULT_SAVE_FILE, "core holds the written file");
  assert.equal(statusEl.textContent, fillText(coreText.SAVED_TO_FMT, coreText.DEFAULT_SAVE_FILE), "core composes the save status");
}

{
  // Game Info (menu row or the file label) runs core's command; core's sentences show in the prompt dialog.
  const game = await loadGame();
  startNewGame(game);
  const session = { legend: { game_info: true }, snapshot: { cells: [] } };
  const dialog = promptDialogStub();
  const controls = { gameInfo: makeBtn(), currentFile: makeBtn() };
  wireFile(controls, game, session, { promptDialog: dialog });
  await controls.currentFile.click();
  assert.equal(dialog.shown.length, 1, "the label presses the Game Info row");
  const shown = dialog.shown[0];
  assert.equal(shown.type, "information");
  assert.deepEqual(shown.buttons, [coreText.OK_LABEL]);
  assert.ok(shown.text.includes(coreText.GAME_INFO_UNSAVED_TEXT), "core words the facts");
  await controls.gameInfo.click();
  assert.equal(dialog.shown.length, 2);
  session.legend.game_info = false;
  await controls.gameInfo.click();
  assert.equal(dialog.shown.length, 2, "a greyed row sends nothing");
}

{
  // Save As writes the player's file once and never the host's, and binds nothing.
  const game = await loadGame();
  const session = { legend: { save_as: true }, snapshot: { cells: [] } };
  const controls = { saveAs: makeBtn() };
  const fetchCalls = [];
  const prevFetch = globalThis.fetch;
  globalThis.fetch = asFake(async (url, init) => {
    fetchCalls.push({ url, init });
    return { ok: true, status: 204 };
  });
  let downloaded = null;
  wireFile(controls, game, session, {
    download(bytes, name) {
      downloaded = { bytes, name };
    },
  });
  await controls.saveAs.click();
  globalThis.fetch = asFake(prevFetch);
  assert.equal(downloaded?.name, coreText.DEFAULT_SAVE_FILE);
  assert.equal(postedCurrentFile(fetchCalls), undefined, "save as writes no host copy");
  assert.equal(game.getCurrentTarget(), null, "the saved name is not bound");
}

{
  // Save after Open writes the opened file through the host, not the default name.
  const game = await loadGame();
  openAs(game, "opened.sud");
  const session = { legend: { save: true }, snapshot: { cells: [] } };
  let downloaded = null;
  const controls = { save: makeBtn() };
  const host = hostFetch();
  wireFile(controls, game, session, {
    fetchFn: host.fetchFn,
    download(bytes, name) {
      downloaded = { bytes, name };
    },
  });
  await controls.save.click();
  assert.equal(downloaded, null, "Save never downloads");
  const hosted = postedCurrentFile(host.calls);
  assert.equal(hosted.init.headers["X-Sudoku-Filename"], "opened.sud");
}

{
  // New opens the difficulty dialog; the picked difficulty reaches core's generate step.
  const game = await loadGame();
  const session = { snapshot: { cells: [] }, legend: { new: true } };
  const difficultyDialog = easyDialog();
  const controls = { new: makeBtn() };
  const { difficulties } = wireFile(controls, game, session, { difficultyDialog });
  controls.new.click();
  assert.equal(difficultyDialog.el.hidden, false, "New opens the difficulty dialog");
  assert.equal(difficulties.length, 0, "no puzzle generated until a difficulty is picked");
  await difficultyDialog.buttons[1].el.click();
  assert.equal(difficultyDialog.el.hidden, true, "dialog closes after a pick");
  assert.deepEqual(difficulties, ["medium"], "the picked difficulty is generated");
  assert.equal(session.snapshot.cells[0].value, 5, "board resets to the generated game");
}

{
  // A failed generation surfaces core's error; the board stays.
  const game = await loadGame();
  const session = { snapshot: { cells: [] }, legend: { new: true } };
  const prompts = promptDialogStub();
  const difficultyDialog = easyDialog();
  wireFile({ new: makeBtn() }, game, session, { difficultyDialog, promptDialog: prompts, generated: [{ ok: false, error: "gen failed" }] });
  await difficultyDialog.buttons[0].el.click();
  assert.equal(prompts.shown.length, 1, "error modal shown");
  assert.equal(prompts.lastText, coreText.GENERATE_FAILED_MSG);
  assert.deepEqual(session.snapshot.cells, []);
}

{
  // The file label follows the game core shows.
  const game = await loadGame();
  const session = { snapshot: { cells: [] }, legend: { new: true } };
  const difficultyDialog = easyDialog();
  const label = { textContent: "stale.sud" };
  const prevDocument = globalThis.document;
  globalThis.document = asFake({ getElementById: (id) => (id === sessionMod.CURRENT_FILE_DESKTOP_ID ? label : null) });
  wireFile({ new: makeBtn() }, game, session, { difficultyDialog });
  await difficultyDialog.buttons[2].el.click();
  globalThis.document = prevDocument;
  assert.equal(label.textContent, coreText.UNSAVED_FILE_LABEL, "a new game has no file");
}

// After an Import the label follows core: unsaved with Auto Save off, the default file once Auto Save writes the game.
for (const autoSave of [false, true]) {
  const game = await loadGame({ auto_save: autoSave });
  const session = { legend: { import: true }, snapshot: { cells: [] }, config: { auto_save: autoSave } };
  const label = { textContent: "mark.sud" };
  const importBtn = makeBtn();
  const prevDocument = globalThis.document;
  globalThis.document = asFake({ getElementById: (id) => (id === sessionMod.CURRENT_FILE_DESKTOP_ID ? label : null) });
  wireFile({ import: importBtn }, game, session, {
    fetchFn: hostFetch().fetchFn,
    pick: async () => ({ ok: true, bytes: new TextEncoder().encode(PUZZLE_LINE), source: saveHandle.named("puzzle.txt") }),
  });
  await importBtn.click();
  globalThis.document = prevDocument;
  const expected = autoSave ? coreText.DEFAULT_SAVE_FILE : coreText.UNSAVED_FILE_LABEL;
  assert.equal(label.textContent, expected, `label after an import with Auto Save ${autoSave ? "on" : "off"}`);
}

{
  const session = { snapshot: { cells: [] }, legend: {} };
  const game = await loadGame();
  const newBtn = makeBtn();
  const difficultyDialog = easyDialog();
  const { difficulties } = wireFile({ new: newBtn }, game, session, { difficultyDialog });
  newBtn.click();
  assert.equal(difficultyDialog.el.hidden, true, "legend.new off → dialog stays closed");
  assert.equal(difficulties.length, 0, "legend.new off → no generation");
}

{
  assert.deepEqual(DIFFICULTY_BUTTONS.map((d) => d.difficulty), ["easy", "medium", "hard"]);
  let chosen = null;
  const dialog = {
    el: { hidden: true },
    buttons: DIFFICULTY_BUTTONS.map((d) => ({ ...d, el: makeBtn() })),
  };
  fileMenu.wireDifficultyDialog(asFake(dialog), (difficulty) => {
    chosen = difficulty;
  });
  await dialog.buttons[2].el.click();
  assert.equal(chosen, "hard");
  assert.equal(dialog.el.hidden, true);
}

{
  let chosen = null;
  const dialog = {
    el: { hidden: false },
    buttons: DIFFICULTY_BUTTONS.map((d) => ({ ...d, el: makeBtn() })),
    cancelBtn: makeBtn(),
  };
  fileMenu.wireDifficultyDialog(asFake(dialog), (difficulty) => {
    chosen = difficulty;
  });
  await dialog.cancelBtn.click();
  assert.equal(dialog.el.hidden, true);
  assert.equal(chosen, null);
}

// Import loads a valid one-line puzzle file and resets the board
{
  const game = await loadGame();
  const session = {
    legend: { import: true },
    snapshot: { cells: [] },
  };
  const prompts = promptDialogStub();
  const importBtn = makeBtn();
  wireFile({ import: importBtn }, game, session, {
    promptDialog: prompts,
    pick: async (opts) => {
      assert.equal(opts.accept, ".txt,text/plain", "puzzle picker targets text files");
      return { ok: true, bytes: new TextEncoder().encode(PUZZLE_LINE), source: saveHandle.named("puzzle.txt") };
    },
  });
  await importBtn.click();
  assert.equal(session.snapshot.cells[0].value, 5, "board resets from the imported puzzle");
  assert.equal(prompts.shown.length, 0, "no error modal on success");
}

// Import with an invalid file surfaces core's error; the board stays intact
{
  const game = await loadGame();
  const session = {
    legend: { import: true },
    snapshot: { cells: [{ value: 2, given: true, conflict: false }] },
  };
  const prompts = promptDialogStub();
  const before = JSON.stringify(session.snapshot);
  const importBtn = makeBtn();
  wireFile({ import: importBtn }, game, session, {
    promptDialog: prompts,
    pick: async () => ({ ok: true, bytes: new TextEncoder().encode("oops"), source: saveHandle.named("bad.txt") }),
  });
  await importBtn.click();
  assert.equal(prompts.shown.length, 1, "error modal opens on invalid import");
  assert.match(prompts.lastText, /81/);
  assert.equal(JSON.stringify(session.snapshot), before, "board untouched after failed import");
}

// Import ▸ Saved game reads the picked file once: nothing is bound to it
{
  const game = await loadGame();
  const source = await loadGame();
  startNewGame(source);
  const session = { legend: { open: true }, snapshot: { cells: [] } };
  const openBtn = makeBtn();
  wireFile({ open: openBtn }, game, session, {
    pick: async () => ({ ok: true, bytes: source.toSaveFormat().bytes, source: saveHandle.named("picked.sud") }),
  });
  await openBtn.click();
  assert.equal(session.snapshot.cells[0].value, 5);
}

// Import is a no-op when the legend does not offer it
{
  let picked = false;
  const session = { legend: {}, snapshot: { cells: [] } };
  const importBtn = makeBtn();
  wireFile({ import: importBtn }, await loadGame(), session, {
    pick: async () => {
      picked = true;
      return { ok: true };
    },
  });
  await importBtn.click();
  assert.equal(picked, false, "no picker when legend.import is off");
}


// Export writes bytes from toPuzzle via the text save path
{
  const lineBytes = new TextEncoder().encode("003020600900305001001806400008102900700000008006708200002609500800203009005010300");
  const session = {
    legend: { [menuBar.LEGEND_WIRE_EXPORT]: true },
    snapshot: { cells: [{ value: 1, given: true, conflict: false }] },
  };
  let saved = null;
  const game = {
    toPuzzle() {
      return plainRead(lineBytes);
    },
  };
  const exportBtn = makeBtn();
  const statusEl = { textContent: "", className: "" };
  await withCoreFlow(game);
  wireFile({ export: exportBtn }, game, session, {
    statusEl,
    exportText: async (bytes, name) => {
      assert.equal(name, "puzzle.txt");
      saved = bytes;
      return { ok: true, filename: "puzzle.txt" };
    },
  });
  await exportBtn.click();
  assert.deepEqual([...saved], [...lineBytes], "save receives toPuzzle bytes");
  assert.equal(statusEl.textContent, fillText(coreText.EXPORTED_TO_FMT, "puzzle.txt"), "core owns the export status");
}

// Export failure surfaces error; the board is unchanged
{
  const session = {
    legend: { [menuBar.LEGEND_WIRE_EXPORT]: true },
    snapshot: { cells: [{ value: 2, given: true, conflict: false }] },
  };
  const game = {
    toPuzzle() {
      return plainRead(new TextEncoder().encode("x".repeat(81)));
    },
  };
  const prompts = promptDialogStub();
  const before = JSON.stringify(session.snapshot);
  const exportBtn = makeBtn();
  await withCoreFlow(game);
  wireFile({ export: exportBtn }, game, session, {
    promptDialog: prompts,
    exportText: async () => ({ ok: false, error: "export: write failed" }),
  });
  await exportBtn.click();
  assert.equal(prompts.shown.length, 1);
  assert.equal(prompts.lastText, coreText.EXPORT_FAILED_MSG);
  assert.equal(JSON.stringify(session.snapshot), before);
}

// Export is a no-op when the legend does not offer it
{
  let called = false;
  const exportBtn = makeBtn();
  wireFile({ export: exportBtn }, { toPuzzle() { called = true; return { ok: true }; } }, { legend: {}, snapshot: { cells: [] } }, {
    exportText: async () => { throw new Error("must not run"); },
  });
  await exportBtn.click();
  assert.equal(called, false);
}

// First autosave with nothing bound writes the host default file only: no Save As, no download.
{
  let downloads = 0;
  let picks = 0;
  const hostWrites = [];
  const session = {
    legend: {},
    snapshot: { cells: [] },
    config: { auto_save: true },
  };
  const game = { toSaveFormat: () => ({ ok: true, bytes: new Uint8Array([4, 2]) }) };
  await withCoreFlow(game, asFake({ autoSave: true }));
  const host = hostFetch();
  const fetchFn = async (url, init) => {
    if (url === "./current-file") hostWrites.push([...new Uint8Array(init.body)]);
    return host.fetchFn(url, init);
  };
  const { steps } = wireFile({}, game, session, {
    fetchFn,
    download() {
      downloads += 1;
    },
    pick: async () => {
      picks += 1;
      return { ok: false, cancelled: true };
    },
  });
  await moveWithAutosave(game, session, { steps });
  assert.equal(downloads, 0, "autosave must not download");
  assert.equal(picks, 0, "autosave must not open a picker");
  assert.deepEqual(hostWrites, [[4, 2]]);
}

// Open, Save As, Import and Export never bind a file on the web: with Auto Save on, every host write
// names the default file, the one after them is a single host write, and nothing is picked or
// downloaded by it.
{
  const game = await loadGame({ auto_save: true });
  const source = await loadGame();
  startNewGame(source);
  const savedBytes = source.toSaveFormat().bytes;
  const puzzleBytes = new TextEncoder().encode(PUZZLE_LINE);
  const picked = [savedBytes, puzzleBytes];
  const exported = [];
  const downloads = [];
  const host = hostFetch();
  const session = {
    legend: { open: true, save_as: true, import: true, export: true },
    snapshot: { cells: [] },
    config: { auto_save: true },
  };
  const controls = { open: makeBtn(), saveAs: makeBtn(), import: makeBtn(), export: makeBtn() };
  const { steps } = wireFile(controls, game, session, {
    fetchFn: host.fetchFn,
    download: (bytes, name) => downloads.push(name),
    pick: async () => ({ ok: true, bytes: picked.shift(), source: saveHandle.named("picked.sud") }),
    exportText: async (bytes, name) => {
      exported.push(name);
      return { ok: true, filename: name };
    },
  });
  await controls.open.click();
  await controls.saveAs.click();
  await controls.import.click();
  await controls.export.click();
  assert.equal(picked.length, 0, "Open and Import each read one picked file");
  assert.equal(downloads.length, 1, "Save As wrote one file for the player");
  assert.equal(exported.length, 1, "Export wrote one file for the player");
  const hostWrites = () => host.calls.filter((call) => call.url === "./current-file");
  const beforeMove = hostWrites().length;

  await moveWithAutosave(game, session, { steps });
  const writes = hostWrites();
  assert.equal(writes.length, beforeMove + 1, "the auto-save is one host write");
  for (const write of writes) {
    assert.equal(write.init.headers["X-Sudoku-Filename"], coreText.DEFAULT_SAVE_FILE, "every write is the default file, never a picked, saved or exported one");
  }
  assert.equal(downloads.length, 1, "the auto-save downloaded nothing");
  assert.equal(exported.length, 1, "the auto-save exported nothing");
}

// Save writes the handle's file through the host without a picker or a question: one write.
{
  const game = await loadGame();
  openAs(game, "bound.sud");
  const session = { legend: { save: true }, snapshot: { cells: [] } };
  const host = hostFetch();
  const statusEl = makeStatus();
  const controls = { save: makeBtn() };
  wireFile(controls, game, session, {
    statusEl,
    fetchFn: host.fetchFn,
    promptDialog: noPromptDialog("continuing the handle's file must not ask"),
    pick: async () => assert.fail("no picker for Save"),
    download: () => assert.fail("no download for Save"),
  });
  await controls.save.click();
  const writes = host.calls.filter((call) => call.url === "./current-file");
  assert.equal(writes.length, 1, "one write, no second copy");
  assert.deepEqual([...writes[0].init.body], [...game.toSaveFormat().bytes]);
  assert.equal(statusEl.textContent, fillText(coreText.SAVED_TO_FMT, "bound.sud"));
}

// A save the host refuses shows what the host said: the refusal body's sentence in the page's status
// line. The host fills that body with core's words; the page copies them and words nothing itself.
{
  const game = await loadGame();
  openAs(game, "refused.sud");
  const session = { legend: { save: true }, snapshot: { cells: [] } };
  const hostSaid = "refusal line from the host";
  const fetchFn = async (url) => {
    if (url === "./current-file") return { ok: false, status: 500, text: async () => hostSaid };
    return { ok: true, status: 204, json: async () => ({}) };
  };
  const prompts = promptDialogStub();
  const statusEl = makeStatus();
  const controls = { save: makeBtn() };
  wireFile(controls, game, session, {
    statusEl,
    fetchFn,
    promptDialog: prompts,
    pick: async () => assert.fail("no picker for a bound file"),
    download: () => assert.fail("no download for a bound file"),
  });
  await controls.save.click();
  assert.equal(statusEl.textContent, hostSaid, "the status line shows what the host said");
  assert.deepEqual(prompts.shown.map((step) => step.text), [coreText.SAVE_FAILED_MSG], "core still words the dialog");
}

// A save the host accepts adds nothing to the status line: core's saved text, and the body a 2xx
// answer carries is not the page's to show.
{
  const game = await loadGame();
  openAs(game, "accepted.sud");
  const session = { legend: { save: true }, snapshot: { cells: [] } };
  const fetchFn = async () => ({ ok: true, status: 204, json: async () => ({}), text: async () => "refusal line from the host" });
  const prompts = promptDialogStub();
  const statusEl = makeStatus();
  const controls = { save: makeBtn() };
  wireFile(controls, game, session, {
    statusEl,
    fetchFn,
    promptDialog: prompts,
    pick: async () => assert.fail("no picker for a bound file"),
    download: () => assert.fail("no download for a bound file"),
  });
  await controls.save.click();
  assert.equal(statusEl.textContent, fillText(coreText.SAVED_TO_FMT, "accepted.sud"), "a successful save shows core's saved text alone");
  assert.deepEqual(prompts.shown, [], "a successful save asks nothing");
}

console.log("file_menu.test.mjs OK");
