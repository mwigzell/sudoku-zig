// steps.js — the step handlers web and Android share, and the helpers their own sets build on.

import * as clipboardMod from "../clipboard.js";
import * as generate from "../gen/generate.js";
import * as handednessMod from "../menus/handedness.js";
import * as hostApi from "../host_api.js";
import * as saveHandle from "../save_handle.js";
import * as sessionMod from "./session.js";
import * as statusBar from "../status_bar.js";
import * as stopwatchLabel from "../stopwatch_label.js";
import * as themeMod from "../menus/theme.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").WebSession} WebSession */
/** @typedef {import("../types").StepsOptions} StepsOptions */
/** @typedef {import("../types").StepContext} StepContext */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").WriteResult} WriteResult */

/** What a fixed-file write answers, without writing, when the file is there and replacing is not allowed. */
export const EXISTS = Object.freeze({ ok: false, exists: true });

/**
 * The game, session and the page-neutral values every handler works with. The file hooks (`store`,
 * `readFile`, `exportText`, `readCurrent`) have no default: each platform supplies its own.
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {StepsOptions} [options]
 * @returns {StepContext}
 */
export function stepContext(game, session, options = {}) {
  const win = options.win ?? globalThis;
  const doc = options.doc ?? win.document;
  return {
    game,
    session,
    win,
    doc,
    fetchFn: options.fetchFn ?? ((url, init) => globalThis.fetch(url, init)),
    statusEl: options.statusEl ?? null,
    promptDialog: options.promptDialog ?? null,
    generatingModal: options.generatingModal,
    genWorker: options.genWorker,
    clipboard: options.clipboard ?? win.navigator?.clipboard,
    exportText: options.exportText ?? missingExportText,
    readCurrent: options.readCurrent,
    // No browser default: the page's Help viewer is the hook, and a platform that forgets it fails loudly.
    showHelp: options.showHelp ?? missingShowHelp,
    // No browser default: a platform that forgets this hook fails loudly instead of running browser code.
    readFile: options.readFile ?? missingReadFile,
    store: options.store ?? missingStore,
  };
}

/** The `showHelp` hook of a platform that supplied none. */
function missingShowHelp() {
  throw new Error("no showHelp hook for this platform");
}

/** The `store` hook of a platform that supplied none: every use fails loudly. */
const missingStore = {
  /** @returns {import("../types").Folder} */
  get folder() {
    throw new Error("no store hook for this platform");
  },
  fileExists: () => Promise.reject(new Error("no store hook for this platform")),
  saveAs: () => Promise.reject(new Error("no store hook for this platform")),
};

/** The `exportText` hook of a platform that supplied none. */
function missingExportText() {
  return Promise.reject(new Error("no exportText hook for this platform"));
}

/** The `readFile` hook of a platform that supplied none. */
function missingReadFile() {
  return Promise.reject(new Error("no readFile hook for this platform"));
}

/**
 * Show the host's own refusal sentence in the status line, when it wrote one: the words are core's,
 * passed through the host, so the page adds none of its own.
 * @param {StepContext} ctx
 * @param {{ hostSaid?: string }} refused
 */
function showRefusal(ctx, refused) {
  if (refused.hostSaid && ctx.statusEl) statusBar.showStatusText(ctx.statusEl, refused.hostSaid);
}

/**
 * Fetch the saved game, let `writeUserFile` (when given) write the player's file, then tell the host
 * the file now current; the written file becomes the session's file. When the platform names the
 * file by a Uri the host is told the pointer only, since that file is the only copy; otherwise the host
 * writes the bytes, and without `writeUserFile` that host file is the player's file.
 * A pointer write the settings store refused answers core with the refusal kind it names, since the
 * bytes landed and core words that outcome; any other failure passes the host's words through.
 * @param {StepContext} ctx
 * @param {((bytes: Uint8Array) => Promise<WriteResult>) | null} writeUserFile
 * @param {string} name the file core named, kept when the platform names none
 * @param {{ folder: import("../types").Folder }} options
 *   `folder` is the Folder asked of the host; the result carries the one SaveHandle: the platform's own
 *   when its answer carries one, else web's bare-name handle
 * @returns {Promise<WriteResult>}
 */
export async function writeGame(ctx, writeUserFile, name, { folder }) {
  const serialized = ctx.game.toSaveFormat();
  if (!serialized.ok) return serialized;
  let written = name;
  /** @type {import("../types").SaveHandle | undefined} */
  let bridgeTarget;
  if (writeUserFile) {
    const saved = await writeUserFile(serialized.bytes);
    if (!saved?.ok) return saved ?? { ok: false };
    if (typeof saved.name === "string" && saved.name.length > 0) written = saved.name;
    bridgeTarget = saved.target;
  }
  const hosted = bridgeTarget
    ? await hostApi.persistCurrentFilePointer(ctx.fetchFn, bridgeTarget, folder)
    : await hostApi.persistCurrentFileBytes(serialized.bytes, ctx.fetchFn, written, { folder });
  if (hosted.ok === false) {
    // A refuse the host named is core's to word: the answer carries the kind and no text of the
    // page's own. Any other failure shows the host's words, and the reason still travels to core.
    if (hosted.reason) return { ok: false, writtenNotCurrent: hosted.reason, error: hosted.error };
    showRefusal(ctx, hosted);
    return { ok: false, error: hosted.error };
  }
  const target = bridgeTarget ?? saveHandle.init(written, hosted.is_default === true);
  return { ok: true, name: written, target };
}

/**
 * Text that came from somewhere other than a file (the clipboard, an app's share) as what a read step answers.
 * @param {string} text
 * @returns {import("../types").PickResult}
 */
export function textRead(text) {
  return { ok: true, bytes: new TextEncoder().encode(text), source: saveHandle.unlabelled() };
}

/**
 * Handlers that do the same on web and Android.
 * @param {StepContext} ctx
 * @returns {import("../types").FlowHandlers}
 */
export function sharedSteps(ctx) {
  const { game, session, doc, fetchFn, statusEl, promptDialog, generatingModal, genWorker, clipboard } = ctx;
  const { exportText, readCurrent, readFile, store } = ctx;
  /**
   * Save and autosave: ask the store whether the file exists, then write through it.
   * @param {import("../types").SaveKind} kind
   * @returns {(write: import("../types").GameWrite) => Promise<import("../types").WriteResult>}
   */
  const writeHandle = (kind) => async (write) => {
    if (!write.replace && (await store.fileExists(kind, write))) return EXISTS;
    const userFile = store.writeUserFile;
    const writeUserFile = userFile ? (/** @type {Uint8Array} */ bytes) => userFile(kind, bytes, write) : null;
    return writeGame(ctx, writeUserFile, write.target.locator, { folder: store.folder });
  };
  /**
   * Show a message step in the prompt dialog; with no dialog (a headless run) the dismiss answer stands.
   * @param {import("../types").PromptContent} step
   */
  const showPrompt = (step) => (promptDialog ? promptDialog.show(step) : step.dismiss ?? step.default);
  return {
    // The default file's name is core's constant, never the current file's name.
    resolveDefaultTarget: () => saveHandle.init(game.getCoreText().DEFAULT_SAVE_FILE, true),
    promptMessage: showPrompt,
    // Core words Game Info as an information message; the prompt dialog shows it and answers on OK or dismiss.
    showGameInfo: showPrompt,
    exportPuzzle: async (name) => {
      const exported = game.toPuzzle();
      if (!exported.ok) return exported;
      const saved = await exportText(exported.bytes, name);
      return saved.ok ? { ok: true, name: saved.filename } : saved;
    },
    save: writeHandle("save"),
    saveAs: store.saveAs,
    autosave: writeHandle("autosave"),
    // Open and Import read the player's file once; where the bytes come from is the platform's hook.
    open: (path) => readFile("open", path),
    importPuzzle: () => readFile("import"),
    copyPuzzle: () => clipboardMod.startCopyPuzzleOnClick(game, { clipboard, doc }),
    // Core opens Help; the page draws the viewer.
    showHelp: (step) => ctx.showHelp(step.focus),
    pastePuzzle: async () => {
      const read = await clipboardMod.readClipboardText({ clipboard });
      if (read.ok !== true) return read;
      return textRead(read.text);
    },
    // A platform that holds the current file itself (`readCurrent`) is read first; else the host's copy.
    restore: async (path) => (await readCurrent?.()) ?? hostApi.restore(path, fetchFn),
    showGame: (step) => {
      sessionMod.applySessionOutcomeStatus(session, statusEl, {
        snapshot: step.snapshot,
        msg: step.text ?? null,
        statusLife: step.status_life,
      });
      // Every Config change (and boot's first game) ends in show_game, so this is the one place the page-facing
      // values reach the page: the handedness attribute the landscape CSS keys on, and the theme with its system bars.
      // A host with no page (tests' fakes, a headless run) has no root element to mark.
      if (doc?.documentElement) {
        handednessMod.applyHandednessFromConfig(step.snapshot.config, doc);
        themeMod.applyThemeFromConfig(step.snapshot.config, doc);
      }
      sessionMod.showCurrentFileLabel(step.snapshot.file_label);
      stopwatchLabel.showStopwatch(step.snapshot.stopwatch);
    },
    generateGame: (difficulty) => {
      const modal = /** @type {import("../types").GeneratingModal} */ (generatingModal);
      return generate.generateWithModal(game, modal, { difficulty, genWorker });
    },
    // The Generating modal stayed open; core's step says which buttons to light, and the player's press answers
    // core with the answer index core named for that button.
    generatedReady: async (step) => {
      const modal = /** @type {import("../types").GeneratingModal} */ (generatingModal);
      modal.showOffer(step.enabled);
      const choice = await modal.waitForContinue();
      modal.close();
      return step[choice];
    },
    // A refused forget is reported to core, which words the status line; the page adds nothing.
    forgetLocator: (forget) => hostApi.forgetLocator(forget.delete, fetchFn),
    persistConfig: (config) => hostApi.persistConfig(config, fetchFn),
    showStatus: (text) => {
      if (statusEl) statusBar.showStatusText(statusEl, text);
    },
  };
}
