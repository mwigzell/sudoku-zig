// files.js — browser file I/O: save and open pickers, file handles, and the download fallback.

/** @typedef {import("./types").WebSession} WebSession */
/** @typedef {import("./types").PickResult} PickResult */

/** First-time picker location when no game file is bound yet. */
export const FILE_PICKER_START_IN = "documents";
const ABORT_ERROR = "AbortError";

/** @typedef {{ description: string, accept: Record<string, string[]> }} PickerType */

/** @type {PickerType[]} */
export const sudFilePickerTypes = [
  {
    description: "Sudoku puzzle",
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

/**
 * Picker start location follows the bound file handle when available.
 * @param {{ fileHandle?: FileSystemFileHandle | null } | null | undefined} session
 */
export function filePickerStartIn(session) {
  return session?.fileHandle ?? FILE_PICKER_START_IN;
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
 * @param {{ fileHandle?: FileSystemFileHandle | null } | null | undefined} session
 * @param {string} suggestedName
 * @param {PickerType[]} types
 * @param {{ win: typeof globalThis, download: (bytes: Uint8Array, filename: string) => unknown }} hooks
 * @returns {Promise<{ ok: true, filename: string, handle?: FileSystemFileHandle } | { ok: false, cancelled?: boolean, error?: string }>}
 */
async function saveThroughPicker(bytes, session, suggestedName, types, { win, download }) {
  if (win.showSaveFilePicker) {
    try {
      const handle = await win.showSaveFilePicker({ suggestedName, types, startIn: filePickerStartIn(session) });
      await writeHandle(handle, bytes);
      return { ok: true, filename: handle.name, handle };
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
 * Write a saved game to a file the player picks; the picked handle comes back for binding.
 * @param {Uint8Array} bytes
 * @param {import("./types").WebSession} session
 * @param {string} suggestedName
 * @param {PersistOptions} [options]
 */
export function persistBytes(bytes, session, suggestedName, { win = globalThis, download = downloadBytes } = {}) {
  return saveThroughPicker(bytes, session, suggestedName, sudFilePickerTypes, { win, download });
}

/**
 * Write a one-line puzzle export to a file the player picks.
 * @param {Uint8Array} bytes
 * @param {import("./types").WebSession} session
 * @param {string} suggestedName
 * @param {PersistOptions} [options]
 */
export function persistPuzzleText(bytes, session, suggestedName, { win = globalThis, download = downloadBytes } = {}) {
  return saveThroughPicker(bytes, session, suggestedName, puzzleTextPickerTypes, { win, download });
}

/**
 * Let the player choose a file and read it; a picked handle comes back so a saved game can be bound.
 * @param {Document} [doc]
 * @param {import("./types").WebSession | {}} [session]
 * @param {{ types?: PickerType[], accept?: string | null }} [options]
 * @returns {Promise<PickResult>}
 */
export async function pickBytes(doc = document, session = {}, { types = sudFilePickerTypes, accept = null } = {}) {
  const win = doc.defaultView;
  if (win?.showOpenFilePicker) {
    try {
      const [handle] = await win.showOpenFilePicker({
        types,
        startIn: filePickerStartIn(session),
        multiple: false,
      });
      const file = await handle.getFile();
      return { ok: true, bytes: new Uint8Array(await file.arrayBuffer()), name: file.name, handle };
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
      resolve({ ok: true, bytes: new Uint8Array(await file.arrayBuffer()), name: file.name });
    });
    input.click();
  });
}
