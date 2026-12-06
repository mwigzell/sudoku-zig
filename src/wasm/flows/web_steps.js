// web_steps.js — the browser's handler for every core step: the bound file handle or a picker
// writes the player's file, and the host keeps the restore copy (or is the file, for autosave).

import * as files from "../files.js";
import * as hostApi from "../host_api.js";
import * as saveTarget from "../save_target.js";
import * as steps from "./steps.js";

const { FOLDER } = saveTarget;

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
  /** The file `open` picked; its handle is bound once core shows that game loaded. */
  /** @type {{ name?: string, handle: FileSystemFileHandle | null } | null} */
  let opened = null;

  /**
   * Write the bound file; a handle that fails is dropped so the next save picks again.
   * @param {Uint8Array} bytes
   * @returns {Promise<WriteResult>}
   */
  const writeBound = async (bytes) => {
    const handle = /** @type {FileSystemFileHandle} */ (session.fileHandle);
    try {
      await files.writeHandle(handle, bytes);
      return { ok: true, name: handle.name };
    } catch (err) {
      session.fileHandle = null;
      return { ok: false, error: /** @type {Error | undefined} */ (err)?.message ?? String(err) };
    }
  };
  /**
   * Write a file the player picks, suggesting `name`; a picked handle becomes the bound file.
   * @param {Uint8Array} bytes
   * @param {string} name
   * @returns {Promise<WriteResult>}
   */
  const writePicked = async (bytes, name) => {
    const saved = await files.persistBytes(bytes, session, name, { win: ctx.win, download: ctx.download });
    if (!saved.ok) return saved;
    if (saved.handle) session.fileHandle = saved.handle;
    return { ok: true, name: saved.filename };
  };
  /**
   * The kind of the bound file; null when nothing is bound. The browser never reveals a picked
   * file's folder, so the name alone decides: the default name is `default`, any other is `other`.
   */
  const bound = () => {
    if (!session.fileHandle) return null;
    return session.fileHandle.name === session.default_save_filename ? FOLDER.DEFAULT : FOLDER.OTHER;
  };
  /** @param {GameWrite} target */
  const saveAs = (target) =>
    steps.writeGame(ctx, (bytes) => writePicked(bytes, target.name), target.name, { folder: FOLDER.DATA_DIR, bound });

  return {
    ...shared,
    /** The bound file, else a picker; a bound file that fails to write falls back to the picker. */
    save: (target) => {
      if (!session.fileHandle) return saveAs(target);
      if (!target.replace) return steps.EXISTS;
      /** @param {Uint8Array} bytes */
      const writeBoundOrPick = async (bytes) => {
        const wrote = await writeBound(bytes);
        return wrote.ok ? wrote : writePicked(bytes, target.name);
      };
      return steps.writeGame(ctx, writeBoundOrPick, target.name, { folder: FOLDER.DATA_DIR, bound });
    },
    saveAs,
    /** The bound file, else the host's file under `name`; never a picker. */
    autosave: async (target) => {
      if (session.fileHandle) {
        if (!target.replace) return steps.EXISTS;
        return steps.writeGame(ctx, writeBound, target.name, { folder: FOLDER.DATA_DIR, bound });
      }
      if (!target.replace && (await hostApi.hostCurrentFileExists(target.name, ctx.fetchFn))) return steps.EXISTS;
      return steps.writeGame(ctx, null, target.name, { folder: FOLDER.DEFAULT, bound });
    },
    /** The host copy only: a closing page cannot wait for the bound file. */
    flush: (name) => {
      const folder = session.fileHandle != null ? FOLDER.DATA_DIR : FOLDER.DEFAULT;
      return steps.writeGame(ctx, null, name, { folder, bound, fetchFn: steps.keepaliveFetch(ctx.fetchFn) });
    },
    reclaimFile: () => ({ ok: false, error: NO_RECLAIM_REASON }),
    open: async () => {
      const picked = await ctx.pick(session);
      opened = picked.ok ? { name: picked.name, handle: picked.handle ?? null } : null;
      return picked;
    },
    importPuzzle: () => ctx.pick(session, { types: files.puzzleTextPickerTypes, accept: files.PUZZLE_TEXT_ACCEPT }),
    /** A loaded game is bound to the handle `open` picked for it, or keeps the handle of the file core still names; otherwise the binding drops. */
    showGame: (step) => {
      if (step.loaded) {
        if (opened != null && opened.name === step.file) session.fileHandle = opened.handle;
        else if (session.fileHandle?.name !== step.file) session.fileHandle = null;
        opened = null;
      }
      return shared.showGame(step);
    },
  };
}
