// board.js — DOM board shell: render GameSnapshot (with core's selection and region), select input, play loop.

import * as stepRunner from "./flows/step_runner.js";
import * as longPress from "./long_press.js";

/** @typedef {import("./types").GameApi} GameApi */
/** @typedef {import("./types").FlowHandlers} FlowHandlers */
/** @typedef {import("./types").FlowStep} FlowStep */
/** @typedef {import("./types").ShowGameStep} ShowGameStep */
/** @typedef {import("./types").BoardSelection} BoardSelection */

const GRID_SIZE = 9;
export const FRAME_SIZE = 11;
export const PLAY_OFFSET = 1;
export const GUTTER_FR = 1;
export const PLAY_FR = 2;
export const COLUMN_LETTERS = "ABCDEFGHI";

/**
 * @param {HTMLElement} frameEl
 * @returns {HTMLElement | null}
 */
export function getPlayGrid(frameEl) {
  return frameEl.querySelector(".board-play");
}

/**
 * Build symmetric frame shell once; return inner 9×9 play grid.
 * @param {HTMLElement} frameEl
 * @param {(tag: string) => HTMLElement} createElement
 */
export function ensureBoardFrame(frameEl, createElement = (tag) => document.createElement(tag)) {
  if (typeof frameEl.querySelector === "function") {
    const existing = getPlayGrid(frameEl);
    if (existing) return existing;
  }

  frameEl.classList.add("board-frame");
  frameEl.replaceChildren();
  frameEl.setAttribute("role", "group");
  frameEl.setAttribute("aria-label", "Sudoku board");

  const playEnd = PLAY_OFFSET + GRID_SIZE;

  for (let r = 0; r < FRAME_SIZE; r += 1) {
    for (let c = 0; c < FRAME_SIZE; c += 1) {
      if (r >= PLAY_OFFSET && r < playEnd && c >= PLAY_OFFSET && c < playEnd) continue;

      const el = createElement("div");
      // Legends and gutters are for the eye: each cell's spoken label already names its column and row.
      el.setAttribute("aria-hidden", "true");
      el.style.gridRow = String(r + 1);
      el.style.gridColumn = String(c + 1);

      if ((r === 0 || r === playEnd) && c >= PLAY_OFFSET && c < playEnd) {
        el.classList.add("label-cell", "col-label");
        el.textContent = COLUMN_LETTERS[c - PLAY_OFFSET];
      } else if ((c === 0 || c === playEnd) && r >= PLAY_OFFSET && r < playEnd) {
        el.classList.add("label-cell", "row-label");
        el.textContent = String(r - PLAY_OFFSET + 1);
      } else {
        el.classList.add("gutter-cell");
      }
      frameEl.appendChild(el);
    }
  }

  const playEl = createElement("div");
  playEl.classList.add("board-play");
  playEl.setAttribute("role", "grid");
  playEl.style.gridColumn = "2 / 11";
  playEl.style.gridRow = "2 / 11";
  frameEl.appendChild(playEl);
  return playEl;
}

/** @param {HTMLElement} boardEl */
function resolvePlayGrid(boardEl) {
  if (boardEl.classList?.contains("board-play")) return boardEl;
  if (typeof boardEl.querySelector === "function") {
    const play = getPlayGrid(boardEl);
    if (play) return play;
    return ensureBoardFrame(boardEl);
  }
  return boardEl;
}

/**
 * Flat cell index, as core's snapshot numbers cells (`region` lists these).
 * @param {number} row
 * @param {number} col
 */
export function cellIndex(row, col) {
  return row * GRID_SIZE + col;
}

/**
 * The digits (1..9) marked in a cell's 9-bit `marks`: bit `k` is digit `k + 1`.
 * @param {number} marks
 */
export function markDigits(marks) {
  /** @type {number[]} */
  const digits = [];
  for (let k = 0; k < GRID_SIZE; k += 1) if (marks & (1 << k)) digits.push(k + 1);
  return digits;
}

/**
 * Marks to draw in a cell: exactly the ones core's snapshot carries.
 *
 * Core decides which cells show marks, from Auto Pencil, Pencil and Show Pencil Marks, so the page
 * draws what it is handed and never gates on `marks_visible` itself.
 * @param {import("./types").CellSnapshot} cell
 * @returns {number}
 */
function shownMarks(cell) {
  return cell.marks ?? 0;
}

/**
 * A cell's marks as a 3×3 grid of nine slots; a digit always sits in its own slot and an unset one is blank.
 * @param {number} marks
 * @param {(tag: string) => HTMLElement} createElement
 */
function marksGrid(marks, createElement) {
  const grid = createElement("div");
  grid.classList.add("marks");
  grid.setAttribute("aria-hidden", "true");
  for (let k = 0; k < GRID_SIZE; k += 1) {
    const slot = createElement("span");
    if (marks & (1 << k)) slot.textContent = String(k + 1);
    grid.appendChild(slot);
  }
  return grid;
}

/** @param {import("./types").CellSnapshot} cell */
export function formatDigit(cell) {
  return cell.value === 0 ? "" : String(cell.value);
}

/**
 * @param {number} row
 * @param {number} col
 * @param {import("./types").CellSnapshot} cell
 */
export function cellClasses(row, col, cell) {
  const classes = ["cell"];
  if (cell.given) classes.push("given");
  else if (cell.value === 0) classes.push("empty");
  else classes.push("player");
  if (cell.conflict) classes.push("conflict");
  if (cell.hilight) classes.push("hilight");
  if (col % 3 === 2 && col !== GRID_SIZE - 1) classes.push("box-right");
  if (row % 3 === 2 && row !== GRID_SIZE - 1) classes.push("box-bottom");
  return classes;
}

/**
 * What to draw for each cell; the selected cell and its region come from core's snapshot.
 * @param {import("./types").GameState} state
 */
export function boardCellDescriptors(state) {
  const region = new Set(state.region ?? []);
  const selected = state.selected ?? null;
  return state.cells.map((cell, index) => {
    const row = Math.floor(index / GRID_SIZE);
    const col = index % GRID_SIZE;
    const classes = cellClasses(row, col, cell);
    if (selected?.row === row && selected?.col === col) classes.push("selected");
    if (region.has(index)) classes.push("region");
    return {
      row,
      col,
      cell,
      classes,
      text: formatDigit(cell),
      marks: shownMarks(cell),
      label: cell.label,
    };
  });
}

/**
 * Roving tab stop: the selected cell is the board's one `tabindex=0`; with nothing selected, A1 is.
 * @param {import("./types").GameState} state
 * @param {number} row
 * @param {number} col
 */
export function isTabStop(state, row, col) {
  const selected = state.selected ?? { row: 0, col: 0 };
  return selected.row === row && selected.col === col;
}

/**
 * @param {HTMLElement} frameEl
 * @param {import("./types").GameState} state
 * @param {(tag: string) => HTMLElement} createElement
 */
export function renderBoard(frameEl, state, createElement = (tag) => document.createElement(tag)) {
  const playEl =
    typeof frameEl.querySelector === "function"
      ? ensureBoardFrame(frameEl, createElement)
      : resolvePlayGrid(frameEl);
  const descriptors = boardCellDescriptors(state);
  const cellNodes = playEl.querySelectorAll ? playEl.querySelectorAll("[role=gridcell]") : playEl.children;
  const existing = /** @type {HTMLElement[]} */ (cellNodes ? Array.from(cellNodes) : []);
  // The same 81 nodes are repainted, never replaced: a screen reader's focus sits on a node, and a
  // destroyed node throws it to another cell, so the next double-tap lands on the wrong control.
  if (existing.length === descriptors.length) {
    descriptors.forEach((descriptor, index) => paintCell(existing[index], descriptor, state, createElement));
    return;
  }
  const cells = descriptors.map((descriptor) => {
    const el = createElement("div");
    el.dataset.row = String(descriptor.row);
    el.dataset.col = String(descriptor.col);
    el.setAttribute("role", "gridcell");
    paintCell(el, descriptor, state, createElement);
    return el;
  });
  // Nine row elements, so a screen reader reads a 9 by 9 grid, not one row of 81 columns.
  const rows = Array.from({ length: GRID_SIZE }, (_, row) => {
    const rowEl = createElement("div");
    rowEl.setAttribute("role", "row");
    rowEl.classList.add("board-row");
    for (const cell of cells.slice(row * GRID_SIZE, (row + 1) * GRID_SIZE)) rowEl.appendChild(cell);
    return rowEl;
  });
  playEl.replaceChildren(...rows);
}

/**
 * A drawn digit that is visible but not in the accessibility tree.
 * @param {string} text
 * @param {(tag: string) => HTMLElement} createElement
 * @returns {HTMLElement}
 */
function hiddenText(text, createElement) {
  const el = createElement("span");
  el.setAttribute("aria-hidden", "true");
  el.textContent = text;
  return el;
}

/** What each cell node last showed, so an unchanged cell is not touched. */
const paintedCells = new WeakMap();

/**
 * Make one cell node show `descriptor`; a node already showing it is left alone.
 * @param {HTMLElement} el
 * @param {ReturnType<typeof boardCellDescriptors>[number]} descriptor
 * @param {import("./types").GameState} state
 * @param {(tag: string) => HTMLElement} createElement
 */
function paintCell(el, descriptor, state, createElement) {
  const { row, col, classes, text, marks, label } = descriptor;
  const tab = isTabStop(state, row, col) ? "0" : "-1";
  const shown = JSON.stringify([classes, text, marks, label ?? null, tab]);
  if (paintedCells.get(el) === shown) return;
  paintedCells.set(el, shown);
  el.className = "";
  el.classList.add(...classes);
  // The drawn digit and marks are hidden from the tree: the label says them, and the tree's own text
  // would be read again as a number (marks 2 4 7 as "two hundred forty seven").
  el.textContent = "";
  if (text) el.appendChild(hiddenText(text, createElement));
  if (marks) el.appendChild(marksGrid(marks, createElement));
  // The words are core's; the page only hands them to the screen reader.
  if (label) el.setAttribute("aria-label", label);
  else el.removeAttribute?.("aria-label");
  el.setAttribute("tabindex", tab);
}

/**
 * @param {HTMLElement} statusEl
 * @param {string} message
 * @param {{ error?: boolean, busy?: boolean }} [flags]
 */
export function setStatus(statusEl, message, { error = false, busy = false } = {}) {
  statusEl.textContent = message;
  statusEl.className = error ? "error" : busy ? "generating" : "";
}

/**
 * Deliver a press to core: on the cell `at`, or on nothing when `at` is null. Core decides what it
 * means (ending a hilight, else select or deselect); the board redraws from core's frame.
 * @param {GameApi} game
 * @param {{ row: number, col: number } | null} at
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function pressCell(game, at, options) {
  /** @type {import("./types").ExecAction} */
  const action = at ? { action: "press", row: at.row, col: at.col } : { action: "press" };
  return runBoardCommand(game, action, options);
}

/**
 * Ask core to move the selection one move from where it is (A1 when nothing is selected); core
 * resolves the cell and the board redraws from its frame.
 * @param {GameApi} game
 * @param {{ direction: "up" | "down" | "left" | "right", unit?: "cell" | "box" }} move
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function navigateSelection(game, move, options) {
  return runBoardCommand(game, { action: "navigate", ...move }, options);
}

/**
 * Ask core to hilight the digit at `at`; the board redraws from core's frame.
 * @param {GameApi} game
 * @param {{ row: number, col: number }} at
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function hilightCell(game, at, options) {
  return runBoardCommand(game, { action: "hilight_digit", row: at.row, col: at.col }, options);
}

/** The direction each arrow key names; core resolves it to a cell. */
const ARROW_DIRECTIONS = /** @type {Record<string, "up" | "down" | "left" | "right">} */ ({
  ArrowUp: "up",
  ArrowDown: "down",
  ArrowLeft: "left",
  ArrowRight: "right",
});
/** Places that keep the arrow keys for themselves: text fields, the menu bar and any dialog. */
const ARROW_OWNERS = "input, textarea, select, [contenteditable=true], #menu-bar, [aria-modal=true]";
/** Keys that select the focused cell when nothing is selected yet. */
const SELECT_KEYS = new Set(["Enter", " "]);

/**
 * Ask core to move the selection to the cell `at`; the board redraws from core's frame.
 * @param {GameApi} game
 * @param {{ row: number, col: number }} at
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function navigateToCell(game, at, options) {
  return runBoardCommand(game, { action: "navigate", row: at.row, col: at.col }, options);
}

/**
 * Ask core to drop the selection; the board redraws from core's frame.
 * @param {GameApi} game
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function deselectCell(game, options) {
  return runBoardCommand(game, { action: "deselect" }, options);
}


/**
 * Taps send press and arrow keys send navigate; focused-cell keys send navigate to that cell; the selection is core's, read from the session.
 * @param {HTMLElement} frameEl
 * @param {{ game: GameApi, session: import("./types").WebSession, steps: FlowHandlers, createElement?: (tag: string) => HTMLElement, onSelect?: () => void, onHilighted?: () => void }} options
 */
export function wireSelection(frameEl, { game, session, steps, createElement, onSelect, onHilighted }) {
  const playEl = resolvePlayGrid(frameEl);
  /** @returns {{ row: number, col: number } | null} */
  const current = () => session.state?.selected ?? null;
  /** @param {{ row: number, col: number }} at */
  const goTo = (at) => navigateToCell(game, at, { boardEl: frameEl, createElement, steps, onShown: () => onSelect?.() });
  const clear = () => deselectCell(game, { boardEl: frameEl, createElement, steps, onShown: () => onSelect?.() });
  /** @param {{ direction: "up" | "down" | "left" | "right", unit: "cell" | "box" }} move */
  const navigate = (move) =>
    navigateSelection(game, move, { boardEl: frameEl, createElement, steps, onShown: () => onSelect?.() });

  // The grid itself is not a focus stop: a focusable grid makes TalkBack read it as one item, so each cell is one.

  /**
   * The rendered cell node at `at`.
   * @param {{ row: number, col: number }} at
   * @returns {HTMLElement | null}
   */
  const cellNode = (at) => playEl.querySelector(`[data-row="${at.row}"][data-col="${at.col}"]`);

  /** @param {Event} event */
  const cellFromEvent = (event) => cellFromElement(/** @type {Element | null} */ (event.target));

  /** @param {Element | null} target */
  const cellFromElement = (target) => {
    const el = /** @type {HTMLElement | null | undefined} */ (target?.closest?.("[data-row][data-col]"));
    if (!el || !playEl.contains(el)) return null;
    return { row: Number(el.dataset.row), col: Number(el.dataset.col) };
  };

  /** Track press target so click-to-deselect only toggles off when press+click match. */
  /** @type {{ row: number, col: number } | null} */
  let pointerDownCell = null;
  const doc = playEl.ownerDocument ?? globalThis.document;
  doc.addEventListener(
    "pointerdown",
    (event) => {
      if (!playEl.contains(/** @type {Node | null} */ (event.target))) pointerDownCell = null;
    },
    { capture: true },
  );
  playEl.addEventListener("pointerdown", (event) => {
    pointerDownCell = cellFromEvent(event);
  });
  // A long press asks core to hilight the cell's digit; core's reply says whether one lit, and only then the
  // platform buzzes. The release that follows the press is not a tap.
  const press = longPress.wireLongPress(playEl, {
    cellFromElement,
    onLongPress: (cell) =>
      void hilightCell(game, cell, {
        boardEl: frameEl,
        createElement,
        steps,
        onShown: (step) => {
          if (step.hilighted) onHilighted?.();
        },
      }),
  });
  playEl.addEventListener("click", (event) => {
    if (press.consumeFired()) return;
    const cell = cellFromEvent(event);
    if (!cell) return;
    const sameAsPress = pointerDownCell?.row === cell.row && pointerDownCell?.col === cell.col;
    // A press that began on another cell is not a press on this one: it selects, as it always did.
    if (!sameAsPress) {
      void goTo(cell);
      return;
    }
    void pressCell(game, cell, { boardEl: frameEl, createElement, steps, onShown: () => onSelect?.() });
  });

  /**
   * Nothing is selected and focus is on a cell: select that cell, so a keyboard or screen-reader player
   * can start from the cell they tabbed to, or arrive on. Core does the selecting; with a selection the keys keep their meaning.
   * @param {Event} event a key or focus event whose target is the cell
   */
  const selectFocusedCell = (event) => {
    const cell = cellFromElement(/** @type {Element | null} */ (event.target));
    if (!cell) return;
    event.preventDefault();
    void goTo(cell);
  };

  /** @param {KeyboardEvent} event */
  const onArrowKey = (event) => {
    const direction = ARROW_DIRECTIONS[event.key];
    if (!direction) return;
    const target = /** @type {Element | null} */ (event.target);
    if (typeof target?.closest === "function" && target.closest(ARROW_OWNERS)) return;
    if (!current()) {
      selectFocusedCell(event);
      return;
    }
    // ARIA grid pattern: focus already on a cell follows the selection, so a screen reader speaks the
    // new cell from the tree. Focus elsewhere (the pad) stays put; arrows still move the selection.
    const focusWasOnBoard = playEl.contains(/** @type {Node | null} */ (target));
    const unit = event.ctrlKey ? "box" : "cell";
    event.preventDefault();
    void navigate({ direction, unit }).then(() => {
      const moved = current();
      if (focusWasOnBoard && moved) cellNode(moved)?.focus?.();
    });
  };

  doc.addEventListener("keydown", onArrowKey);
  // Enter or Space on a focused cell starts a selection; with one, Space clears (the play loop) as before.
  playEl.addEventListener("keydown", (event) => {
    if (!SELECT_KEYS.has(event.key) || current()) return;
    selectFocusedCell(event);
  });
  // Tab onto a cell with nothing selected selects it once, so the selector shows. A mouse click also
  // focuses the cell and then presses it, so only keyboard focus (`:focus-visible`) counts.
  playEl.addEventListener("focusin", (event) => {
    const target = /** @type {Element | null} */ (event.target);
    if (current() || !target?.matches?.(":focus-visible")) return;
    selectFocusedCell(event);
  });

  return {
    /** Core's selected cell, or null. */
    getSelection() {
      const selected = current();
      return selected ? { ...selected } : null;
    },
    /** @param {number} row @param {number} col */
    navigateTo: (row, col) => goTo({ row, col }),
    deselect: () => clear(),
  };
}

/**
 * Keyboard/pad input parser for gameplay edits (`fill`/`clear`).
 * @param {string} key
 * @param {string} code
 * @returns {{ type: "fill", digit: number } | { type: "clear" } | null}
 */
export function parsePlayKey(key, code = "") {
  if (key.length === 1 && key >= "1" && key <= "9") {
    return { type: "fill", digit: Number(key) };
  }
  if (key === "0" || code === "Digit0" || code === "Numpad0") {
    return { type: "clear" };
  }
  if (key === " " || key === "Spacebar" || code === "Space") {
    return { type: "clear" };
  }
  if (
    key === "Delete" ||
    key === "Backspace" ||
    code === "Delete" ||
    code === "Backspace"
  ) {
    return { type: "clear" };
  }
  return null;
}

/**
 * Run a board command through core and redraw from the game core shows.
 * @param {GameApi} game
 * @param {import("./types").ExecAction} action
 * @param {{ boardEl: HTMLElement, createElement?: (tag: string) => HTMLElement, steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function runBoardCommand(game, action, { boardEl, createElement, steps, onShown }) {
  return stepRunner.runCommand(game, action, steps, (step) => {
    renderBoard(boardEl, step.state, createElement);
    onShown?.(step);
  });
}

/**
 * Run one play key against the selected cell through core.
 * @param {GameApi} game
 * @param {HTMLElement} boardEl
 * @param {BoardSelection} selection
 * @param {string} key
 * @param {((tag: string) => HTMLElement) | undefined} createElement
 * @param {string} code
 * @param {{ steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function handlePlayKey(
  game,
  boardEl,
  selection,
  key,
  createElement,
  code,
  { steps, onShown },
) {
  const play = parsePlayKey(key, code);
  if (!play) return { handled: false };
  const sel = selection.getSelection();
  if (!sel) return { handled: false };
  const { row, col } = sel;
  /** @type {import("./types").ExecAction} */
  const action =
    play.type === "fill" ? { action: "fill", row, col, digit: play.digit } : { action: "clear", row, col };
  const done = runBoardCommand(game, action, { boardEl, createElement, steps, onShown });
  return { handled: true, done };
}

/**
 * Board key + play-pad event loop that feeds `handlePlayKey` and syncs legend hooks.
 * @param {HTMLElement} frameEl
 * @param {GameApi} game
 * @param {BoardSelection} selection
 * @param {import("./types").WebSession} session
 * @param {{ steps: FlowHandlers, onLegendChange?: (legend: Record<string, boolean>) => void, playPadEl?: HTMLElement | null, createElement?: (tag: string) => HTMLElement }} options
 */
export function wirePlayLoop(
  frameEl,
  game,
  selection,
  session,
  { steps, onLegendChange, playPadEl = null, createElement },
) {
  const playEl = resolvePlayGrid(frameEl);
  /**
   * @param {string} key
   * @param {string} [code]
   */
  const runPlayInput = (key, code = "") =>
    handlePlayKey(game, frameEl, selection, key, createElement, code, {
      steps,
      onShown: (step) => onLegendChange?.(step.legend),
    });
  playEl.addEventListener("keydown", (event) => {
    const outcome = runPlayInput(event.key, event.code);
    if (!outcome.handled) return;
    event.preventDefault();
  }, { capture: true });
  // Focus on a pad button keeps the keyboard's digits and Delete working; Space stays the button's own press.
  playPadEl?.addEventListener?.("keydown", (event) => {
    if (event.key === " ") return;
    const outcome = runPlayInput(event.key, event.code);
    if (outcome.handled) event.preventDefault();
  });

  if (playPadEl?.querySelectorAll) {
    for (const btn of /** @type {NodeListOf<HTMLElement>} */ (playPadEl.querySelectorAll("[data-play-key]"))) {
      btn.addEventListener("click", () => {
        const key = btn.dataset?.playKey ?? "";
        const code = btn.dataset?.playCode ?? "";
        runPlayInput(key, code);
      });
    }
  }

  return {
    getState() {
      return session.state;
    },
    getLegend() {
      return session.legend;
    },
  };
}
