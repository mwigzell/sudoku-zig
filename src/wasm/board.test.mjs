// board.test.mjs — DOM board shell contract.

import assert from "node:assert/strict";
import * as boardModule from "./board.js";
import * as webSteps from "./flows/web_steps.js";
import * as longPressMod from "./long_press.js";
import { gridCells, asFake, hostFetch, loadGame, postedCurrentFile, promptDialogStub, settleFlow, startNewGame, coreText, fillText } from "./test_support.mjs";

// The board is drawn into stub elements from partial snapshots, so the module is called untyped.
/** @type {any} */
const boardMod = boardModule;

assert.equal(boardMod.cellIndex(2, 4), 22);
assert.equal(boardMod.cellIndex(0, 0), 0);
assert.equal(boardMod.cellIndex(8, 8), 80);

{
  const given = { value: 7, given: true, conflict: false };
  const classes = boardMod.cellClasses(0, 0, given);
  assert.ok(classes.includes("cell"));
  assert.ok(classes.includes("given"));
  assert.ok(!classes.includes("conflict"));
  assert.ok(!classes.includes("player"));
}

{
  const conflict = { value: 3, given: false, conflict: true };
  const classes = boardMod.cellClasses(1, 1, conflict);
  assert.ok(classes.includes("conflict"));
  assert.ok(classes.includes("player"));
}

{
  const classes = boardMod.cellClasses(2, 5, { value: 0, given: false, conflict: false });
  assert.ok(classes.includes("empty"));
  assert.ok(classes.includes("box-right"));
  assert.ok(classes.includes("box-bottom"));
}

assert.equal(boardMod.formatDigit({ value: 0 }), "");
assert.equal(boardMod.formatDigit({ value: 9 }), "9");

{
  const state = {
    cells: [
      { value: 5, given: true, conflict: false },
      { value: 0, given: false, conflict: false },
    ].concat(Array(79).fill({ value: 0, given: false, conflict: false })),
  };
  const desc = boardMod.boardCellDescriptors(state);
  assert.equal(desc.length, 81);
  assert.equal(desc[0].text, "5");
  assert.ok(desc[0].classes.includes("given"));
  assert.equal(desc[1].text, "");
  assert.ok(desc[1].classes.includes("empty"));
}

// ── framed board ──

assert.equal(boardMod.FRAME_SIZE, 11);
assert.equal(boardMod.PLAY_OFFSET, 1);
assert.equal(boardMod.GUTTER_FR, 1);
assert.equal(boardMod.PLAY_FR, 2);
assert.equal(boardMod.COLUMN_LETTERS, "ABCDEFGHI");

function makeFrameElement() {
  return {
    className: "",
    classList: {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
    _children: [],
    attrs: {},
    style: {},
    replaceChildren(...nodes) {
      this._children = nodes;
    },
    appendChild(node) {
      this._children.push(node);
    },
    querySelector(sel) {
      if (sel === ".board-play") {
        return this._children.find((c) => c.classList?.contains("board-play")) ?? null;
      }
      return null;
    },
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
  };
}

/** @returns {any} */
function makeRenderElement() {
  return (tag) => {
    let text = "";
    const el = {
      tag,
      // Assigning text replaces the children, as the DOM does.
      get textContent() {
        return text;
      },
      set textContent(value) {
        text = value;
        this._children = [];
      },
      dataset: {},
      attrs: {},
      style: {},
      _children: [],
    };
    el.setAttribute = (name, value) => {
      el.attrs[name] = value;
    };
    el.classList = {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
        classText = [...this._set].join(" ");
      },
      remove(...names) {
        names.forEach((n) => this._set.delete(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    };
    el.appendChild = (node) => {
      el._children.push(node);
    };
    el.replaceChildren = (...nodes) => {
      el._children = nodes;
      el.children = nodes;
    };
    el.querySelectorAll = () => gridCells(el);
    // Assigning className rewrites the class set, as the DOM does.
    let classText = "";
    Object.defineProperty(el, "className", {
      get: () => classText,
      set: (value) => {
        classText = value;
        el.classList._set = new Set(value.split(" ").filter(Boolean));
      },
    });
    return el;
  };
}

{
  const frameEl = makeFrameElement();
  const createElement = makeRenderElement();
  const playEl = boardMod.ensureBoardFrame(frameEl, createElement);
  assert.ok(frameEl.classList.contains("board-frame"));
  assert.ok(playEl.classList.contains("board-play"));
  assert.equal(boardMod.getPlayGrid(frameEl), playEl);

  const colLabels = frameEl._children.filter((c) => c.classList.contains("col-label"));
  assert.equal(colLabels.length, 18);
  assert.deepEqual(
    colLabels.map((c) => c.textContent),
    [...boardMod.COLUMN_LETTERS, ...boardMod.COLUMN_LETTERS],
  );

  const rowLabels = frameEl._children.filter((c) => c.classList.contains("row-label"));
  assert.equal(rowLabels.length, 18);
  assert.deepEqual(
    rowLabels.map((c) => c.textContent),
    ["1", "1", "2", "2", "3", "3", "4", "4", "5", "5", "6", "6", "7", "7", "8", "8", "9", "9"],
  );

  for (const cell of frameEl._children) {
    if (cell.classList.contains("col-label") || cell.classList.contains("row-label")) {
      assert.ok(cell.classList.contains("label-cell"));
      assert.ok(!cell.classList.contains("cell"));
    }
    if (cell.classList.contains("gutter-cell")) {
      assert.ok(!cell.classList.contains("cell"));
    }
    if (cell === playEl) continue;
    assert.equal(cell.attrs["aria-hidden"], "true", "a legend or gutter is hidden from screen readers");
  }

  const gutter = frameEl._children.filter((c) => c.classList.contains("gutter-cell"));
  assert.ok(colLabels.some((c) => c.style.gridRow === "1"), "column labels in top gutter");
  assert.ok(colLabels.some((c) => c.style.gridRow === "11"), "column labels in bottom gutter");
  assert.ok(rowLabels.some((c) => c.style.gridColumn === "1"), "row labels in left gutter");
  assert.ok(rowLabels.some((c) => c.style.gridColumn === "11"), "row labels in right gutter");
  assert.ok(gutter.some((c) => c.style.gridRow === "11"), "bottom gutter band");
  assert.ok(
    gutter.some((c) => c.style.gridColumn === "11" && c.style.gridRow !== "11"),
    "right gutter band",
  );
  assert.equal(playEl.style.gridRow, "2 / 11");
  assert.equal(playEl.style.gridColumn, "2 / 11");
}

{
  const frameEl = makeFrameElement();
  const createElement = makeRenderElement();
  const state = {
    cells: Array.from({ length: 81 }, (_, i) =>
      i === 0 ? { value: 1, given: true, conflict: false } : { value: 0, given: false, conflict: false },
    ),
  };
  boardMod.renderBoard(frameEl, state, createElement);
  const playEl = boardMod.getPlayGrid(frameEl);
  const drawn = gridCells(playEl);
  assert.equal(drawn.length, 81);
  assert.equal(digitOf(drawn[0]), "1");
  assert.equal(drawn[0]._children[0].attrs["aria-hidden"], "true", "the drawn digit is out of the tree; the label says it");
  assert.ok(drawn[0].classList.contains("given"));
  assert.ok(drawn[0].classList.contains("cell"));
  // Nine rows of nine, so a screen reader reads a 9 by 9 grid.
  assert.equal(playEl.children.length, 9);
  assert.ok(playEl.children.every((/** @type {any} */ row) => row.attrs.role === "row" && row._children.length === 9));
}

// ── a redraw repaints the same nodes: replacing them would throw a screen reader's focus to another cell ──
{
  const frameEl = makeFrameElement();
  const createElement = makeRenderElement();
  const cellsOf = (/** @type {number} */ selectedIndex) => ({
    cells: Array.from({ length: 81 }, (_, i) => ({ value: i === 4 ? 7 : 0, given: false, conflict: false, label: `cell ${i}` })),
    selected: { row: Math.floor(selectedIndex / 9), col: selectedIndex % 9 },
  });
  boardMod.renderBoard(frameEl, cellsOf(0), createElement);
  const playEl = boardMod.getPlayGrid(frameEl);
  const before = gridCells(playEl);
  boardMod.renderBoard(frameEl, cellsOf(5), createElement);
  const after = gridCells(playEl);
  assert.equal(after.length, 81);
  assert.ok(after.every((node, i) => node === before[i]), "the same 81 nodes");
  assert.ok(!after[0].classList.contains("selected"), "the old selection is dropped");
  assert.ok(after[5].classList.contains("selected"));
  assert.equal(after[0].attrs.tabindex, "-1");
  assert.equal(after[5].attrs.tabindex, "0");
  assert.equal(digitOf(after[4]), "7");
}

// ── marks: drawn in nine fixed slots, exactly the marks core's snapshot carries ──
{
  assert.deepEqual(boardMod.markDigits(0), []);
  assert.deepEqual(boardMod.markDigits(0b1_0000_0101), [1, 3, 9]);

  const cells = Array.from({ length: 81 }, () => ({ value: 0, given: false, conflict: false, marks: 0 }));
  cells[1] = { value: 0, given: false, conflict: false, marks: 0b1_0000_0101 };
  cells[2] = { value: 6, given: false, conflict: false, marks: 0b10 };
  const render = (marksVisible, drawn) => {
    const frameEl = makeFrameElement();
    const state = { cells: cells.map((c, i) => ({ ...c, marks: drawn[i] ?? 0 })), marks_visible: marksVisible };
    boardMod.renderBoard(frameEl, state, makeRenderElement());
    return gridCells(boardMod.getPlayGrid(frameEl));
  };
  const playerMarks = { 1: 0b1_0000_0101 };

  const shown = render(true, playerMarks);
  const grid = shown[1]._children[0];
  assert.ok(grid.classList.contains("marks"));
  assert.deepEqual(grid._children.map((slot) => slot.textContent), ["1", "", "3", "", "", "", "", "", "9"]);
  assert.equal(shown[0]._children.length, 0, "a cell with no marks is blank");
  assert.equal(shown[2]._children.length, 1, "a filled cell shows only its digit");
  assert.equal(digitOf(shown[2]), "6");
  assert.equal(grid.attrs["aria-hidden"], "true", "the marks are out of the tree; the label lists them");

  // Core decides which cells draw marks; the page draws the marks it is handed either way.
  assert.equal(render(false, {})[1]._children.length, 0, "nothing drawn where core draws nothing");
  assert.deepEqual(
    render(false, playerMarks)[1]._children[0]._children.map((slot) => slot.textContent),
    ["1", "", "3", "", "", "", "", "", "9"],
    "marks core draws are drawn even with the flag off",
  );
  assert.equal(render(true, {})[2]._children.length, 1, "a filled cell shows only its digit, whatever core draws elsewhere");
}

{
  const el = { textContent: "", className: "", classList: { add() {}, remove() {} } };
  boardMod.setStatus(el, "Ready");
  assert.equal(el.textContent, "Ready");
  assert.equal(el.className, "");
  boardMod.setStatus(el, "bad move", { error: true });
  assert.equal(el.textContent, "bad move");
  assert.equal(el.className, "error");
  boardMod.setStatus(el, "ok again");
  assert.equal(el.className, "");
}

/** The digit a cell draws: its first child, the aria-hidden span. */
function digitOf(cell) {
  return cell._children[0]?.textContent ?? "";
}

function makeMockCell(row, col) {
  const el = {
    dataset: { row: String(row), col: String(col) },
    attrs: {},
    _children: [],
    // Assigning text replaces the children, as the DOM does.
    set textContent(_value) {
      this._children = [];
    },
    appendChild(node) {
      this._children.push(node);
    },
    focused: 0,
    focus() {
      this.focused += 1;
    },
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    // Assigning className rewrites the class set, as the DOM does.
    set className(value) {
      this.classList._set = new Set(value.split(" ").filter(Boolean));
    },
    classList: {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
      },
      remove(...names) {
        names.forEach((n) => this._set.delete(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
  };
  return el;
}

/** @returns {any} */
function makeMockBoard() {
  const cells = [];
  for (let row = 0; row < 9; row += 1) {
    for (let col = 0; col < 9; col += 1) {
      cells.push(makeMockCell(row, col));
    }
  }
  const play = {
    children: cells,
    tabIndex: undefined,
    _listeners: {},
    classList: {
      _set: new Set(["board-play"]),
      add(...names) {
        names.forEach((n) => this._set.add(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
    // Several modules listen to one event type (selection and long press share pointerdown), so handlers chain.
    addEventListener(type, fn) {
      const earlier = this._listeners[type];
      this._listeners[type] = earlier
        ? (event) => {
            earlier(event);
            fn(event);
          }
        : fn;
    },
    contains(node) {
      return this.children.includes(node);
    },
    querySelector(sel) {
      if (sel === ".selected[data-row][data-col]") return cells.find((c) => c.classList.contains("selected")) ?? null;
      const at = /^\[data-row="(\d)"\]\[data-col="(\d)"\]$/.exec(sel);
      return at ? cellAt({ play: { children: cells } }, Number(at[1]), Number(at[2])) : null;
    },
    replaceChildren(...nodes) {
      this.children.length = 0;
      this.children.push(...nodes);
    },
    _docListeners: {},
    ownerDocument: null,
  };
  play.ownerDocument = {
    addEventListener(type, fn) {
      play._docListeners[type] = fn;
    },
  };
  return {
    classList: {
      _set: new Set(["board-frame"]),
      add(...names) {
        names.forEach((n) => this._set.add(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
    querySelector(sel) {
      return sel === ".board-play" ? play : null;
    },
    get _listeners() {
      return play._listeners;
    },
    get tabIndex() {
      return play.tabIndex;
    },
    set tabIndex(value) {
      play.tabIndex = value;
    },
    play,
  };
}

/** The rendered cell at (row, col) on a mock board. */
function cellAt(board, row, col) {
  return board.play.children.find((c) => Number(c.dataset.row) === row && Number(c.dataset.col) === col);
}

/** Cells drawn with `name` on a mock board, as "row,col". */
function cellsWith(board, name) {
  return board.play.children.filter((c) => c.classList.contains(name)).map((c) => `${c.dataset.row},${c.dataset.col}`);
}

// One cell is the board's tab stop: the selected one, else A1.
{
  const none = { selected: null };
  assert.equal(boardMod.isTabStop(none, 0, 0), true);
  assert.equal(boardMod.isTabStop(none, 0, 1), false);
  const some = { selected: { row: 4, col: 2 } };
  assert.equal(boardMod.isTabStop(some, 4, 2), true);
  assert.equal(boardMod.isTabStop(some, 0, 0), false);
  const state = { cells: Array.from({ length: 81 }, () => ({ value: 0, given: false, conflict: false, marks: 0 })), selected: { row: 4, col: 2 }, region: null };
  const board = makeMockBoard();
  boardMod.renderBoard(board, state, makeRenderElement());
  const stops = board.play.children.filter((c) => c.attrs.tabindex === "0").map((c) => `${c.dataset.row},${c.dataset.col}`);
  assert.deepEqual(stops, ["4,2"], "exactly one cell is in the tab order");
  assert.ok(board.play.children.every((c) => c.attrs.tabindex !== undefined), "every cell can take focus");
}

// Each cell's aria-label is core's label from the snapshot, never composed by the page.
{
  const game = await loadGame({ show_region: true });
  startNewGame(game);
  assert.equal(game.commandStart({ action: "navigate", row: 4, col: 4 }).step, "show_game");
  const state = game.getState();
  const board = makeMockBoard();
  boardMod.renderBoard(board, state, makeRenderElement());
  state.cells.forEach((cell, index) => {
    const el = cellAt(board, Math.floor(index / 9), index % 9);
    assert.equal(el.attrs["aria-label"], cell.label, "the label is core's, verbatim");
    assert.ok(cell.label.length > 0);
  });
  const given = state.cells.findIndex((cell) => cell.given);
  assert.ok(state.cells[given].label.includes(coreText.CELL_GIVEN_TEXT), "a given cell says so in core's words");
  const empty = state.cells.findIndex((cell) => cell.value === 0);
  assert.ok(!state.cells[empty].label.includes(coreText.CELL_GIVEN_TEXT));
}

{
  const board = makeMockBoard();
  const state = { cells: Array.from({ length: 81 }, () => ({ value: 0, given: false, conflict: false, marks: 0 })), selected: { row: 1, col: 2 }, region: [0, 1, 11] };
  boardMod.renderBoard(board, state, makeRenderElement());
  assert.deepEqual(cellsWith(board, "selected"), ["1,2"], "the selected cell comes from core's snapshot");
  assert.deepEqual(cellsWith(board, "region"), ["0,0", "0,1", "1,2"], "the region is the cells core lists");
  boardMod.renderBoard(board, { ...state, selected: null, region: null }, makeRenderElement());
  assert.deepEqual(cellsWith(board, "selected"), []);
  assert.deepEqual(cellsWith(board, "region"), []);
}

{
  // Hilight Digit: the page draws the flag core puts on each cell, and decides nothing.
  const board = makeMockBoard();
  const cells = Array.from({ length: 81 }, (_, i) => ({ value: 0, given: false, conflict: false, marks: 0, hilight: i === 4 || i === 40 }));
  boardMod.renderBoard(board, { cells, selected: null, region: null }, makeRenderElement());
  assert.deepEqual(cellsWith(board, "hilight"), ["0,4", "4,4"], "the hilight is the cells core flags");
  boardMod.renderBoard(board, { cells: cells.map((c) => ({ ...c, hilight: false })), selected: null, region: null }, makeRenderElement());
  assert.deepEqual(cellsWith(board, "hilight"), []);
}

{
  // A long press on a placed digit asks core to hilight it; the release is not a tap and the selection stays put.
  const { game, session } = await playGame();
  const board = makeMockBoard();
  const createElement = makeRenderElement();
  boardMod.renderBoard(board, session.state, createElement);
  const steps = webSteps.webSteps(game, session, { statusEl: asFake({ textContent: "", className: "" }) });
  let buzzes = 0;
  const controller = boardMod.wireSelection(board, { game, session, steps, createElement, onHilighted: () => (buzzes += 1) });
  const given = session.state.cells.findIndex((c) => c.given);
  const [row, col] = [Math.floor(given / 9), given % 9];
  const target = { closest: () => cellAt(board, row, col) };
  board.play._listeners.pointerdown({ target });
  await new Promise((resolve) => setTimeout(resolve, longPressMod.LONG_PRESS_MS + 100));
  await settleFlow();
  assert.ok(cellsWith(board, "hilight").length >= 1, "core hilights the digit's cells");
  assert.equal(buzzes, 1, "core's reply says a digit was hilighted, so the platform buzzes");
  board.play._listeners.pointerup({});
  board.play._listeners.click({ target });
  await settleFlow();
  assert.equal(controller.getSelection(), null, "the release after a long press selects nothing");
  assert.ok(cellsWith(board, "hilight").length >= 1, "and does not clear the hilight");
}

{
  const { handleEditAction } = await import("./menus/menu.js");
  const game = await loadGame();
  startNewGame(game);
  /** @type {any} */
  const session = { state: game.getState(), legend: game.getLegend() };
  const board = makeMockBoard();
  const status = asFake({ textContent: "", className: "" });
  const outcome = handleEditAction(
    "hint",
    game,
    board,
    asFake({ getSelection: () => ({ row: 1, col: 2 }), navigateTo() {} }),
    session,
    makeRenderElement(),
    { steps: webSteps.webSteps(game, session, { statusEl: status }) },
  );
  await outcome.done;
  assert.match(status.textContent, /^C2 /, "hint targets the selected cell");
}

// ── play loop ──

assert.deepEqual(boardMod.parsePlayKey("5"), { type: "fill", digit: 5 });
assert.equal(boardMod.parsePlayKey("ArrowUp"), null);
assert.deepEqual(boardMod.parsePlayKey("Backspace"), { type: "clear" });
assert.deepEqual(boardMod.parsePlayKey(" "), { type: "clear" });
assert.deepEqual(boardMod.parsePlayKey("", "Space"), { type: "clear" });
assert.deepEqual(boardMod.parsePlayKey("", "Backspace"), { type: "clear" });
assert.deepEqual(boardMod.parsePlayKey("", "Delete"), { type: "clear" });

/** @returns {any} */
const statusStub = () => ({ textContent: "", className: "" });

async function playGame(config = {}) {
  const game = await loadGame(config);
  startNewGame(game);
  /** @type {any} */
  const session = {
    state: game.getState(),
    legend: game.getLegend(),
    config: game.getConfig(),
  };
  return { game, session };
}

function selectedAt(board, row, col) {
  return { getSelection: () => ({ row, col }), navigateTo() {} };
}

{
  const { game, session } = await playGame({ show_region: true });
  const board = makeMockBoard();
  const createElement = makeRenderElement();
  boardMod.renderBoard(board, session.state, createElement);
  const steps = webSteps.webSteps(game, session, { statusEl: statusStub() });
  let selects = 0;
  const controller = boardMod.wireSelection(board, { game, session, steps, createElement, onSelect: () => (selects += 1) });
  assert.equal(board.tabIndex, undefined, "the grid is not a focus stop; its cells are");
  assert.equal(controller.getSelection(), null);

  board.play._docListeners.keydown?.({ key: "ArrowRight", preventDefault() {}, target: board.play });
  await settleFlow();
  assert.equal(controller.getSelection(), null, "an arrow with nothing selected and no focused cell does nothing");

  // Nothing selected and focus on a cell: an arrow, Enter or Space selects that cell in core.
  const cellOnly = (sel) => (sel === "[data-row][data-col]" ? cellAt(board, 0, 0) : null);
  const onCellA1 = (key) => ({ key, preventDefault() {}, target: { closest: cellOnly } });
  board.play._docListeners.keydown?.(onCellA1("ArrowDown"));
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 0, col: 0 }, "an arrow on a focused cell selects it");
  await controller.deselect();
  for (const key of ["Enter", " "]) {
    board.play._listeners.keydown?.(onCellA1(key));
    await settleFlow();
    assert.deepEqual(controller.getSelection(), { row: 0, col: 0 }, `${JSON.stringify(key)} on a focused cell selects it`);
    await controller.deselect();
  }

  // Tab onto a cell selects it once; a mouse focus does not (the click that follows would deselect it).
  const focusOnA1 = (keyboard) => ({ preventDefault() {}, target: { matches: () => keyboard, closest: cellOnly } });
  board.play._listeners.focusin?.(focusOnA1(false));
  await settleFlow();
  assert.equal(controller.getSelection(), null, "a mouse focus does not select");
  board.play._listeners.focusin?.(focusOnA1(true));
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 0, col: 0 }, "keyboard focus on a cell selects it when nothing is");
  board.play._listeners.focusin?.(focusOnA1(true));
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 0, col: 0 }, "focus with a selection changes nothing");
  await controller.deselect();

  const clickCell = (row, col, pressRow = row, pressCol = col) => {
    board.play._listeners.pointerdown?.({ target: { closest: () => cellAt(board, pressRow, pressCol) } });
    board.play._listeners.pointerup?.({});
    board.play._listeners.click({ target: { closest: () => cellAt(board, row, col) } });
    return settleFlow();
  };
  await clickCell(5, 5);
  assert.deepEqual(controller.getSelection(), { row: 5, col: 5 }, "a tap selects in core");
  assert.deepEqual(session.state.selected, { row: 5, col: 5 });
  assert.deepEqual(cellsWith(board, "selected"), ["5,5"]);
  assert.equal(cellsWith(board, "region").length, 21, "Show Region shades core's row, column and box");

  await clickCell(5, 5);
  assert.equal(controller.getSelection(), null, "tapping the selected cell again deselects");
  assert.deepEqual(cellsWith(board, "selected"), []);
  assert.deepEqual(cellsWith(board, "region"), []);

  await clickCell(1, 2, 0, 2);
  assert.deepEqual(controller.getSelection(), { row: 1, col: 2 }, "a click whose press began elsewhere selects");

  await controller.navigateTo(0, 0);
  board.play._docListeners.keydown?.({ key: "ArrowRight", preventDefault() {}, target: board.play });
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 0, col: 1 }, "an arrow moves core's selection");
  assert.equal(cellAt(board, 0, 1).focused, 0, "an arrow with focus off the board leaves focus alone");

  const onCell = { key: "ArrowDown", preventDefault() {}, target: cellAt(board, 0, 1) };
  board.play._docListeners.keydown?.(onCell);
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 1, col: 1 });
  assert.equal(cellAt(board, 1, 1).focused, 1, "an arrow with focus on a cell moves focus to the new selection");

  // Ctrl with an arrow jumps a box: core keeps the position and moves three cells.
  const jump = { key: "ArrowRight", ctrlKey: true, preventDefault() {}, target: cellAt(board, 1, 1) };
  board.play._docListeners.keydown?.(jump);
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 1, col: 4 }, "Ctrl+arrow jumps to the same position in the next box");

  // A menu or dialog keeps its arrows: the target sits inside the menu bar or a modal.
  board.play._docListeners.keydown?.({ key: "ArrowDown", preventDefault() {}, target: { closest: () => ({}) } });
  await settleFlow();
  assert.deepEqual(controller.getSelection(), { row: 1, col: 4 }, "an arrow inside a menu or dialog leaves the selection alone");

  await controller.deselect();
  assert.equal(controller.getSelection(), null);
  assert.equal(selects, 16, "every select and deselect reports once the board is redrawn");
}

{
  const board = makeMockBoard();
  const status = statusStub();
  const { game, session } = await playGame();
  const outcome = boardMod.handlePlayKey(game, board, selectedAt(board, 0, 2), "4", makeRenderElement(), "", { steps: webSteps.webSteps(game, session, { statusEl: status, promptDialog: promptDialogStub() }) });
  assert.equal(outcome.handled, true);
  await outcome.done;
  assert.equal(session.state.cells[boardMod.cellIndex(0, 2)].value, 4);
  assert.equal(digitOf(cellAt(board, 0, 2)), "4");
  assert.ok(cellAt(board, 0, 2).classList.contains("selected"), "a fill selects its cell in core");
  assert.equal(session.legend.undo, true);
}

{
  const board = makeMockBoard();
  const status = statusStub();
  const prompts = promptDialogStub();
  const { game, session } = await playGame();
  status.textContent = "before";
  const outcome = boardMod.handlePlayKey(game, board, selectedAt(board, 0, 0), "5", makeRenderElement(), "", { steps: webSteps.webSteps(game, session, { statusEl: status, promptDialog: prompts }) });
  assert.equal(outcome.handled, true);
  await outcome.done;
  assert.equal(status.textContent, "before");
  assert.match(prompts.lastText, /puzzle/i);
  assert.equal(prompts.shown.length, 1);
}

{
  const { game, session } = await playGame();
  const outcome = boardMod.handlePlayKey(
    game,
    makeMockBoard(),
    { getSelection: () => null, navigateTo() {} },
    "5",
    makeRenderElement(),
    "",
    { steps: webSteps.webSteps(game, session) },
  );
  assert.equal(outcome.handled, false);
}

{
  const board = makeMockBoard();
  const prompts = promptDialogStub();
  const { game, session } = await playGame({ auto_save: true });
  const host = hostFetch({ exists: false });
  const prevFetch = globalThis.fetch;
  globalThis.fetch = asFake(host.fetchFn);
  const outcome = boardMod.handlePlayKey(game, board, selectedAt(board, 0, 2), "4", makeRenderElement(), "", { steps: webSteps.webSteps(game, session, { statusEl: statusStub(), promptDialog: prompts }) });
  await outcome.done;
  globalThis.fetch = prevFetch;
  assert.equal(postedCurrentFile(host.calls)?.init?.method, "POST", "first autosave with nothing on disk writes the host file");
  assert.equal(prompts.shown.length, 0);
}

{
  const board = makeMockBoard();
  const prompts = promptDialogStub();
  const { game, session } = await playGame({ auto_save: true });
  const host = hostFetch({ exists: true });
  const prevFetch = globalThis.fetch;
  globalThis.fetch = asFake(host.fetchFn);
  const outcome = boardMod.handlePlayKey(game, board, selectedAt(board, 0, 2), "4", makeRenderElement(), "", { steps: webSteps.webSteps(game, session, { statusEl: statusStub(), promptDialog: prompts }) });
  await outcome.done;
  globalThis.fetch = prevFetch;
  assert.equal(prompts.shown.length, 0, "the first move after New does not ask to replace: the new game was already written and bound");
  assert.equal(postedCurrentFile(host.calls)?.init?.method, "POST", "the first move autosaves onto the already-bound file");
}

{
  const board = makeMockBoard();
  const { game, session } = await playGame();
  const digitBtnHandlers = {};
  const pad = {
    querySelectorAll(selector) {
      if (selector !== "[data-play-key]") return [];
      return [
        {
          dataset: { playKey: "4", playCode: "" },
          addEventListener(type, fn) {
            digitBtnHandlers[type] = fn;
          },
        },
      ];
    },
  };
  let shownLegend = null;
  boardMod.wirePlayLoop(board, game, selectedAt(board, 0, 2), session, {
    steps: webSteps.webSteps(game, session, { statusEl: statusStub(), promptDialog: promptDialogStub() }),
    playPadEl: pad,
    createElement: makeRenderElement(),
    onLegendChange: (legend) => {
      shownLegend = legend;
    },
  });
  digitBtnHandlers.click?.();
  await settleFlow();
  assert.equal(game.getState().cells[boardMod.cellIndex(0, 2)].value, 4);
  assert.equal(shownLegend?.undo, true);
}

{
  // Focus on a pad button keeps the keyboard's digits working; Space stays the button's own press.
  const board = makeMockBoard();
  const { game, session } = await playGame();
  /** @type {Record<string, (event: any) => void>} */
  const padHandlers = {};
  const pad = {
    querySelectorAll: () => [],
    addEventListener(type, fn) {
      padHandlers[type] = fn;
    },
  };
  boardMod.wirePlayLoop(board, game, selectedAt(board, 0, 2), session, {
    steps: webSteps.webSteps(game, session, { statusEl: statusStub(), promptDialog: promptDialogStub() }),
    playPadEl: pad,
    createElement: makeRenderElement(),
  });
  let prevented = 0;
  const press = (key, code = "") => padHandlers.keydown?.({ key, code, preventDefault: () => (prevented += 1) });
  press(" ", "Space");
  await settleFlow();
  assert.equal(prevented, 0, "Space on a pad button is left to the button");
  press("4", "Digit4");
  await settleFlow();
  assert.equal(game.getState().cells[boardMod.cellIndex(0, 2)].value, 4, "a digit typed with focus on the pad fills the selected cell");
  assert.equal(prevented, 1);
}

console.log("board.test.mjs OK");
