// play_pad.test.mjs — the pad shows core's legend and config and runs the same commands as the Edit and View menus.

import assert from "node:assert/strict";
import * as playPadMod from "./play_pad.js";
import * as board from "./board.js";
import * as menu from "./menus/menu.js";
import * as menuBar from "./menus/menu_bar.js";
import * as settings from "./menus/settings.js";
import * as region from "./menus/region.js";
import * as marks from "./menus/marks.js";
import * as webSteps from "./flows/web_steps.js";
import { asFake, commandTable, configTable, fakeSettingsDialog, FILL_MOVE, loadGame, promptDialogStub, settleFlow, startNewGame } from "./test_support.mjs";

// The pad takes stub buttons and partial states; the module is called untyped like the fakes.
/** @type {any} */
const playPad = playPadMod;

/** @returns {any} */
function makeBtn() {
  const handlers = {};
  return {
    disabled: false,
    attrs: {},
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    classList: { toggle() {} },
    addEventListener(type, fn) {
      handlers[type] = fn;
    },
    click() {
      handlers.click?.({ stopPropagation() {} });
    },
  };
}

/** @returns {any} */
function makePadControls() {
  return {
    digits: [makeBtn(), makeBtn()],
    clear: makeBtn(),
    undo: makeBtn(),
    redo: makeBtn(),
    pencil: makeBtn(),
    hint: makeBtn(),
    region: makeBtn(),
  };
}

// ── dress: each command key shows core's icon, with core's label as tooltip and its aria name as the accessible name ──
{
  const pad = makePadControls();
  for (const key of [pad.clear, pad.undo, pad.redo, pad.pencil, pad.hint, pad.region]) {
    key.attrs = {};
    key.setAttribute = function (name, value) {
      this.attrs[name] = value;
    };
  }
  playPad.dressPlayPad(pad, commandTable, configTable);
  /** @param {string} tag */
  const row = (tag) => commandTable.rows.find((r) => r.tag === tag);
  const cases = [
    [pad.clear, row("clear")],
    [pad.undo, row("undo")],
    [pad.redo, row("redo")],
    [pad.pencil, row("toggle_pencil_mode")],
    [pad.hint, row("hint")],
    [pad.region, configTable.rows.find((r) => r.field === "show_region")],
  ];
  for (const [key, face] of cases) {
    assert.equal(key.attrs.title, face.label, `${face.label}: the tooltip is core's label`);
    assert.equal(key.attrs["aria-label"], face.aria ?? face.label, `${face.label}: the accessible name is core's`);
    assert.match(key.innerHTML, /^<svg /, `${face.label}: the key shows an icon, not text`);
  }
  assert.equal(pad.clear.attrs["aria-label"], "Clear selected cell", "Clear keeps its longer accessible name");
  assert.equal(pad.pencil.attrs["data-help"], "pencil", "a key carries its Help entry id");
}

// ── sync: digits follow core's `fillable`, Clear core's `clearable`, commands the legend, Region config ──
{
  const pad = makePadControls();
  playPad.syncPlayPad(pad, { undo: true, redo: false, hint: true }, { show_region: true }, null);
  assert.ok(pad.digits.every((key) => key.disabled), "digits are disabled without a selection");
  assert.equal(pad.clear.disabled, true, "Clear is disabled without a selection");
  assert.equal(pad.undo.disabled, false);
  assert.equal(pad.redo.disabled, true);
  assert.equal(pad.hint.disabled, false);
  assert.equal(pad.region.attrs["aria-pressed"], "true");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { show_region: false }, { clearable: false, fillable: false });
  assert.ok(pad.digits.every((key) => key.disabled), "digits are disabled on a cell core says cannot be filled");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { show_region: false }, { clearable: false, fillable: true });
  assert.ok(pad.digits.every((key) => !key.disabled), "digits are enabled on a cell core says can be filled");
  assert.equal(pad.clear.disabled, true, "Clear is disabled on a cell core says cannot be cleared");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { show_region: false }, { clearable: true, fillable: true });
  assert.equal(pad.clear.disabled, false, "Clear is enabled on a cell core says can be cleared");
  assert.equal(pad.undo.disabled, true);
  assert.equal(pad.redo.disabled, false);
  assert.equal(pad.hint.disabled, true);
  assert.equal(pad.region.attrs["aria-pressed"], "false");
  assert.equal(pad.pencil.attrs["aria-pressed"], "false");

  playPad.syncPlayPad(pad, {}, {}, null, true);
  assert.equal(pad.pencil.attrs["aria-pressed"], "true", "Pencil shows core's Pencil");
}

// ── wired to a real game: pad and menus run the same commands and always show the same state ──
{
  const game = await loadGame({ auto_pencil: false });
  startNewGame(game);
  /** @type {any} */
  const session = { state: game.getState(), legend: game.getLegend(), config: game.getConfig() };
  const status = asFake({ textContent: "", className: "" });
  const steps = webSteps.webSteps(game, session, { statusEl: status, promptDialog: promptDialogStub() });
  /** @type {any} */
  const boardEl = { children: [], replaceChildren() {} };
  /** @type {any} */
  const createElement = () => ({ dataset: {}, setAttribute() {}, appendChild() {}, classList: { add() {}, remove() {}, contains: () => false } });
  /** @type {any} */
  const selection = { getSelection: () => null, navigateTo() {}, deselect() {} };
  /** @type {any} */
  const menuControls = { undo: makeBtn(), redo: makeBtn(), hint: makeBtn(), viewRegion: makeBtn(), viewMarks: makeBtn() };
  const pad = makePadControls();
  const cellAt = ({ row, col }) => session.state.cells[board.cellIndex(row, col)];
  const syncControls = () => {
    const sel = selection.getSelection();
    menuBar.syncMenuBar(session.legend, menuControls, session.config);
    playPad.syncPlayPad(pad, session.legend, session.config, sel ? cellAt(sel) : null, session.state.is_pencil);
  };
  const selectAndSync = (cell) => {
    selection.getSelection = () => cell;
    syncControls();
  };
  const givenCell = session.state.cells.findIndex((c) => c.given);
  selectAndSync({ row: Math.floor(givenCell / 9), col: givenCell % 9 });
  assert.equal(pad.clear.disabled, true, "Clear is disabled on a given");
  assert.ok(pad.digits.every((key) => key.disabled), "digits are disabled on a given");
  selectAndSync({ row: FILL_MOVE.row, col: FILL_MOVE.col });
  assert.equal(pad.clear.disabled, true, "Clear is disabled on an empty cell");
  assert.ok(pad.digits.every((key) => !key.disabled), "digits are enabled on an empty cell");
  selectAndSync(null);
  /** @type {any} */
  const root = { addEventListener() {}, querySelector: () => null };
  const editMenu = menu.wireEditMenu(menuControls.undo, menuControls.redo, game, boardEl, selection, session, createElement, root, {
    steps,
    syncLegend: syncControls,
  });
  const regionMenu = region.wireRegionMenu(menuControls, game, session, boardEl, { onChange: syncControls, steps, createElement });
  const marksMenu = marks.wireMarks(menuControls, game, session, boardEl, { onChange: syncControls, steps, createElement });
  playPad.wirePlayPad(pad, { runEdit: editMenu.run, toggleRegion: regionMenu.toggle, togglePencilMode: marksMenu.togglePencilMode });

  await board.runBoardCommand(game, FILL_MOVE, asFake({ boardEl, selection, createElement, steps, onShown: syncControls }));
  assert.equal(pad.undo.disabled, false, "a move enables Undo on the pad");
  assert.equal(menuControls.undo.disabled, pad.undo.disabled);
  assert.equal(pad.hint.disabled, false, "core's legend offers Hint");
  selectAndSync({ row: FILL_MOVE.row, col: FILL_MOVE.col });
  assert.equal(pad.clear.disabled, false, "Clear is enabled on a cell the player filled");
  selectAndSync(null);

  pad.undo.click();
  await settleFlow();
  assert.equal(session.state.cells[FILL_MOVE.row * 9 + FILL_MOVE.col].value, 0, "pad Undo takes the move back");
  assert.equal(pad.undo.disabled, true);
  assert.equal(pad.redo.disabled, false);
  assert.equal(menuControls.redo.disabled, pad.redo.disabled);

  pad.redo.click();
  await settleFlow();
  assert.equal(session.state.cells[FILL_MOVE.row * 9 + FILL_MOVE.col].value, FILL_MOVE.digit, "pad Redo replays the move");

  status.textContent = "";
  pad.hint.click();
  await settleFlow();
  assert.notEqual(status.textContent, "", "pad Hint runs core's hint, which shows its text");
  assert.equal(menuControls.hint.disabled, pad.hint.disabled);

  pad.region.click();
  await settleFlow();
  assert.equal(session.config.show_region, true);
  assert.equal(pad.region.attrs["aria-pressed"], "true");
  assert.equal(menuControls.viewRegion.attrs["aria-checked"], "true", "View menu shows the state the pad set");

  menuControls.viewRegion.click();
  await settleFlow();
  assert.equal(pad.region.attrs["aria-pressed"], "false", "the pad shows the state the View menu set");
  assert.equal(menuControls.viewRegion.attrs["aria-checked"], "false");

  // Pencil: the pad turns core's Pencil on; a digit then toggles a mark instead of filling.
  const markCell = { row: FILL_MOVE.row, col: FILL_MOVE.col + 1 };
  assert.equal(cellAt(markCell).value, 0, "the mark cell starts empty");
  pad.pencil.click();
  await settleFlow();
  assert.equal(session.state.is_pencil, true);
  assert.equal(pad.pencil.attrs["aria-pressed"], "true");
  const marked = board.handlePlayKey(game, boardEl, asFake({ getSelection: () => markCell, navigateTo() {} }), "3", createElement, "", { steps });
  await marked.done;
  assert.equal(cellAt(markCell).value, 0, "a digit in Pencil does not fill");
  assert.deepEqual(board.markDigits(cellAt(markCell).marks), [3]);
  // Read straight from core: the mark the player made is still on the board after this flow.
  const markOnBoard = game.getState().cells[board.cellIndex(markCell.row, markCell.col)].marks;
  assert.equal(markOnBoard, 1 << 2, "the mark is on the board");

  // Show Pencil Marks off: core still draws the mark while Pencil is on, and draws none once it is off.
  menuControls.viewMarks.click();
  await settleFlow();
  assert.equal(session.config.show_marks, false);
  assert.equal(menuControls.viewMarks.attrs["aria-checked"], "false");
  assert.equal(session.state.marks_visible, true, "Pencil keeps marks visible");
  assert.deepEqual(board.markDigits(cellAt(markCell).marks), [3], "core draws the mark while Pencil is on");
  pad.pencil.click();
  await settleFlow();
  assert.equal(session.state.is_pencil, false);
  assert.equal(session.state.marks_visible, false, "with the setting off and Pencil off, the board is the small one");
  assert.deepEqual(board.markDigits(cellAt(markCell).marks), [], "with both off, core draws no marks");

  pad.undo.click();
  await settleFlow();
  assert.equal(cellAt(markCell).marks, 0, "Undo takes the mark back");
  assert.equal(session.state.marks_visible, true, "Undo of a mark shows the marks");
}

// ── View → Show Pencil Marks is unavailable while Auto Pencil is on, and free again once it is off ──
{
  const game = await loadGame({ auto_pencil: false });
  startNewGame(game);
  /** @type {any} */
  const session = {
    state: game.getState(),
    legend: game.getLegend(),
    config: game.getConfig(),
    configTable,
  };
  const controls = { settings: makeBtn(), viewMarks: makeBtn() };
  /** @type {any} */
  const boardEl = { children: [], replaceChildren() {} };
  /** @type {any} */
  const createElement = () => ({ dataset: {}, setAttribute() {}, appendChild() {}, classList: { add() {}, remove() {}, contains: () => false } });
  const posts = [];
  const fetchFn = asFake(async (url, init) => {
    posts.push(JSON.parse(init.body));
    return { ok: true, status: 204 };
  });
  const steps = webSteps.webSteps(game, session, { fetchFn, promptDialog: promptDialogStub() });
  const { modal, createElement: createField, field } = fakeSettingsDialog();
  menuBar.syncMenuBar(session.legend, controls, session.config);
  marks.wireMarks(controls, game, session, boardEl, { onChange: () => menuBar.syncMenuBar(session.legend, controls, session.config), steps, createElement });
  settings.wireSettingsMenu(controls.settings, game, session, modal, { steps, createElement: createField });
  const syncControls = () => menuBar.syncMenuBar(session.legend, controls, session.config);
  assert.equal(controls.viewMarks.disabled, false, "Show Pencil Marks is free with Auto Pencil off");

  // The Settings dialog's Auto Pencil row turns it on; the View item greys out.
  controls.settings.click();
  field("auto_pencil").checked = true;
  await field("auto_pencil").onchange();
  await settleFlow();
  syncControls();
  assert.equal(session.config.auto_pencil, true, "the dialog's row sets the setting");
  assert.equal(controls.viewMarks.disabled, true, "Show Pencil Marks is unavailable while Auto Pencil is on");
  assert.deepEqual(posts.map((body) => body.auto_pencil), [true]);

  // The setting flipped back off gives the item its pick again.
  field("auto_pencil").checked = false;
  await field("auto_pencil").onchange();
  await settleFlow();
  syncControls();
  assert.equal(session.config.auto_pencil, false);
  assert.equal(controls.viewMarks.disabled, false, "Show Pencil Marks is free again with Auto Pencil off");
}

console.log("play_pad.test.mjs OK");
