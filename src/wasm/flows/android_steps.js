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
 * @param {string} name the name asked for, reported for a taken file the bridge names none for
 * @returns {WriteResult}
 */
function bridgeWrote(out, name) {
  if (out?.ok === true) {
    const named = typeof out.name === "string" && out.name.length > 0 ? { name: out.name } : {};
    const bound = out.target ? { target: out.target } : {};
    return { ok: true, ...named, ...bound };
  }
  if (out?.reason === BRIDGE_TAKEN) return { ok: false, taken: { name: out.name ?? name } };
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
  /**
   * The shared Export's write primitive: the bridge writes the file, not the browser picker.
   * @param {Uint8Array} bytes
   * @param {string} name
   * @returns {ReturnType<typeof import("../files.js").persistPuzzleText>}
   */
  const exportThroughBridge = async (bytes, name) => {
    const wrote = bridgeWrote(await bridge.exportPuzzle(bytesToBase64(bytes), name), name);
    if (wrote.ok === true) return { ok: true, filename: wrote.name ?? name };
    return { ok: false, cancelled: wrote.cancelled, error: wrote.error };
  };
  /**
   * The shared Restore's first source: the file the bridge holds as current; null when it has none to read.
   * @returns {Promise<PickResult | null>}
   */
  const readCurrentThroughBridge = async () => {
    const out = await bridge.readCurrentFile?.(game.getCurrentTarget());
    if (out?.ok === true && typeof out.base64 === "string") return { ok: true, bytes: base64ToBytes(out.base64) };
    return null;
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
      const wrote = kind === "autosave" ? bridge.autosave(base64, name, write.target) : bridge.save(base64, name, write.target);
      return bridgeWrote(await wrote, name);
    },
    saveAs: (write) => {
      const name = write.target.locator;
      return writeThroughBridge((b64) => bridge.saveAs(b64, name, game.getCurrentTarget()), name);
    },
    reclaim: () => {
      const name = game.getCoreText().DEFAULT_SAVE_FILE;
      return writeThroughBridge((b64) => bridge.reclaimFile(b64), name);
    },
  };
  const ctx = steps.stepContext(game, session, {
    ...options,
    store,
    readFile: (kind) => readThroughBridge(() => (kind === "import" ? bridge.importPuzzle() : bridge.open(game.getCurrentTarget()))),
    exportText: exportThroughBridge,
    readCurrent: readCurrentThroughBridge,
  });
  /**
   * Write the saved game through `call` and keep the restore copy.
   * @param {(base64: string) => AndroidBridgeResult | Promise<AndroidBridgeResult>} call
   * @param {string} name
   */
  const writeThroughBridge = (call, name) => {
    const writeUserFile = async (/** @type {Uint8Array} */ bytes) => bridgeWrote(await call(bytesToBase64(bytes)), name);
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
    return { ok: true, bytes: base64ToBytes(out.base64), name: out.name, target: out.target };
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
