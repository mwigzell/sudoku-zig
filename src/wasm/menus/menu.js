// menu.js — Edit menu: undo/redo/bookmark/rewind/solve/deselect (web only; native has no cell selection).

import * as menuBar from "./menu_bar.js";
import * as board from "../board.js";

import * as menuBarMod from "./menu_bar.js";
import * as stepRunner from "../flows/step_runner.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").FlowStep} FlowStep */
/** @typedef {import("../types").ShowGameStep} ShowGameStep */
/** @typedef {"undo" | "redo" | "bookmark" | "rewind" | "solve" | "copy" | "paste" | "deselect" | "hint"} EditAction */

const PASTE_COMMAND = "paste";
const COPY_COMMAND = "copy";

/**
 * Mirror legend flags and deselect enablement (active only when core has a cell selected).
 * @param {Record<string, boolean>} legend
 * @param {Record<string, HTMLButtonElement | null | undefined>} controls
 * @param {import("../types").BoardSelection | null | undefined} selection
 */
export function syncEditMenu(legend, controls, selection) {
  menuBarMod.syncMenuBar(legend, controls);
  if (controls.deselect) controls.deselect.disabled = selection?.getSelection?.() == null;
}

/**
 * Used by Escape handling to avoid deselect while a menubar popup is active.
 * @param {Document} root
 */
export function anyMenuOpen(root) {
  if (typeof root.querySelectorAll !== "function") return false;
  return [...root.querySelectorAll("#menu-bar .menu")].some((menu) => /** @type {HTMLElement} */ (menu).dataset.open === "true");
}

/**
 * Edit → Copy: core has the puzzle put on the clipboard; denied leaves the board intact.
 * @param {GameApi} game
 * @param {import("../types").WebSession} session
 * @param {FlowHandlers} steps
 */
export async function handleCopyPuzzle(game, session, steps) {
  if (!session.legend[menuBar.LEGEND_WIRE_COPY]) return { handled: false };
  const outcome = await stepRunner.runCommand(game, { action: COPY_COMMAND }, steps);
  return { handled: true, ok: outcome.kind === stepRunner.OUTCOME_SHOW_STATUS };
}

/**
 * Edit → Paste: core asks for the clipboard puzzle and loads it; a read or load failure keeps the board.
 * @param {GameApi} game
 * @param {import("../types").WebSession} session
 * @param {FlowHandlers} steps
 * @param {(step: ShowGameStep) => void} [onShown]
 */
export function handlePastePuzzle(game, session, steps, onShown) {
  if (!session.legend[menuBar.LEGEND_WIRE_PASTE]) return { handled: false };
  return { handled: true, done: stepRunner.runCommand(game, { action: PASTE_COMMAND }, steps, onShown) };
}

/**
 * Deselect in core when a cell is selected; `done` settles once the board is redrawn.
 * @param {import("../types").BoardSelection} selection
 * @returns {{ handled: false } | { handled: true, done: ReturnType<import("../types").BoardSelection["deselect"]> }}
 */
export function handleDeselect(selection) {
  if (!selection.getSelection()) return { handled: false };
  return { handled: true, done: selection.deselect() };
}

/** Hint carries core's selected cell as its target (board-wide when none); other edit actions carry nothing. */
/**
 * @param {EditAction} action
 * @param {import("../types").BoardSelection} selection
 * @returns {import("../types").ExecAction}
 */
function execPayloadForEditAction(action, selection) {
  if (action !== "hint") return { action };
  const sel = selection.getSelection();
  if (!sel) return { action: "hint" };
  return { action: "hint", row: sel.row, col: sel.col };
}

/**
 * Edit dispatcher: actions the legend disables are not handled; the rest run through core.
 * @param {EditAction} action
 * @param {GameApi} game
 * @param {HTMLElement} boardEl
 * @param {import("../types").BoardSelection} selection
 * @param {import("../types").WebSession} session
 * @param {(tag: string) => HTMLElement} createElement
 * @param {{ steps: FlowHandlers, onShown?: (step: ShowGameStep) => void }} options
 */
export function handleEditAction(
  action,
  game,
  boardEl,
  selection,
  session,
  createElement,
  { steps, onShown },
) {
  if (action in session.legend && !session.legend[action]) return { handled: false };
  const payload = execPayloadForEditAction(action, selection);
  const done = board.runBoardCommand(game, payload, { boardEl, createElement, steps, onShown });
  return { handled: true, done };
}

/**
 * Wires edit controls and Escape (deselect) onto one shared edit action dispatcher.
 * @param {HTMLButtonElement} undoBtn
 * @param {HTMLButtonElement} redoBtn
 * @param {HTMLButtonElement} deselectBtn
 * @param {GameApi} game
 * @param {HTMLElement} boardEl
 * @param {import("../types").BoardSelection} selection
 * @param {import("../types").WebSession} session
 * @param {(tag: string) => HTMLElement} createElement
 * @param {Document} root
 * @param {{ steps: FlowHandlers, syncLegend?: () => void, copyBtn?: HTMLButtonElement, pasteBtn?: HTMLButtonElement, closeMenus?: () => void }} options
 */
export function wireEditMenu(
  undoBtn,
  redoBtn,
  deselectBtn,
  game,
  boardEl,
  selection,
  session,
  createElement,
  root = document,
  { steps, syncLegend, copyBtn, pasteBtn, closeMenus },
) {
  const controls = {
    undo: undoBtn,
    redo: redoBtn,
    deselect: deselectBtn,
    copy: copyBtn,
    paste: pasteBtn,
  };

  const syncEdit = () => {
    if (syncLegend) syncLegend();
    syncEditMenu(session.legend, controls, selection);
  };
  syncEdit();

  /** @param {EditAction} action */
  const run = (action) =>
    handleEditAction(action, game, boardEl, selection, session, createElement, { steps, onShown: syncEdit });

  const runDeselect = () => {
    const outcome = handleDeselect(selection);
    if (outcome.handled) void outcome.done.then(syncEdit);
    return outcome;
  };

  undoBtn.addEventListener("click", () => {
    closeMenus?.();
    run("undo");
  });
  redoBtn.addEventListener("click", () => {
    closeMenus?.();
    run("redo");
  });
  deselectBtn?.addEventListener("click", () => {
    closeMenus?.();
    runDeselect();
  });
  copyBtn?.addEventListener("click", (event) => {
    closeMenus?.();
    event?.stopPropagation?.();
    void handleCopyPuzzle(game, session, steps);
  });
  pasteBtn?.addEventListener("click", (event) => {
    closeMenus?.();
    event?.stopPropagation?.();
    handlePastePuzzle(game, session, steps, (step) => {
      board.renderBoard(boardEl, step.state, createElement);
      syncEdit();
    });
  });
  if (typeof root.querySelector === "function") {
    const solveBtn = root.querySelector("#edit-solve");
    if (solveBtn) solveBtn.addEventListener("click", () => {
      closeMenus?.();
      run("solve");
    });
    const hintBtn = root.querySelector("#edit-hint");
    if (hintBtn) hintBtn.addEventListener("click", () => {
      closeMenus?.();
      run("hint");
    });
    // Core owns both bookmark commands; the page only carries the click to it.
    const bookmarkBtn = root.querySelector("#edit-bookmark");
    if (bookmarkBtn) bookmarkBtn.addEventListener("click", () => {
      closeMenus?.();
      run("bookmark");
    });
    const rewindBtn = root.querySelector("#edit-rewind");
    if (rewindBtn) rewindBtn.addEventListener("click", () => {
      closeMenus?.();
      run("rewind");
    });
  }

  root.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      if (anyMenuOpen(root)) return;
      const outcome = runDeselect();
      if (!outcome.handled) return;
      event.preventDefault();
    }
  });

  return { sync: syncEdit, run, runDeselect };
}
