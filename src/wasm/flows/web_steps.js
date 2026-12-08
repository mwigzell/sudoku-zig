// web_steps.js — the browser's handler for every core step. The handle is the host's file: Save and
// autosave write it through the host; Import and Export of a saved game touch the player's file once.

import * as clientLog from "../client_log.js";
import * as files from "../files.js";
import * as hostApi from "../host_api.js";
import * as saveTarget from "../save_target.js";
import * as steps from "./steps.js";

const { FOLDER } = saveTarget;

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
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {StepsOptions} [options]
 * @returns {FlowHandlers}
 */
export function webSteps(game, session, options = {}) {
  const ctx = steps.stepContext(game, session, options);
  const shared = steps.sharedSteps(ctx);
  /**
   * Export ▸ Saved game: write the player's file once. The answer names the file and carries no
   * target, so core shows the name and keeps the current file.
   * @param {GameWrite} target
   * @returns {Promise<WriteResult>}
   */
  const saveAs = async (target) => {
    const serialized = ctx.game.toSaveFormat();
    if (!serialized.ok) return serialized;
    const saved = await files.persistBytes(serialized.bytes, target.name, { win: ctx.win, download: ctx.download });
    if (!saved.ok) return saved;
    clientLog.clientLog(LOG_SCOPE, "info", "saved_game_exported", { name: saved.filename, bytes: serialized.bytes.length });
    return { ok: true, name: saved.filename };
  };

  /**
   * Save and autosave: one write through the host to the handle's file; never a picker.
   * @param {GameWrite} target
   * @returns {Promise<WriteResult>}
   */
  const writeHandle = async (target) => {
    if (!target.replace && (await hostApi.hostCurrentFileExists(target.name, ctx.fetchFn))) return steps.EXISTS;
    return steps.writeGame(ctx, null, target.name, { folder: FOLDER.DEFAULT });
  };

  return {
    ...shared,
    save: writeHandle,
    saveAs,
    autosave: writeHandle,
    /** The closing page cannot wait for a picker: the host write only. */
    flush: (name) => steps.writeGame(ctx, null, name, { folder: FOLDER.DEFAULT, fetchFn: steps.keepaliveFetch(ctx.fetchFn) }),
    reclaimFile: () => ({ ok: false, error: NO_RECLAIM_REASON }),
    /** Import ▸ Saved game: read the player's file once; the handle stays the host's file. */
    open: async () => {
      const picked = await ctx.pick();
      if (!picked.ok) return picked;
      clientLog.clientLog(LOG_SCOPE, "info", "saved_game_imported", { name: picked.name ?? null, bytes: picked.bytes.length });
      return picked;
    },
    importPuzzle: () => ctx.pick({ types: files.puzzleTextPickerTypes, accept: files.PUZZLE_TEXT_ACCEPT }),
  };
}
