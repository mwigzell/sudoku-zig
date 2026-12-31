// menu.js — Edit menu: undo/redo/bookmark/rewind/copy/paste/solve/hint.

import * as menuBar from "./menu_bar.js";
import * as board from "../board.js";

import * as menuBarMod from "./menu_bar.js";
import * as stepRunner from "../flows/step_runner.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").FlowStep} FlowStep */
/** @typedef {import("../types").ShowGameStep} ShowGameStep */
/** @typedef {"undo" | "redo" | "bookmark" | "rewind" | "solve" | "reset" | "copy" | "paste" | "hint"} EditAction */

const PASTE_COMMAND = "paste";
const COPY_COMMAND = "copy";

/**
 * Mirror the legend flags onto the Edit controls.
 * @param {Record<string, boolean>} legend
 * @param {Record<string, HTMLButtonElement | null | undefined>} controls
 */
export function syncEditMenu(legend, controls) {
  menuBarMod.syncMenuBar(legend, controls);
}

/**
 * Edit → Copy: core has the puzzle put on the clipboard; denied leaves the board intact.
 * @param {GameApi} game
 * @param {import("../types").WebSession} session
 * @param {FlowHandlers} steps
 */
export async function handleCopyPuzzle(game, session, steps) {
  if (!session.snapshot.legend[menuBar.LEGEND_WIRE_COPY]) return { handled: false };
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
  if (!session.snapshot.legend[menuBar.LEGEND_WIRE_PASTE]) return { handled: false };
  return { handled: true, done: stepRunner.runCommand(game, { action: PASTE_COMMAND }, steps, onShown) };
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
  if (action in session.snapshot.legend && !session.snapshot.legend[action]) return { handled: false };
  const payload = execPayloadForEditAction(action, selection);
  const done = board.runBoardCommand(game, payload, { boardEl, createElement, steps, onShown });
  return { handled: true, done };
}

/**
 * Wires edit controls onto one shared edit action dispatcher.
 * @param {HTMLButtonElement} undoBtn
 * @param {HTMLButtonElement} redoBtn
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
    copy: copyBtn,
    paste: pasteBtn,
  };

  const syncEdit = () => {
    if (syncLegend) syncLegend();
    syncEditMenu(session.snapshot.legend, controls);
  };
  syncEdit();

  /** @param {EditAction} action */
  const run = (action) =>
    handleEditAction(action, game, boardEl, selection, session, createElement, { steps, onShown: syncEdit });

  undoBtn.addEventListener("click", () => {
    closeMenus?.();
    run("undo");
  });
  redoBtn.addEventListener("click", () => {
    closeMenus?.();
    run("redo");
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
      board.renderBoard(boardEl, step.snapshot, createElement);
      syncEdit();
    });
  });
  if (typeof root.querySelector === "function") {
    const solveBtn = root.querySelector("#edit-solve");
    if (solveBtn) solveBtn.addEventListener("click", () => {
      closeMenus?.();
      run("solve");
    });
    // Core asks the confirmation and restarts the game; the page only carries the click to it.
    const resetBtn = root.querySelector("#edit-reset");
    if (resetBtn) resetBtn.addEventListener("click", () => {
      closeMenus?.();
      run("reset");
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

  return { sync: syncEdit, run };
}
