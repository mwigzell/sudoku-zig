// menu.test.mjs — Edit menu undo/redo contract.

import assert from "node:assert/strict";
import * as board from "../board.js";
import * as menu from "./menu.js";
import * as menuBar from "./menu_bar.js";
import * as webSteps from "../flows/web_steps.js";
import { asFake, gridCells, plainRead, hostFetch, loadGame, postedCurrentFile, promptDialogStub, settleFlow, startNewGame, withCoreFlow, coreText, fillText } from "../test_support.mjs";


/** @returns {HTMLButtonElement} */
function makeBtn() {
  return asFake(makeFakeBtn());
}

function makeFakeBtn() {
  const handlers = {};
  return {
    disabled: false,
    addEventListener(type, fn) {
      handlers[type] = fn;
    },
    click() {
      const event = { stopPropagation() {} };
      handlers.click?.(event);
    },
  };
}

function emptyState() {
  return {
    cells: Array.from({ length: 81 }, () => ({ value: 0, given: false, conflict: false })),
  };
}

function makeRenderElement() {
  return (tag) => {
    const el = { tag, className: "", textContent: "", dataset: {}, attrs: {}, children: [] };
    el.setAttribute = (name, value) => {
      el.attrs[name] = value;
    };
    el.appendChild = (node) => {
      el.children.push(node);
    };
    el.classList = {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
        el.className = [...this._set].join(" ");
      },
      remove(...names) {
        names.forEach((n) => this._set.delete(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    };
    return el;
  };
}

function makeMockBoard() {
  return {
    children: [],
    replaceChildren(...nodes) {
      this.children.length = 0;
      this.children.push(...nodes);
    },
  };
}

// ── legend sync ──
{
  const undoBtn = makeBtn();
  const redoBtn = makeBtn();
  const deselectBtn = makeBtn();
  menu.syncEditMenu({ undo: false, redo: true }, { undo: undoBtn, redo: redoBtn, deselect: deselectBtn }, asFake({
    getSelection: () => ({ row: 0, col: 0 }),
  }));
  assert.equal(undoBtn.disabled, true);
  assert.equal(redoBtn.disabled, false);
  assert.equal(deselectBtn.disabled, false);

  menu.syncEditMenu({ undo: false, redo: true }, { undo: undoBtn, redo: redoBtn, deselect: deselectBtn }, asFake({
    getSelection: () => null,
  }));
  assert.equal(deselectBtn.disabled, true);
}

// ── deselect ──
{
  let selected = { row: 1, col: 2 };
  const selection = {
    getSelection: () => selected,
    deselect() {
      selected = null;
      return Promise.resolve();
    },
  };
  assert.equal(menu.handleDeselect(asFake(selection)).handled, true);
  assert.equal(selected, null);
  assert.equal(menu.handleDeselect(asFake(selection)).handled, false);
}

// ── edit actions against a real game ──

const statusStub = (text = "") => ({ textContent: text, className: "" });

async function editGame(config = {}) {
  const game = await loadGame(config);
  startNewGame(game);
  return {
    game,
    session: {
      state: game.getState(),
      legend: game.getLegend(),
      config: game.getConfig(),
    },
  };
}

function runEdit(action, game, session, { selection = { getSelection: () => null, navigateTo() {} }, status = statusStub() } = {}) {
  const steps = webSteps.webSteps(game, asFake(session), { statusEl: asFake(status), promptDialog: promptDialogStub() });
  return menu.handleEditAction(action, game, asFake(makeMockBoard()), asFake(selection), asFake(session), asFake(makeRenderElement()), { steps });
}

// ── hint: core picks a cell when deselected, targets the selected cell otherwise ──
{
  const { game, session } = await editGame();
  const status = statusStub();
  await runEdit("hint", game, session, { status }).done;
  assert.match(status.textContent, /takes [1-9]\./);
  await runEdit("hint", game, session, { status, selection: { getSelection: () => ({ row: 1, col: 2 }), navigateTo() {} } }).done;
  assert.match(status.textContent, /^C2 takes [1-9]\./);
}

// ── wireEditMenu Hint menuitem click shows status ──
{
  const hintBtn = makeBtn();
  hintBtn.id = "edit-hint";
  let closedMenus = 0;
  const root = {
    querySelector(sel) {
      if (sel === "#edit-hint") return hintBtn;
      return null;
    },
    querySelectorAll() {
      return [];
    },
    addEventListener() {},
  };
  const { game, session } = await editGame();
  const status = statusStub("keep");
  menu.wireEditMenu(
    makeBtn(),
    makeBtn(),
    makeBtn(),
    game,
    asFake(makeMockBoard()),
    asFake({ getSelection: () => ({ row: 2, col: 3 }), navigateTo() {} }),
    asFake(session),
    asFake(makeRenderElement()),
    asFake(root),
    { steps: webSteps.webSteps(game, asFake(session), { statusEl: asFake(status) }), closeMenus: () => { closedMenus += 1; } },
  );
  hintBtn.click();
  await settleFlow();
  assert.match(status.textContent, /^D3 takes [1-9]\./);
  assert.equal(closedMenus, 1);
}

// ── disabled when legend false ──
{
  const { game, session } = await editGame();
  const before = JSON.stringify(game.getState());
  const outcome = runEdit("undo", game, session);
  assert.equal(outcome.handled, false);
  assert.equal(JSON.stringify(game.getState()), before);
}

// ── wireEditMenu click updates enablement ──
{
  const undoBtn = makeBtn();
  undoBtn.id = "edit-undo";
  const redoBtn = makeBtn();
  redoBtn.id = "edit-redo";
  const deselectBtn = makeBtn();
  deselectBtn.id = "edit-deselect";
  const { game, session } = await editGame();
  assert.equal(game.exec({ action: "fill", row: 0, col: 2, digit: 4 }).ok, true);
  session.legend = game.getLegend();
  const listeners = {};
  const root = {
    querySelector() {
      return null;
    },
    querySelectorAll(selector) {
      if (selector === "#menu-bar .menu") return [{ dataset: { open: "false" } }];
      return [];
    },
    addEventListener(type, fn) {
      listeners[type] = fn;
    },
  };

  let selected = { row: 0, col: 0 };
  const selection = {
    getSelection: () => selected,
    deselect() {
      selected = null;
      return Promise.resolve();
    },
    navigateTo() {},
  };

  menu.wireEditMenu(
    undoBtn,
    redoBtn,
    deselectBtn,
    game,
    asFake(makeMockBoard()),
    asFake(selection),
    asFake(session),
    asFake(makeRenderElement()),
    asFake(root),
    { steps: webSteps.webSteps(game, asFake(session), { statusEl: asFake(statusStub()), promptDialog: promptDialogStub() }) },
  );

  assert.equal(undoBtn.disabled, false);
  assert.equal(redoBtn.disabled, true);
  assert.equal(deselectBtn.disabled, false);
  undoBtn.click();
  await settleFlow();
  assert.equal(undoBtn.disabled, true);
  assert.equal(redoBtn.disabled, false);

  selected = { row: 3, col: 3 };
  deselectBtn.click();
  await settleFlow();
  assert.equal(selected, null);
  assert.equal(deselectBtn.disabled, true);

  selected = { row: 1, col: 1 };
  let escPrevented = false;
  listeners.keydown({
    key: "Escape",
    preventDefault() {
      escPrevented = true;
    },
  });
  assert.equal(escPrevented, true);
  assert.equal(selected, null);

  selected = { row: 2, col: 2 };
  root.querySelectorAll = () => [{ dataset: { open: "true" } }];
  escPrevented = false;
  listeners.keydown({
    key: "Escape",
    preventDefault() {
      escPrevented = true;
    },
  });
  assert.equal(escPrevented, false, "Escape with menu open should not deselect");
  assert.deepEqual(selected, { row: 2, col: 2 });
}

assert.equal(menu.anyMenuOpen(asFake({ querySelectorAll: () => [] })), false);

// ── Copy sends toPuzzle bytes as clipboard text ──
{
  const line = "003020600900305001001806400008102900700000008006708200002609500800203009005010300";
  let written = null;
  const session = {
    legend: { [menuBar.LEGEND_WIRE_COPY]: true },
    state: { cells: [{ value: 3, given: false, conflict: false }] },
  };
  const game = await withCoreFlow({
    toPuzzle() {
      return plainRead(new TextEncoder().encode(line));
    },
  });
  const status = { textContent: "", className: "" };
  const prompts = promptDialogStub();
  const steps = webSteps.webSteps(game, asFake(session), {
    statusEl: asFake(status),
    promptDialog: prompts,
    clipboard: asFake({ writeText: async (text) => { written = text; } }),
  });
  const result = await menu.handleCopyPuzzle(asFake(game), asFake(session), steps);
  assert.equal(result.ok, true);
  assert.equal(written, line, "clipboard gets toPuzzle one-line string");
  assert.equal(status.textContent, coreText.COPIED_MSG, "core owns the copy status");
  assert.equal(prompts.shown.length, 0);
}

// ── Copy clipboard denied → error modal; board unchanged ──
{
  const session = {
    legend: { [menuBar.LEGEND_WIRE_COPY]: true },
    state: { cells: [{ value: 2, given: true, conflict: false }] },
  };
  const before = JSON.stringify(session.state);
  const prompts = promptDialogStub();
  const game = await withCoreFlow({
    toPuzzle() {
      return plainRead(new TextEncoder().encode("2".repeat(81)));
    },
  });
  const steps = webSteps.webSteps(game, asFake(session), {
    statusEl: asFake({ textContent: "", className: "" }),
    promptDialog: prompts,
    clipboard: asFake({
      writeText: async () => {
        throw new Error("denied");
      },
    }),
    doc: asFake({
      createElement() {
        return {
          navigateTo() {},
          style: {},
          setAttribute() {},
        };
      },
      body: { appendChild() {}, removeChild() {} },
      execCommand() {
        return false;
      },
    }),
  });
  const result = await menu.handleCopyPuzzle(asFake(game), asFake(session), steps);
  assert.equal(result.ok, false);
  assert.equal(prompts.shown.length, 1);
  assert.equal(prompts.lastText, coreText.COPY_FAILED_MSG);
  assert.equal(JSON.stringify(session.state), before);
}

// ── Copy no-op when legend.copy is off ──
{
  let called = false;
  const session = { legend: {}, state: { cells: [] } };
  const game = { toPuzzle() { called = true; return { ok: true, bytes: new Uint8Array(81) }; } };
  const result = await menu.handleCopyPuzzle(asFake(game), asFake(session), webSteps.webSteps(asFake(game), asFake(session), { clipboard: asFake({ writeText: async () => {} }) }));
  assert.equal(result.handled, false);
  assert.equal(called, false);
}

// ── wireEditMenu Copy click ──
{
  const copyBtn = makeBtn();
  const session = { state: emptyState(), legend: { [menuBar.LEGEND_WIRE_COPY]: true } };
  let written = null;
  const lineBytes = new TextEncoder().encode("1".repeat(81));
  const game = await withCoreFlow({
    toPuzzle() {
      return plainRead(lineBytes);
    },
  });
  menu.wireEditMenu(
    makeBtn(),
    makeBtn(),
    makeBtn(),
    game,
    asFake(makeMockBoard()),
    asFake({ getSelection: () => null, deselect() {}, navigateTo() {} }),
    asFake(session),
    asFake(makeRenderElement()),
    asFake({ querySelectorAll: () => [], addEventListener() {} }),
    {
      copyBtn,
      steps: webSteps.webSteps(game, asFake(session), { clipboard: asFake({ writeText: async (text) => { written = text; } }) }),
    },
  );
  copyBtn.click();
  await settleFlow();
  assert.equal(written, "1".repeat(81));
}

const GOLDEN_PUZZLE_LINE =
  "003020600900305001001806400008102900700000008006708200002609500800203009005010300";

const clipboardWith = (text) => ({ readText: async () => text });

// ── Paste with the clipboard denied → error modal; board unchanged ──
{
  const { game, session } = await editGame();
  const before = JSON.stringify(game.getState());
  const prompts = promptDialogStub();
  const clipboard = { readText: async () => { throw new Error("denied"); } };
  await menu.handlePastePuzzle(game, asFake(session), webSteps.webSteps(game, asFake(session), { promptDialog: prompts, clipboard: asFake(clipboard) })).done;
  assert.equal(prompts.shown.length, 1);
  assert.match(prompts.lastText, /clipboard/i);
  assert.equal(JSON.stringify(game.getState()), before);
}

// ── Paste no-op when legend.paste is off ──
{
  let readCalled = false;
  const { game } = await editGame();
  const session = { legend: {} };
  const clipboard = { readText: async () => { readCalled = true; return GOLDEN_PUZZLE_LINE; } };
  const result = menu.handlePastePuzzle(game, asFake(session), webSteps.webSteps(game, asFake(session), { clipboard: asFake(clipboard) }));
  assert.equal(result.handled, false);
  assert.equal(readCalled, false);
}

// ── wireEditMenu Paste click redraws the board; with Auto Save on it writes the default file ──
{
  const pasteBtn = makeBtn();
  const { game, session } = await editGame({ auto_save: true });
  const boardEl = makeMockBoard();
  const host = hostFetch();
  const prevFetch = globalThis.fetch;
  globalThis.fetch = asFake(host.fetchFn);
  menu.wireEditMenu(
    makeBtn(),
    makeBtn(),
    makeBtn(),
    game,
    asFake(boardEl),
    asFake({ getSelection: () => null, deselect() {} }),
    asFake(session),
    asFake(makeRenderElement()),
    asFake({ querySelectorAll: () => [], addEventListener() {} }),
    { pasteBtn, steps: webSteps.webSteps(game, asFake(session), { clipboard: asFake(clipboardWith(GOLDEN_PUZZLE_LINE)) }) },
  );
  pasteBtn.click();
  await settleFlow();
  globalThis.fetch = prevFetch;
  assert.equal(gridCells(boardEl).length, 81, "board re-rendered after paste");
  assert.equal(session.state.cells[2].value, 3);
  assert.equal(postedCurrentFile(host.calls)?.init?.method, "POST");
}

// ── Edit menu lists Set Bookmark always, Rewind to Bookmark behind core's flag ──
{
  const editMenu = menuBar.MENU_BAR_MENUS.find((entry) => entry.label === "Edit");
  const ids = editMenu.items.map((item) => item.id);
  // History controls sit together, in core's legend order: Undo, Redo, Bookmark, Rewind.
  assert.deepEqual(ids.slice(0, 4), ["undo", "redo", "bookmark", "rewind"]);
  const bookmarkItem = editMenu.items.find((item) => item.id === "bookmark");
  const rewindItem = editMenu.items.find((item) => item.id === "rewind");
  assert.equal(bookmarkItem.label, "Set Bookmark");
  assert.equal(bookmarkItem.legendKey, undefined, "Bookmark is always enabled");
  assert.equal(rewindItem.label, "Rewind to Bookmark");
  assert.equal(rewindItem.legendKey, "rewind");

  /** @type {HTMLButtonElement} */
  const bookmarkBtn = asFake({ disabled: false });
  /** @type {HTMLButtonElement} */
  const rewindBtn = asFake({ disabled: false });
  menuBar.syncMenuBar(
    { new: true, open: true, save: true, save_as: true, undo: true, redo: true, rewind: false },
    { bookmark: bookmarkBtn, rewind: rewindBtn },
  );
  assert.equal(bookmarkBtn.disabled, false, "Bookmark has no legend flag and stays enabled");
  assert.equal(rewindBtn.disabled, true, "Rewind greys when core does not offer it");
  menuBar.syncMenuBar({ rewind: true }, { bookmark: bookmarkBtn, rewind: rewindBtn });
  assert.equal(rewindBtn.disabled, false);
}

// ── wireEditMenu Set Bookmark and Rewind to Bookmark run through core ──
{
  const bookmarkBtn = makeBtn();
  bookmarkBtn.id = "edit-bookmark";
  const rewindBtn = makeBtn();
  rewindBtn.id = "edit-rewind";
  let closedMenus = 0;
  const root = {
    querySelector(sel) {
      if (sel === "#edit-bookmark") return bookmarkBtn;
      if (sel === "#edit-rewind") return rewindBtn;
      return null;
    },
    querySelectorAll() {
      return [];
    },
    addEventListener() {},
  };
  const { game, session } = await editGame();
  const status = statusStub("keep");
  const edit = menu.wireEditMenu(
    makeBtn(),
    makeBtn(),
    makeBtn(),
    game,
    asFake(makeMockBoard()),
    asFake({ getSelection: () => null, deselect() {}, navigateTo() {} }),
    asFake(session),
    asFake(makeRenderElement()),
    asFake(root),
    {
      // The page's legend sync is what greys the Rewind item from core's flag.
      syncLegend: () => menuBar.syncMenuBar(session.legend, { bookmark: bookmarkBtn, rewind: rewindBtn }),
      steps: webSteps.webSteps(game, asFake(session), { statusEl: asFake(status), promptDialog: promptDialogStub() }),
      closeMenus: () => {
        closedMenus += 1;
      },
    },
  );

  bookmarkBtn.click();
  await settleFlow();
  assert.equal(status.textContent, fillText(coreText.BOOKMARK_SET_FMT, 0));
  assert.equal(closedMenus, 1);
  assert.equal(rewindBtn.disabled, true, "at the bookmark there is nothing to rewind to");

  // A greyed Rewind changes nothing and reports nothing.
  status.textContent = "keep";
  rewindBtn.click();
  await settleFlow();
  assert.equal(status.textContent, "keep");

  // One core move behind the bookmark turns the item on; the click rewinds in one step.
  assert.equal(game.exec({ action: "fill", row: 0, col: 2, digit: 4 }).ok, true);
  session.state = game.getState();
  session.legend = game.getLegend();
  edit.sync();
  assert.equal(rewindBtn.disabled, false);
  rewindBtn.click();
  await settleFlow();
  assert.equal(status.textContent, fillText(coreText.REWOUND_FMT, 0));
  assert.equal(session.state.cells[2].value, 0);
  assert.equal(rewindBtn.disabled, true);
}

console.log("menu.test.mjs OK");
