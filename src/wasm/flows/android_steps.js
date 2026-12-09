// android_steps.js — the Android WebView's handler for every core step: saved games and puzzle files
// go through the Java file bridge, which holds the bound file; the host keeps the restore copy.

import * as saveTarget from "../save_target.js";
import * as steps from "./steps.js";

const { FOLDER } = saveTarget;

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
    const hosted = typeof out.uri === "string" && out.uri.length > 0 ? { uri: out.uri } : {};
    return { ok: true, ...named, ...hosted };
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
  const ctx = steps.stepContext(game, session, options);
  /**
   * Write the saved game through `call` and keep the restore copy.
   * @param {(base64: string) => AndroidBridgeResult | Promise<AndroidBridgeResult>} call
   * @param {string} name
   */
  const writeThroughBridge = (call, name) => {
    let isDefault = false;
    const writeUserFile = async (/** @type {Uint8Array} */ bytes) => {
      const out = await call(bytesToBase64(bytes));
      isDefault = out?.ok === true && out.is_default === true;
      return bridgeWrote(out, name);
    };
    return steps.writeGame(ctx, writeUserFile, name, { folder: FOLDER.DATA_DIR, isDefault: () => isDefault });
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
    const target = saveTarget.init(out.name, out.is_default === true, out.uri ?? null);
    return { ok: true, bytes: base64ToBytes(out.base64), name: out.name, target };
  };

  const shared = steps.sharedSteps(ctx);

  return {
    ...shared,
    /**
     * Restore from the file the bridge holds as current; the host's copy is read only when the bridge has none.
     * @param {string} path
     * @returns {Promise<PickResult>}
     */
    restore: async (path) => {
      const out = await bridge.readCurrentFile?.(game.getCurrentTarget());
      if (out?.ok === true && typeof out.base64 === "string") return { ok: true, bytes: base64ToBytes(out.base64) };
      return shared.restore(path);
    },
    /** @param {GameWrite} write */
    save: (write) => {
      const name = write.target.locator;
      if (!write.replace && bridge.targetFileExists(write.target)) return steps.EXISTS;
      return writeThroughBridge((b64) => bridge.save(b64, name, write.target), name);
    },
    /** @param {GameWrite} write */
    saveAs: (write) => {
      const name = write.target.locator;
      return writeThroughBridge((b64) => bridge.saveAs(b64, name, game.getCurrentTarget()), name);
    },
    /**
     * The file the target names, else the default visible file; either may be one this install may not write (`taken`).
     * @param {GameWrite} write
     */
    autosave: (write) => {
      const name = write.target.locator;
      const exists = bridge.targetFileExists(write.target) || bridge.defaultFileExists(name);
      if (!write.replace && exists) return steps.EXISTS;
      return writeThroughBridge((b64) => bridge.autosave(b64, name, write.target), name);
    },
    reclaimFile: () => {
      const name = game.getCoreText().DEFAULT_SAVE_FILE;
      return writeThroughBridge((b64) => bridge.reclaimFile(b64), name);
    },
    /** @param {string} name */
    exportPuzzle: async (name) => {
      const exported = game.toPuzzle();
      if (!exported.ok) return exported;
      return bridgeWrote(await bridge.exportPuzzle(bytesToBase64(exported.bytes), name), name);
    },
    open: () => readThroughBridge(() => bridge.open(game.getCurrentTarget())),
    importPuzzle: () => readThroughBridge(() => bridge.importPuzzle()),
  };
}
