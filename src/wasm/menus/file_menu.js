// file_menu.js — File menu: each item runs its command through core with the platform's step handlers.

import * as statusBar from "../status_bar.js";
import * as settings from "./settings.js";
import * as board from "../board.js";
import * as menuBarMod from "./menu_bar.js";
import * as stepRunner from "../flows/step_runner.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FileMenuControls} FileMenuControls */
/** @typedef {import("../types").FileMenuWiring} FileMenuWiring */
/** @typedef {import("../types").MenuBar} MenuBar */
/** @typedef {import("../types").WebSession} WebSession */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */

const NEW_COMMAND = "new";
const OPEN_COMMAND = "open";
const IMPORT_COMMAND = "import";
const SAVE_COMMAND = "save";
const SAVE_AS_COMMAND = "save_as";
const EXPORT_COMMAND = "export";
const GAME_INFO_COMMAND = "game_info";
const STOPWATCH_COMMAND = "stopwatch";
const PAUSE_STATE = "pause";

/** @typedef {{ label: string, difficulty: string, el: HTMLElement }} DifficultyButton */
/** @typedef {{ el: HTMLElement, buttons: DifficultyButton[], cancelBtn?: HTMLElement | null }} DifficultyDialog */
/** @typedef {import("../types").ExecAction} ExecAction */

/**
 * View-only refresh used after session has already been updated through shell helpers.
 * @param {HTMLElement} boardEl
 * @param {MenuBar} menuBar
 * @param {import("../types").GameSnapshot} snapshot
 * @param {((tag: string) => HTMLElement) | undefined} createElement
 * @param {(() => void) | undefined} onViewRefresh
 */
export function refreshSessionView(
  boardEl,
  menuBar,
  snapshot,
  createElement,
  onViewRefresh,
) {
  board.renderBoard(boardEl, snapshot, createElement);
  menuBar.sync();
  onViewRefresh?.();
}

/**
 * Fill `container` with one New button per choice of the table's difficulty row, labelled by core.
 * @param {HTMLElement} container
 * @param {import("../types").ConfigTable} table
 * @param {(tag: string) => HTMLElement} createElement
 * @returns {{ label: string, difficulty: string, el: HTMLElement }[]}
 */
export function buildDifficultyButtons(container, table, createElement) {
  container.replaceChildren();
  const choices = settings.configRow(table, settings.DIFFICULTY_FIELD).choices ?? [];
  return choices.map((choice) => {
    const el = createElement("button");
    el.setAttribute("type", "button");
    el.className = "new-difficulty-btn";
    el.textContent = choice.label;
    container.append(el);
    return { label: choice.label, difficulty: choice.name, el };
  });
}

/**
 * Difficulty sub-dialog for New — picking a level closes the dialog and drives generation.
 * @param {DifficultyDialog} dialog
 * @param {(difficulty: string) => unknown} onChoose
 */
export function wireDifficultyDialog(dialog, onChoose) {
  for (const button of dialog.buttons) {
    button.el.addEventListener("click", () => {
      dialog.el.hidden = true;
      return (async () => {
        await statusBar.waitForStatusPaint();
        try {
          await onChoose(button.difficulty);
        } catch (err) {
          console.error("New game failed:", err);
        }
      })();
    });
  }
  dialog.cancelBtn?.addEventListener("click", () => {
    dialog.el.hidden = true;
  });
  return {
    open() {
      dialog.el.hidden = false;
    },
    close() {
      dialog.el.hidden = true;
    },
  };
}

/**
 * Run a File command through core; the view follows the game core shows.
 * @param {FileMenuWiring} wiring
 * @param {ExecAction} action
 */
function runFileCommand(wiring, action) {
  const { game, session, boardEl, menuBar, createElement, onViewRefresh, steps } = wiring;
  return stepRunner.runCommand(game, action, steps, () =>
    refreshSessionView(boardEl, menuBar, session.snapshot, createElement, onViewRefresh));
}

/**
 * New opens the difficulty chooser; generation starts only after a pick.
 * @param {HTMLElement | null | undefined} button
 * @param {FileMenuWiring} wiring
 * @param {DifficultyDialog} difficultyDialog
 */
function wireNew(button, wiring, difficultyDialog) {
  const { session, menuBar } = wiring;
  /** @param {string} difficulty */
  const startNewGame = (difficulty) =>
    runFileCommand(wiring, { action: NEW_COMMAND, difficulty });
  const newDialog = wireDifficultyDialog(difficultyDialog, startNewGame);
  button?.addEventListener("click", () => {
    if (!session.snapshot.legend.new) return;
    menuBar.closeAll?.();
    newDialog.open();
  });
}

/**
 * Open and Import: core asks the platform for the file and loads it.
 * @param {HTMLElement | null | undefined} button
 * @param {FileMenuWiring} wiring
 * @param {string} legendKey
 * @param {"open" | "import"} command
 */
function wireLoad(button, wiring, legendKey, command) {
  button?.addEventListener("click", async () => {
    if (!wiring.session.snapshot.legend[legendKey]) return;
    await runFileCommand(wiring, { action: command });
  });
}

/**
 * Save writes the current file; Save As chooses a fresh target.
 * @param {HTMLElement | null | undefined} button
 * @param {FileMenuWiring} wiring
 * @param {string} legendKey
 * @param {"save" | "save_as"} command
 */
function wireSave(button, wiring, legendKey, command) {
  button?.addEventListener("click", async () => {
    if (!wiring.session.snapshot.legend[legendKey]) return;
    await runFileCommand(wiring, { action: command });
  });
}

/**
 * Auto Save toggles through core, then the menu re-syncs its check mark.
 * @param {HTMLElement | null | undefined} button
 * @param {FileMenuWiring} wiring
 */
function wireAutoSave(button, wiring) {
  button?.addEventListener("click", async () => {
    await stepRunner.runCommand(wiring.game, settings.toggleConfigAction(wiring.session.snapshot.config, settings.AUTO_SAVE_FIELD), wiring.steps, () => {
      wiring.menuBar.sync();
      wiring.onViewRefresh?.();
    });
  });
}

/**
 * Export runs through core, which names the file.
 * @param {HTMLElement | null | undefined} button
 * @param {FileMenuWiring} wiring
 */
function wireExport(button, wiring) {
  button?.addEventListener("click", async () => {
    if (!wiring.session.snapshot.legend[menuBarMod.LEGEND_WIRE_EXPORT]) return;
    await stepRunner.runCommand(wiring.game, { action: EXPORT_COMMAND }, wiring.steps);
  });
}

/**
 * Game Info runs through core, which words the facts; the current-file label presses the same row.
 * @param {HTMLElement | null | undefined} button
 * @param {HTMLElement | null | undefined} label the menu bar's current-file button
 * @param {FileMenuWiring} wiring
 */
function wireGameInfo(button, label, wiring) {
  button?.addEventListener("click", async () => {
    if (!wiring.session.snapshot.legend[menuBarMod.LEGEND_WIRE_GAME_INFO]) return;
    wiring.menuBar.closeAll?.();
    await runFileCommand(wiring, { action: GAME_INFO_COMMAND });
  });
  label?.addEventListener("click", () => button?.click());
}

/**
 * The pause icon beside the stopwatch time asks core to pause; core answers with its Game Paused dialog.
 * @param {HTMLButtonElement | null | undefined} pause
 * @param {FileMenuWiring} wiring
 */
function wirePause(pause, wiring) {
  pause?.addEventListener("click", () => runFileCommand(wiring, { action: STOPWATCH_COMMAND, state: PAUSE_STATE }));
}

/**
 * Wire every File item present in `controls`.
 * @param {FileMenuControls} controls
 * @param {GameApi} game
 * @param {HTMLElement} boardEl
 * @param {HTMLElement} statusEl
 * @param {WebSession} session
 * @param {MenuBar} menuBar
 * @param {{ steps: FlowHandlers, difficultyDialog: DifficultyDialog, createElement?: (tag: string) => HTMLElement, onViewRefresh?: () => void }} options
 */
export function wireFileMenu(
  controls,
  game,
  boardEl,
  statusEl,
  session,
  menuBar,
  { steps, difficultyDialog, createElement, onViewRefresh },
) {
  /** @type {FileMenuWiring} */
  const wiring = { game, boardEl, statusEl, session, menuBar, createElement, onViewRefresh, steps };

  wireNew(controls.new, wiring, difficultyDialog);
  wireLoad(controls.open, wiring, menuBarMod.LEGEND_WIRE_OPEN, OPEN_COMMAND);
  wireLoad(controls.import, wiring, menuBarMod.LEGEND_WIRE_IMPORT, IMPORT_COMMAND);
  wireSave(controls.save, wiring, menuBarMod.LEGEND_WIRE_SAVE, SAVE_COMMAND);
  wireSave(controls.saveAs, wiring, menuBarMod.LEGEND_WIRE_SAVE_AS, SAVE_AS_COMMAND);
  wireAutoSave(controls.autoSave, wiring);
  wireExport(controls.export, wiring);
  wireGameInfo(controls.gameInfo, controls.currentFile, wiring);
  wirePause(controls.stopwatchPause, wiring);
}
