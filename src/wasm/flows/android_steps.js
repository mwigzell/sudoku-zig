// android_steps.js — the Android WebView's handler for every core step: saved games and puzzle files
// go through the Java file bridge, which holds the bound file; the host keeps the restore copy.

import * as clientLog from "../client_log.js";
import * as hostApi from "../host_api.js";
import * as saveHandle from "../save_handle.js";
import * as steps from "./steps.js";

const { FOLDER } = saveHandle;

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").WebSession} WebSession */
/** @typedef {import("../types").StepsOptions} StepsOptions */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").GameWrite} GameWrite */
/** @typedef {import("../types").WriteResult} WriteResult */
/** @typedef {import("../types").PickResult} PickResult */
/** @typedef {import("../types").AndroidFileBridge} AndroidFileBridge */
/** @typedef {import("../types").AndroidBridgeResult} AndroidBridgeResult */

const BRIDGE_CANCELLED = "cancelled";
/** Bridge reason: this install may not write the file. */
const BRIDGE_TAKEN = "taken";
/** The alert's "Choose file" button; "New name" is the one before it. */
const TAKEN_CHOOSE_FILE = 1;
/** The alert's title, for a file this install may not write (an earlier install made it, or its permission is gone). */
export const TAKEN_TITLE = "Can't save";
/** The alert's button that picks the refused file again. */
export const TAKEN_PICK_LABEL = "Choose file";
/** The alert's button that saves under a new name. */
export const TAKEN_NEW_NAME_LABEL = "New name";

/**
 * The alert's sentence. Only Android has a file another install owns, so Android words it, not core.
 * @param {string} name the file this install may not write
 */
export function takenText(name) {
  return `Can't save: Sudoku no longer has permission to save to ${name}. Choose the file again to keep saving there, or save it under a new name.`;
}

const INVALID_PAYLOAD_REASON = "invalid Android file payload";

/**
 * File bytes as the bridge's base64 text.
 * @param {Uint8Array} bytes
 */
function bytesToBase64(bytes) {
  const chars = [];
  for (const b of bytes) chars.push(String.fromCharCode(b));
  return btoa(chars.join(""));
}

/**
 * The bridge's base64 text as bytes.
 * @param {string} base64
 */
function base64ToBytes(base64) {
  const text = atob(base64);
  const out = new Uint8Array(text.length);
  for (let i = 0; i < text.length; i += 1) out[i] = text.charCodeAt(i);
  return out;
}

/**
 * A bridge save result as a write result.
 * @param {AndroidBridgeResult} out
 * @returns {WriteResult}
 */
function bridgeWrote(out) {
  if (out?.ok === true) {
    const named = typeof out.name === "string" && out.name.length > 0 ? { name: out.name } : {};
    const bound = out.target ? { target: out.target } : {};
    return { ok: true, ...named, ...bound };
  }
  if (out?.cancelled === true || out?.reason === BRIDGE_CANCELLED) return { ok: false, cancelled: true };
  return { ok: false, error: out?.error };
}

/**
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {AndroidFileBridge} bridge
 * @param {StepsOptions} [options]
 * @returns {FlowHandlers}
 */
export function androidSteps(game, session, bridge, options = {}) {
  /** The technical reason logged when the system clipboard holds no text. */
  const NO_CLIPBOARD_TEXT_REASON = "the clipboard holds no text";
  /**
   * The shared Export's write primitive: the bridge writes the file, not the browser picker.
   * @param {Uint8Array} bytes
   * @param {string} name
   * @returns {ReturnType<typeof import("../files.js").persistPuzzleText>}
   */
  const exportThroughBridge = async (bytes, name) => {
    const wrote = bridgeWrote(await bridge.exportPuzzle(bytesToBase64(bytes), name));
    if (wrote.ok === true) return { ok: true, filename: wrote.name ?? name };
    return { ok: false, cancelled: wrote.cancelled, error: wrote.error };
  };
  /**
   * The shared Restore's first source: the file the bridge holds as current; null when it has none to read.
   * @returns {Promise<PickResult | null>}
   */
  const readCurrentThroughBridge = async () => {
    const out = await bridge.readCurrentFile?.(game.getCurrentTarget());
    if (out?.ok === true && typeof out.base64 === "string") {
      return { ok: true, bytes: base64ToBytes(out.base64), source: saveHandle.unlabelled() };
    }
    return null;
  };
  /**
   * This install may not write the file: ask whether to choose it again or give a new name,
   * and ask again each time a picker closes, since until a file is written there is nowhere to save.
   * @param {string} base64 the saved game
   * @param {string} takenName the file the bridge refused, suggested again as the new name
   * @returns {Promise<AndroidBridgeResult>} the write a picker made, or the failure core reports
   */
  const chooseWritableFile = async (base64, takenName) => {
    /** @type {import("../types").PromptStep} */
    const ask = {
      step: "prompt_message",
      type: "error",
      title: TAKEN_TITLE,
      text: takenText(takenName),
      buttons: [TAKEN_NEW_NAME_LABEL, TAKEN_PICK_LABEL],
      default: TAKEN_CHOOSE_FILE,
      dismiss: null,
    };
    for (;;) {
      clientLog.clientLog("file", "warn", "write_taken", { name: takenName });
      const pressed = await (ctx.promptDialog ? ctx.promptDialog.show(ask) : ask.default);
      const out = pressed === TAKEN_CHOOSE_FILE ? await bridge.reclaimFile(base64) : await bridge.saveAs(base64, takenName, game.getCurrentTarget());
      const closed = out?.ok === false && (out.cancelled === true || out.reason === BRIDGE_CANCELLED);
      if (!closed) return out;
    }
  };
  /**
   * The bridge call that reads the player's file: the file another app handed over when core names it,
   * else the picker for Import or Open.
   * @param {import("../types").ReadFileKind} kind
   * @param {string | null | undefined} path
   */
  const pickOrReadIncoming = (kind, path) => {
    if (kind === "import") return bridge.importPuzzle();
    return path ? bridge.openIncoming(path) : bridge.open(game.getCurrentTarget());
  };
  /** @type {import("../types").SaveStore} */
  const store = {
    folder: FOLDER.DATA_DIR,
    // The file the target names, else (autosave only) the default visible file; either may be one this install may not write.
    fileExists: (kind, write) =>
      bridge.targetFileExists(write.target) || (kind === "autosave" && bridge.defaultFileExists(write.target.locator)),
    writeUserFile: async (kind, bytes, write) => {
      const name = write.target.locator;
      const base64 = bytesToBase64(bytes);
      const wrote = await (kind === "autosave" ? bridge.autosave(base64, name, write.target) : bridge.save(base64, name, write.target));
      if (wrote?.ok !== false || wrote.reason !== BRIDGE_TAKEN) return bridgeWrote(wrote);
      return bridgeWrote(await chooseWritableFile(base64, wrote.name ?? name));
    },
    saveAs: (write) => {
      const name = write.target.locator;
      return writeThroughBridge((b64) => bridge.saveAs(b64, name, game.getCurrentTarget()), name);
    },
  };
  const browserClipboard = options.clipboard ?? globalThis.navigator?.clipboard;
  /**
   * Reads go through the bridge because the WebView refuses the page's own clipboard read; writes stay the
   * browser's.
   * @type {import("../types").ClipboardLike}
   */
  const clipboard = {
    readText: async () => {
      // The bridge answers "" when the clipboard holds no text: that is a failed read, and core words it.
      const text = bridge.readClipboard();
      if (text === "") throw new Error(NO_CLIPBOARD_TEXT_REASON);
      return text;
    },
    writeText: (text) => browserClipboard.writeText(text),
  };
  const ctx = steps.stepContext(game, session, {
    ...options,
    clipboard,
    store,
    readFile: async (kind, path) => {
      const read = await readThroughBridge(() => pickOrReadIncoming(kind, path));
      // A file another app handed over has no file this install may write; it takes the file's name, and the
      // first change writes a file of that name beside the app's own.
      if (!path || read.ok !== true || read.source.kind !== "named") return read;
      const target = saveHandle.init(read.source.name, false);
      return { ...read, source: saveHandle.adopted(target) };
    },
    exportText: exportThroughBridge,
    readCurrent: readCurrentThroughBridge,
  });
  /**
   * Write the saved game through `call` and keep the restore copy.
   * @param {(base64: string) => AndroidBridgeResult | Promise<AndroidBridgeResult>} call
   * @param {string} name
   */
  const writeThroughBridge = (call, name) => {
    const writeUserFile = async (/** @type {Uint8Array} */ bytes) => bridgeWrote(await call(bytesToBase64(bytes)));
    return steps.writeGame(ctx, writeUserFile, name, { folder: FOLDER.DATA_DIR });
  };
  /**
   * Read the file the bridge's picker returns.
   * @param {() => AndroidBridgeResult | Promise<AndroidBridgeResult>} pick
   * @returns {Promise<PickResult>}
   */
  const readThroughBridge = async (pick) => {
    const out = await pick();
    if (out?.ok !== true) {
      if (out?.cancelled === true || out?.reason === BRIDGE_CANCELLED) return { ok: false, cancelled: true };
      return { ok: false, error: out?.error };
    }
    if (typeof out.base64 !== "string" || typeof out.name !== "string") return { ok: false, error: INVALID_PAYLOAD_REASON };
    const source = out.target ? saveHandle.adopted(out.target) : saveHandle.named(out.name);
    return { ok: true, bytes: base64ToBytes(out.base64), source };
  };

  /**
   * Remember the loaded game's file for the next launch, as the terminal does on a loaded `show_game`: an Open
   * writes nothing, so no write has recorded the bound file in the host's settings.
   * @param {import("../types").FlowStep} step
   */
  const rememberLoadedFile = async (step) => {
    if (step.step !== "show_game" || step.loaded !== true) return;
    const target = game.getCurrentTarget();
    if (!target) return;
    const hosted = await hostApi.persistCurrentFilePointer(ctx.fetchFn, target, FOLDER.DATA_DIR);
    if (hosted.ok === false) {
      clientLog.clientLog("file", "warn", "loaded_file_not_remembered", { name: target.locator, error: hosted.error });
    }
  };

  const shared = steps.sharedSteps(ctx);
  return {
    ...shared,
    showGame: async (step) => {
      await shared.showGame(step);
      await rememberLoadedFile(step);
    },
  };
}
