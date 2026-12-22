// files.js — browser file I/O: save and open pickers, file handles, and the download fallback.

import * as saveHandle from "./save_handle.js";

/** @typedef {import("./types").WebSession} WebSession */
/** @typedef {import("./types").PickResult} PickResult */

/** First-time picker location when no game file is bound yet. */
export const FILE_PICKER_START_IN = "documents";
const ABORT_ERROR = "AbortError";

/** @typedef {{ description: string, accept: Record<string, string[]> }} PickerType */

/** @type {PickerType[]} */
export const sudFilePickerTypes = [
  {
    description: "Sudoku Zig game",
    accept: { "application/octet-stream": [".sud"] },
  },
];

/** @type {PickerType[]} */
export const puzzleTextPickerTypes = [
  {
    description: "Puzzle (Simple Line Format)",
    accept: { "text/plain": [".txt"] },
  },
];
export const PUZZLE_TEXT_ACCEPT = ".txt,text/plain";
const SUD_ACCEPT = ".sud,application/octet-stream";

/** Picker start location: the player's documents. */
export function filePickerStartIn() {
  return FILE_PICKER_START_IN;
}

/**
 * Browser fallback download when no save picker is available.
 * @param {Uint8Array} bytes
 * @param {string} filename
 * @param {Document} [doc]
 */
export function downloadBytes(bytes, filename, doc = document) {
  const win = doc.defaultView;
  if (!win) throw new Error("download: document has no window");
  const url = win.URL.createObjectURL(
    new Blob([/** @type {BlobPart} */ (bytes)], { type: "application/octet-stream" }),
  );
  const link = doc.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  win.URL.revokeObjectURL(url);
  return { ok: true, filename };
}

/**
 * Write `bytes` over the file behind `handle`.
 * @param {FileSystemFileHandle} handle
 * @param {Uint8Array} bytes
 */
export async function writeHandle(handle, bytes) {
  const writable = await handle.createWritable();
  // Our bytes are never SharedArrayBuffer-backed; the DOM typing cannot know that.
  await writable.write(/** @type {FileSystemWriteChunkType} */ (bytes));
  await writable.close();
}

/**
 * Write `bytes` to a file the player picks (the picker asks its own replace question), else download them.
 * @param {Uint8Array} bytes
 * @param {string} suggestedName
 * @param {PickerType[]} types
 * @param {{ win: typeof globalThis, download: (bytes: Uint8Array, filename: string) => unknown }} hooks
 * @returns {Promise<{ ok: true, filename: string } | { ok: false, cancelled?: boolean, error?: string }>}
 */
async function saveThroughPicker(bytes, suggestedName, types, { win, download }) {
  if (win.showSaveFilePicker) {
    try {
      const handle = await win.showSaveFilePicker({ suggestedName, types, startIn: filePickerStartIn() });
      await writeHandle(handle, bytes);
      return { ok: true, filename: handle.name };
    } catch (err) {
      const thrown = /** @type {import("./types").ErrorLike} */ (err);
      if (thrown?.name === ABORT_ERROR) return { ok: false, cancelled: true };
      return { ok: false, error: thrown?.message ?? String(err) };
    }
  }
  download(bytes, suggestedName);
  return { ok: true, filename: suggestedName };
}

/** @typedef {{ win?: typeof globalThis, download?: (bytes: Uint8Array, filename: string) => unknown }} PersistOptions */

/**
 * Write a saved game to a file the player picks, else download it.
 * @param {Uint8Array} bytes
 * @param {string} suggestedName
 * @param {PersistOptions} [options]
 */
export function persistBytes(bytes, suggestedName, { win = globalThis, download = downloadBytes } = {}) {
  return saveThroughPicker(bytes, suggestedName, sudFilePickerTypes, { win, download });
}

/**
 * Write a one-line puzzle export to a file the player picks.
 * @param {Uint8Array} bytes
 * @param {string} suggestedName
 * @param {PersistOptions} [options]
 */
export function persistPuzzleText(bytes, suggestedName, { win = globalThis, download = downloadBytes } = {}) {
  return saveThroughPicker(bytes, suggestedName, puzzleTextPickerTypes, { win, download });
}

/**
 * Let the player choose a file and read it once; nothing is kept of the pick.
 * @param {Document} [doc]
 * @param {{ types?: PickerType[], accept?: string | null }} [options]
 * @returns {Promise<PickResult>}
 */
export async function pickBytes(doc = document, { types = sudFilePickerTypes, accept = null } = {}) {
  const win = doc.defaultView;
  if (win?.showOpenFilePicker) {
    try {
      const [handle] = await win.showOpenFilePicker({
        types,
        startIn: filePickerStartIn(),
        multiple: false,
      });
      const file = await handle.getFile();
      const source = saveHandle.named(file.name);
      return { ok: true, bytes: new Uint8Array(await file.arrayBuffer()), source };
    } catch (err) {
      const thrown = /** @type {import("./types").ErrorLike} */ (err);
      if (thrown?.name === ABORT_ERROR) return { ok: false, cancelled: true };
      return { ok: false, error: thrown?.message ?? String(err) };
    }
  }

  return new Promise((resolve) => {
    const input = doc.createElement("input");
    input.type = "file";
    input.accept = accept ?? SUD_ACCEPT;
    input.addEventListener("change", async () => {
      const file = input.files?.[0];
      if (!file) {
        resolve({ ok: false, cancelled: true });
        return;
      }
      const source = saveHandle.named(file.name);
      resolve({ ok: true, bytes: new Uint8Array(await file.arrayBuffer()), source });
    });
    input.click();
  });
}
