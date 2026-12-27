// play_pad.test.mjs — the pad shows core's legend and config and runs the same commands as the Edit and View menus.

import assert from "node:assert/strict";
import * as playPadMod from "./play_pad.js";
import * as board from "./board.js";
import * as menu from "./menus/menu.js";
import * as menuBar from "./menus/menu_bar.js";
import * as settings from "./menus/settings.js";
import * as pencilMod from "./menus/pencil.js";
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
    digits: ["1", "2"].map((playKey) => Object.assign(makeBtn(), { dataset: { playKey } })),
    clear: makeBtn(),
    undo: makeBtn(),
    redo: makeBtn(),
    pencil: makeBtn(),
    autoPencil: makeBtn(),
    hint: makeBtn(),
  };
}

// ── dress: each command key shows core's icon, with core's label as tooltip and its aria name as the accessible name ──
{
  const pad = makePadControls();
  for (const key of [pad.clear, pad.undo, pad.redo, pad.pencil, pad.autoPencil, pad.hint]) {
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
    [pad.autoPencil, configTable.rows.find((r) => r.field === "auto_pencil")],
    [pad.hint, row("hint")],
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
  playPad.syncPlayPad(pad, { undo: true, redo: false, hint: true }, { auto_pencil: true }, null);
  assert.ok(pad.digits.every((key) => key.disabled), "digits are disabled without a selection");
  assert.equal(pad.clear.disabled, true, "Clear is disabled without a selection");
  assert.equal(pad.undo.disabled, false);
  assert.equal(pad.redo.disabled, true);
  assert.equal(pad.hint.disabled, false);
  assert.equal(pad.autoPencil.attrs["aria-pressed"], "true");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { auto_pencil: false }, { clearable: false, fillable: false });
  assert.ok(pad.digits.every((key) => key.disabled), "digits are disabled on a cell core says cannot be filled");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { auto_pencil: false }, { clearable: false, fillable: true });
  assert.ok(pad.digits.every((key) => !key.disabled), "digits are enabled on a cell core says can be filled");
  assert.equal(pad.clear.disabled, true, "Clear is disabled on a cell core says cannot be cleared");

  playPad.syncPlayPad(pad, { undo: false, redo: true, hint: false }, { auto_pencil: false }, { clearable: true, fillable: true });
  assert.equal(pad.clear.disabled, false, "Clear is enabled on a cell core says can be cleared");
  assert.equal(pad.undo.disabled, true);
  assert.equal(pad.redo.disabled, false);
  assert.equal(pad.hint.disabled, true);
  assert.equal(pad.autoPencil.attrs["aria-pressed"], "false");
  assert.equal(pad.pencil.attrs["aria-pressed"], "false");

  playPad.syncPlayPad(pad, {}, {}, null, true);
  assert.equal(pad.pencil.attrs["aria-pressed"], "true", "Pencil shows core's Pencil");

  playPad.syncPlayPad(pad, {}, { auto_pencil: true }, null);
  assert.ok(pad.digits.every((key) => key.attrs["data-auto-pencil"] === "true"), "digits carry core's Auto Pencil on");
  assert.equal(pad.clear.attrs["data-auto-pencil"], undefined, "Clear is not sized by Auto Pencil");
  playPad.syncPlayPad(pad, {}, { auto_pencil: false }, null);
  assert.ok(pad.digits.every((key) => key.attrs["data-auto-pencil"] === "false"), "digits carry core's Auto Pencil off");

  // Core's complete_digits mask (bit k = digit k + 1) turns off those digit keys, even on a fillable cell.
  const fillable = { clearable: false, fillable: true };
  playPad.syncPlayPad(pad, {}, {}, fillable, false, 0b10);
  assert.deepEqual(pad.digits.map((key) => key.disabled), [false, true], "a complete digit's key is off");
  playPad.syncPlayPad(pad, {}, {}, fillable, false, 0);
  assert.deepEqual(pad.digits.map((key) => key.disabled), [false, false], "no complete digit leaves the keys on");
}

// ── wired to a real game: pad and menus run the same commands and always show the same state ──
{
  const game = await loadGame({ auto_pencil: false });
  startNewGame(game);
  /** @type {any} */
  const session = { snapshot: game.getSnapshot(), legend: game.getLegend() };
  const status = asFake({ textContent: "", className: "" });
  const steps = webSteps.webSteps(game, session, { statusEl: status, promptDialog: promptDialogStub() });
  /** @type {any} */
  const boardEl = { children: [], replaceChildren() {} };
  /** @type {any} */
  const createElement = () => ({ dataset: {}, setAttribute() {}, appendChild() {}, classList: { add() {}, remove() {}, contains: () => false } });
  /** @type {any} */
  const selection = { getSelection: () => null, navigateTo() {}, deselect() {} };
  /** @type {any} */
  const menuControls = { undo: makeBtn(), redo: makeBtn(), hint: makeBtn() };
  const pad = makePadControls();
  const cellAt = ({ row, col }) => session.snapshot.cells[board.cellIndex(row, col)];
  const syncControls = () => {
    const sel = selection.getSelection();
    menuBar.syncMenuBar(session.legend, menuControls);
    playPad.syncPlayPad(pad, session.legend, session.snapshot.config, sel ? cellAt(sel) : null, session.snapshot.is_pencil);
  };
  const selectAndSync = (cell) => {
    selection.getSelection = () => cell;
    syncControls();
  };
  const givenCell = session.snapshot.cells.findIndex((c) => c.given);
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
  const switches = pencilMod.wirePencilSwitches(game, session, boardEl, { onChange: syncControls, steps, createElement });
  playPad.wirePlayPad(pad, { runEdit: editMenu.run, togglePencilMode: switches.togglePencilMode, toggleAutoPencil: switches.toggleAutoPencil });

  await board.runBoardCommand(game, FILL_MOVE, asFake({ boardEl, selection, createElement, steps, onShown: syncControls }));
  assert.equal(pad.undo.disabled, false, "a move enables Undo on the pad");
  assert.equal(menuControls.undo.disabled, pad.undo.disabled);
  assert.equal(pad.hint.disabled, false, "core's legend offers Hint");
  selectAndSync({ row: FILL_MOVE.row, col: FILL_MOVE.col });
  assert.equal(pad.clear.disabled, false, "Clear is enabled on a cell the player filled");
  selectAndSync(null);

  pad.undo.click();
  await settleFlow();
  assert.equal(session.snapshot.cells[FILL_MOVE.row * 9 + FILL_MOVE.col].value, 0, "pad Undo takes the move back");
  assert.equal(pad.undo.disabled, true);
  assert.equal(pad.redo.disabled, false);
  assert.equal(menuControls.redo.disabled, pad.redo.disabled);

  pad.redo.click();
  await settleFlow();
  assert.equal(session.snapshot.cells[FILL_MOVE.row * 9 + FILL_MOVE.col].value, FILL_MOVE.digit, "pad Redo replays the move");

  status.textContent = "";
  pad.hint.click();
  await settleFlow();
  assert.notEqual(status.textContent, "", "pad Hint runs core's hint, which shows its text");
  assert.equal(menuControls.hint.disabled, pad.hint.disabled);


  // Pencil: the pad turns core's Pencil on; a digit then toggles a mark instead of filling.
  const markCell = { row: FILL_MOVE.row, col: FILL_MOVE.col + 1 };
  assert.equal(cellAt(markCell).value, 0, "the mark cell starts empty");
  pad.pencil.click();
  await settleFlow();
  assert.equal(session.snapshot.is_pencil, true);
  assert.equal(pad.pencil.attrs["aria-pressed"], "true");
  const marked = board.handlePlayKey(game, boardEl, asFake({ getSelection: () => markCell, navigateTo() {} }), "3", createElement, "", { steps });
  await marked.done;
  assert.equal(cellAt(markCell).value, 0, "a digit in Pencil does not fill");
  assert.deepEqual(board.markDigits(cellAt(markCell).marks), [3]);
  // Read straight from core: the mark the player made is still on the board after this flow.
  const markOnBoard = game.getSnapshot().cells[board.cellIndex(markCell.row, markCell.col)].marks;
  assert.equal(markOnBoard, 1 << 2, "the mark is on the board");

  // Marks always show: turning Pencil off keeps the player's mark on the board.
  pad.pencil.click();
  await settleFlow();
  assert.equal(session.snapshot.is_pencil, false);
  assert.deepEqual(board.markDigits(cellAt(markCell).marks), [3], "core still draws the mark with Pencil off");

  pad.undo.click();
  await settleFlow();
  assert.equal(cellAt(markCell).marks, 0, "Undo takes the mark back");

  // The pad's Auto Pencil key flips core's setting and shows it.
  assert.equal(pad.autoPencil.attrs["aria-pressed"], "false");
  pad.autoPencil.click();
  await settleFlow();
  assert.equal(session.snapshot.config.auto_pencil, true);
  assert.equal(pad.autoPencil.attrs["aria-pressed"], "true");
}

console.log("play_pad.test.mjs OK");
