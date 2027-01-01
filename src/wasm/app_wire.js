// app_wire.js — DOM wiring for the web shell once startup/session are ready.

import * as webFileMenu from "./menus/web_file_menu.js";
import * as androidSteps from "./flows/android_steps.js";
import * as promptDialogMod from "./dialogs/prompt_dialog.js";
import * as webSteps from "./flows/web_steps.js";
import * as sessionMod from "./flows/session.js";
import * as statusBarMod from "./status_bar.js";
import * as secondTick from "./second_tick.js";
import * as stopwatchLabel from "./stopwatch_label.js";
import * as board from "./board.js";
import * as playPad from "./play_pad.js";
import * as faces from "./faces.js";
import * as menu from "./menus/menu.js";
import * as menuBarMod from "./menus/menu_bar.js";
import * as theme from "./menus/theme.js";
import * as fileMenu from "./menus/file_menu.js";
import * as pencil from "./menus/pencil.js";
import * as help from "./menus/help.js";
import * as helpViewer from "./menus/help_viewer.js";
import * as settings from "./menus/settings.js";
import * as shortcuts from "./menus/shortcuts.js";
import * as backdrop from "./dialogs/backdrop.js";
import * as modalFocus from "./dialogs/modal_focus.js";
import * as stepRunner from "./flows/step_runner.js";
import * as stepTable from "./flows/step_table.js";
import * as stepsMod from "./flows/steps.js";

/** The meta command Android's Back sends; core asks to save when the game is unsaved. */
const SAVE_GUARD_COMMAND = "save_guard";
/** The command a file another app handed over runs, with the file's Uri as its path. */
const OPEN_COMMAND = "open";
/** The command text another app shared runs, answered with that text in place of the clipboard. */
const PASTE_COMMAND = "paste";

/**
 * @typedef {import("./types").GameApi} GameApi
 * @typedef {import("./types").WebSession} WebSession
 * @typedef {import("./types").GeneratingModal} GeneratingModal
 * @typedef {import("./types").GenWorker} GenWorker
 * @typedef {import("./types").PromptDialog} PromptDialog
 * @typedef {import("./types").FlowHandlers} FlowHandlers
 * @typedef {import("./types").StepsOptions} StepsOptions
 */

/**
 * The page element `id`; the page markup always has it, so a miss is a boot failure.
 * @param {Document} root
 * @param {string} id
 * @returns {HTMLElement}
 */
export function requireElement(root, id) {
  const el = root.getElementById(id);
  if (!el) throw new Error(`missing page element #${id}`);
  return el;
}

/**
 * A menu control the page markup always has; a miss is a boot failure.
 * @template {HTMLElement} T
 * @param {T | null | undefined} control
 * @param {string} name
 * @returns {T}
 */
function requireControl(control, name) {
  if (!control) throw new Error(`missing menu control ${name}`);
  return control;
}

/**
 * The platform's handler for every core step: Android's when the WebView has the file bridge, else the browser's.
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {StepsOptions} options
 * @returns {FlowHandlers}
 */
export function platformSteps(game, session, options) {
  const bridge = (options.win ?? globalThis).AndroidFileBridge;
  if (bridge) return stepTable.register(game, androidSteps.androidSteps(game, session, bridge, options), "android", stepRunner.VOCABULARY);
  return stepTable.register(game, webSteps.webSteps(game, session, options), "web", stepRunner.VOCABULARY);
}

/** @returns {import("./types").SettingsModal} */
function settingsModalFromDom(root = document) {
  return {
    el: requireElement(root, "settings-modal"),
    fieldsEl: requireElement(root, "settings-fields"),
    dismissEl: requireElement(root, "settings-modal-dismiss"),
  };
}

/**
 * File → New's dialog, one button per choice of the table's difficulty row, labelled by core.
 * @param {Document} root
 * @param {import("./types").ConfigTable} table
 */
function difficultyDialogFromDom(root, table) {
  return {
    el: requireElement(root, "new-difficulty-modal"),
    buttons: fileMenu.buildDifficultyButtons(requireElement(root, "new-difficulty-buttons"), table, (tag) => root.createElement(tag)),
    cancelBtn: requireElement(root, "new-difficulty-cancel"),
  };
}

/**
 * @typedef {Object} WireSudokuAppOptions
 * @property {GameApi} game
 * @property {WebSession} session
 * @property {GeneratingModal} generatingModal
 * @property {GenWorker} genWorker
 * @property {Document} [root]
 * @property {typeof globalThis} [win]
 */

/**
 * @typedef {Object} WiredSudokuApp
 * @property {(step: { text: string | null }) => void} showGame Redraw board, menus, status and file label from the session.
 * @property {FlowHandlers} steps The platform's step handlers every flow runs with.
 * @property {() => void} startupFinished Boot calls it when the startup flow has ended; a file another app handed over opens only after.
 */

/**
 * Wire all DOM-facing web shell modules around one shared session object.
 * @param {WireSudokuAppOptions} options
 * @returns {WiredSudokuApp}
 */
export function wireSudokuApp({
  game,
  session,
  generatingModal,
  genWorker,
  root = document,
  win = globalThis,
}) {
  const statusBar = requireElement(root, "status-bar");
  const boardEl = requireElement(root, "board");
  const playPadEl = requireElement(root, "play-pad");
  const padControls = playPad.collectPlayPadControls(playPadEl);
  playPad.dressPlayPad(padControls, session.commandTable, session.configTable);
  const menuControls = menuBarMod.collectMenuBarControls(root);
  // Android keeps its flat Open and Save As: they bind the file through the bridge.
  if (!win.AndroidFileBridge) webFileMenu.groupFileItems(menuControls, (tag) => root.createElement(tag));

  const promptDialog = createPromptDialog(root, game);

  const aboutModal = {
    el: requireElement(root, "about-modal"),
    titleEl: requireElement(root, "about-modal-title"),
    summaryEl: requireElement(root, "about-summary"),
    copyrightEl: requireElement(root, "about-copyright"),
  };
  help.wireAboutModal(aboutModal.el, requireElement(root, "about-modal-dismiss"));
  const settingsModal = settingsModalFromDom(root);

  board.setStatus(statusBar, "");
  statusBarMod.wireStatusOverflow(statusBar, win);

  // Hint is off while the page hides the status bar (a hint's reason shows there); core's legend otherwise.
  const legendOf = (/** @type {Record<string, boolean>} */ legend) =>
    theme.legendForLayout(legend, /** @type {Window & typeof globalThis} */ (win));
  const menuBar = menuBarMod.wireMenuBar(menuControls, session, root, win, legendOf);
  /** @type {import("./types").BoardSelection | undefined} */
  let selection;
  const syncPad = () => {
    const sel = selection?.getSelection();
    const cell = sel ? session.snapshot?.cells?.[board.cellIndex(sel.row, sel.col)] ?? null : null;
    const snap = session.snapshot;
    playPad.syncPlayPad(padControls, legendOf(session.snapshot.legend), snap?.config, cell, snap?.is_pencil === true, snap?.complete_digits);
  };
  /** Menu bar and pad show the same legend and config, so they always redraw together. */
  const syncControls = () => {
    menuBar.sync();
    syncPad();
  };
  syncPad();
  // Rotating the phone or switching Minimum Layout changes whether the status bar shows, which moves Hint.
  win.addEventListener?.("resize", syncControls);
  if (root.documentElement && typeof win.MutationObserver === "function") {
    new win.MutationObserver(syncControls).observe(root.documentElement, {
      attributes: true,
      attributeFilter: ["data-minimum-layout"],
    });
  }

  // Menu → Help and F1 send core the Help command; core's `show_help` step opens this viewer, listing first
  // the entry core names for what the player last used.
  const viewer = helpViewer.wireHelpViewer({
    game,
    view: helpViewerFromDom(root),
    panel: requireElement(root, "menu-help-panel"),
    before: menuControls.about,
    closeMenus: () => menuBar.closeAll?.(),
    doc: root,
    rootLabel: faces.commandFace(session.commandTable, "help")?.label,
    onRoot: () => helpViewer.runHelp(game, steps),
  });
  const steps = platformSteps(game, session, {
    win,
    statusEl: statusBar,
    promptDialog,
    generatingModal,
    genWorker,
    showHelp: viewer.open,
  });

  const themeMenu = theme.wireThemeMenu(menuControls, game, session, {
    root,
    onChange: syncControls,
    steps,
  });

  /** @type {ReturnType<typeof menu.wireEditMenu> | undefined} */
  let editMenu;
  selection = board.wireSelection(boardEl, {
    game,
    session,
    steps,
    onSelect: () => {
      syncPad();
      editMenu?.sync();
    },
  });
  syncPad();

  const pencilSwitches = pencil.wirePencilSwitches(game, session, boardEl, { onChange: syncControls, steps });
  const difficultyDialog = difficultyDialogFromDom(root, session.configTable);

  /** Every View item and the pad show the session's Config, so a Config change from any place redraws them together. */
  const syncViews = () => {
    themeMenu.sync();
    syncPad();
    editMenu?.sync();
  };

  fileMenu.wireFileMenu(menuControls, game, boardEl, statusBar, session, menuBar, {
    difficultyDialog,
    onViewRefresh: syncViews,
    steps,
  });

  editMenu = menu.wireEditMenu(
    requireControl(menuControls.undo, "undo"),
    requireControl(menuControls.redo, "redo"),
    game,
    boardEl,
    selection,
    session,
    (tag) => root.createElement(tag),
    root,
    {
      syncLegend: syncControls,
      copyBtn: menuControls.copy ?? undefined,
      pasteBtn: menuControls.paste ?? undefined,
      closeMenus: () => menuBar.closeAll?.(),
      steps,
    },
  );
  playPad.wirePlayPad(padControls, {
    // The pad names its edits by the same strings the Edit menu's `EditAction` lists.
    runEdit: /** @type {(action: string) => unknown} */ (editMenu.run),
    togglePencilMode: pencilSwitches.togglePencilMode,
    toggleAutoPencil: pencilSwitches.toggleAutoPencil,
  });

  board.wirePlayLoop(boardEl, game, selection, session, {
    onLegendChange: syncControls,
    playPadEl,
    steps,
  });
  help.wireHelpAbout(menuControls.about, game, aboutModal);
  settings.wireSettingsMenu(menuControls.settings, game, session, settingsModal, {
    closeMenus: () => menuBar.closeAll?.(),
    onChange: syncViews,
    steps,
  });

  settings.wireSettingsGear(root.querySelector("#settings-gear"), menuControls.settings);

  /** Redraw board, menus, status and file label after a flow shows the game. */
  const showGame = (/** @type {{ text: string | null, status_life?: string }} */ step) => {
    board.renderBoard(boardEl, session.snapshot);
    syncControls();
    editMenu.sync();
    themeMenu.sync();
    statusBarMod.showStepStatus(statusBar, step);
    sessionMod.showCurrentFileLabel(session.snapshot.file_label, root);
  };

  /** Settles when boot's startup flow has ended: a restore or a new game must not land over an incoming file. */
  let startupFinished = () => {};
  const startupDone = new Promise((resolve) => {
    startupFinished = () => resolve(undefined);
  });

  // Android's Back at the main screen runs core's save_guard through the same step handlers as any command.
  if (win.AndroidFileBridge) {
    win.__sudokuSaveGuard = () => stepRunner.runCommand(game, { action: SAVE_GUARD_COMMAND }, steps);
    // A file another app handed over opens through the same `open` command as File → Open; the bridge holds
    // it from a launch that came before this page booted, and the activity calls the hook when one arrives later.
    // The activity idles the page's one-second beat while the whole app is off screen, and wakes it on return.
    // The stopwatch pauses with the tick and plays on return; core leaves a pause the Time dialog holds.
    win.__sudokuIdle = () => {
      secondTick.onSecond.idle();
      void stepRunner.runCommand(game, { action: "stopwatch", state: "pause" }, steps, showGame);
    };
    win.__sudokuWake = () => {
      secondTick.onSecond.wake();
      void stepRunner.runCommand(game, { action: "stopwatch", state: "play" }, steps, showGame);
    };
    win.__sudokuIncoming = async () => {
      await startupDone;
      // Text another app shared goes through Paste, answered with the shared text instead of the clipboard.
      const sharedText = win.AndroidFileBridge?.takeIncomingText();
      if (sharedText) {
        const sharedSteps = { ...steps, pastePuzzle: () => stepsMod.textRead(sharedText) };
        await stepRunner.runCommand(game, { action: PASTE_COMMAND }, sharedSteps, showGame);
        return;
      }
      const incoming = win.AndroidFileBridge?.takeIncomingFile();
      if (incoming) await stepRunner.runCommand(game, { action: OPEN_COMMAND, path: incoming }, steps, showGame);
    };
  }

  // Core owns the stopwatch; the page only asks for its text every second.
  stopwatchLabel.startTick(game, root);
  shortcuts.wireShortcuts(root, win.navigator);
  backdrop.wireBackdrop(root, () => void board.navigateEnd(game, { boardEl, steps }));
  modalFocus.wireModalFocus(root);

  if (win.matchMedia?.("(pointer: fine)")?.matches === true) {
    board.getPlayGrid(boardEl)?.focus();
  }

  return { steps, startupFinished, showGame };
}

/**
 * Wire the shared prompt dialog; a live dialog's text is read from core.
 * @param {Document} root
 * @param {GameApi} game
 * @returns {PromptDialog}
 */
function createPromptDialog(root, game) {
  return promptDialogMod.wirePromptDialog({
    el: requireElement(root, "prompt-dialog"),
    badgeEl: requireElement(root, "prompt-dialog-badge"),
    titleEl: requireElement(root, "prompt-dialog-title"),
    textEl: requireElement(root, "prompt-dialog-text"),
    buttonsEl: requireElement(root, "prompt-dialog-buttons"),
    doc: root,
    readText: () => game.getDialogText(),
  });
}

/**
 * The Help viewer's elements, found by id.
 * @param {Document} root
 * @returns {import("./types").HelpViewer}
 */
function helpViewerFromDom(root) {
  return {
    el: requireElement(root, "help-viewer"),
    titleEl: requireElement(root, "help-viewer-title"),
    tocEl: requireElement(root, "help-viewer-toc"),
    bodyEl: requireElement(root, "help-viewer-body"),
    contentsBtn: /** @type {HTMLButtonElement} */ (requireElement(root, "help-viewer-contents")),
    closeBtn: /** @type {HTMLButtonElement} */ (requireElement(root, "help-viewer-close")),
  };
}

/**
 * The identity this page registers with core: Android's when the WebView has the file bridge, else the browser's.
 * @param {typeof globalThis} [win]
 * @returns {import("./types").FrontEndName}
 */
export function frontEndName(win = globalThis) {
  return win.AndroidFileBridge ? "android" : "web";
}
