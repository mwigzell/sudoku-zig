// web_steps.js — the browser's handler for every core step. The handle is the host's file: Save and
// autosave write it through the host; Import and Export of a saved game touch the player's file once.

import * as clientLog from "../client_log.js";
import * as files from "../files.js";
import * as hostApi from "../host_api.js";
import * as saveHandle from "../save_handle.js";
import * as steps from "./steps.js";

const { FOLDER } = saveHandle;

/** Scope of the lines this handler logs for the player's own file (the host logs its own writes). */
const LOG_SCOPE = "file";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").WebSession} WebSession */
/** @typedef {import("../types").StepsOptions} StepsOptions */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").GameWrite} GameWrite */
/** @typedef {import("../types").WriteResult} WriteResult */

/** Logged if core asks the browser to reclaim a file: only Android's autosave answers `taken`. */
const NO_RECLAIM_REASON = "reclaim_file: browser writes never answer taken";

/**
 * The browser's save store: the host's current file is the file, so there is no user-file write, and
 * the check asks the host.
 * @param {typeof fetch} fetchFn
 * @returns {import("../types").SaveStore}
 */
function browserStore(fetchFn) {
  return {
    folder: FOLDER.DEFAULT,
    fileExists: (_kind, write) => hostApi.hostCurrentFileExists(write.target.locator, fetchFn),
  };
}

/**
 * The browser's `readFile` hook: pick a file once; a browser holds no path, so nothing is bound to it.
 * @param {import("../types").StepContext["pick"]} pick
 * @returns {NonNullable<StepsOptions["readFile"]>}
 */
function readBrowserFile(pick) {
  return async (kind) => {
    if (kind === "import") return pick({ types: files.puzzleTextPickerTypes, accept: files.PUZZLE_TEXT_ACCEPT });
    const picked = await pick();
    if (!picked.ok) return picked;
    clientLog.clientLog(LOG_SCOPE, "info", "saved_game_imported", { name: picked.name ?? null, bytes: picked.bytes.length });
    return picked;
  };
}

/**
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {StepsOptions} [options]
 * @returns {FlowHandlers}
 */
export function webSteps(game, session, options = {}) {
  const base = steps.stepContext(game, session, options);
  const store = options.store ?? browserStore(base.fetchFn);
  const ctx = { ...base, store, readFile: options.readFile ?? readBrowserFile(base.pick) };
  const shared = steps.sharedSteps(ctx);
  /**
   * Save As: write the player's file once. The answer names the file; a browser holds no path, so
   * nothing is bound to it.
   * @param {GameWrite} write
   * @returns {Promise<WriteResult>}
   */
  const saveAs = async (write) => {
    const serialized = ctx.game.toSaveFormat();
    if (!serialized.ok) return serialized;
    const saved = await files.persistBytes(serialized.bytes, write.target.locator, { win: ctx.win, download: ctx.download });
    if (!saved.ok) return saved;
    clientLog.clientLog(LOG_SCOPE, "info", "saved_game_exported", { name: saved.filename, bytes: serialized.bytes.length });
    return { ok: true, name: saved.filename };
  };

  return {
    ...shared,
    saveAs,
    reclaimFile: () => ({ ok: false, error: NO_RECLAIM_REASON }),
  };
}
