// host_api.js — HTTP calls to the serving host: startup config, build facts, the Config and the current file.

import * as saveHandle from "./save_handle.js";

/** @typedef {import("./types").Config} Config */
/** @typedef {import("./types").PersistResult} PersistResult */
/** @typedef {import("./types").HostBuildInfo} HostBuildInfo */

const HOST_CONFIG_PATH = "./host-config.json";
const HOST_CONFIG_BODY_PATH = "./config.json";
const CURRENT_FILE_PATH = "./current-file";
const BUILD_INFO_PATH = "./build-info.json";
const CURRENT_FILE_EXISTS_PATH = "./current-file-exists";
const FILENAME_HEADER = "X-Sudoku-Filename";
/** Request header: the Folder the page asks the host to write (`data_dir` or `default`). */
const FOLDER_HEADER = "X-Sudoku-Folder";
/** Request header: `true` when the media store file the page names is the platform's default file. */
const DEFAULT_HEADER = "X-Sudoku-Default";
/** Request header: the Uri of a media store file the page wrote; absent for a path file. */
const URI_HEADER = "X-Sudoku-Uri";
const DELETE_FILE_HEADER = "X-Sudoku-Delete-File";
/** Response header naming which refusal stopped a pointer write, so core words it for the player. */
const REFUSAL_HEADER = "X-Sudoku-Refusal";
/** Response header naming the system message behind a pointer write that failed for no repairable cause. */
const FAILURE_HEADER = "X-Sudoku-Failure";

/** The host's startup config: the Config, default save name and the current file to restore. */
export async function fetchHostStartupConfig(fetchFn = globalThis.fetch) {
  const res = await fetchFn(HOST_CONFIG_PATH);
  if (!res.ok) throw new Error(`host-config fetch failed: ${res.status}`);
  return res.json();
}

/**
 * The serving host's build facts, kept apart from player config.
 * @returns {Promise<HostBuildInfo>}
 */
export async function fetchHostBuildInfo(fetchFn = globalThis.fetch) {
  const res = await fetchFn(BUILD_INFO_PATH);
  if (!res.ok) throw new Error(`build-info fetch failed: ${res.status}`);
  const body = await res.json();
  return { debug_build: body.debug_build === true };
}

/**
 * Read the host's current file for a startup `restore` step.
 * @param {string} path
 * @param {typeof fetch} [fetchFn]
 * @returns {Promise<import("./types").PickResult>}
 */
export async function restore(path, fetchFn = globalThis.fetch) {
  const res = await fetchFn(path);
  if (!res.ok) return { ok: false, error: `fetch failed: ${res.status}` };
  return { ok: true, bytes: new Uint8Array(await res.arrayBuffer()), source: saveHandle.unlabelled() };
}

/**
 * Stop the host restoring its current file at startup; `deleteFile` removes the file too.
 * A refusal names which settings repair applies in `reason` (the host's header), so core words the
 * status; any other failure keeps the host's system message in `error`, which is what core's log
 * takes.
 * @param {boolean} deleteFile
 * @param {typeof fetch} [fetchFn]
 * @returns {Promise<import("./types").PointerWriteResult>}
 */
export async function forgetLocator(deleteFile, fetchFn = globalThis.fetch) {
  /** @type {Record<string, string>} */
  const headers = {};
  if (deleteFile === true) headers[DELETE_FILE_HEADER] = "true";
  const res = await fetchFn(CURRENT_FILE_PATH, { method: "DELETE", headers });
  if (!res.ok) return { ok: false, error: pointerErrorText(res, `current-file forget failed: ${res.status}`), reason: refusalReason(res) };
  return { ok: true };
}

/**
 * The refusal kind this response named, exactly as the host sent it; null when it named none.
 * Which kinds exist is core's knowledge (`boundary.zig`), so no list of them lives here.
 * @param {{ headers?: { get?: (name: string) => string | null } }} res
 * @returns {string | null}
 */
function refusalReason(res) {
  const raw = typeof res.headers?.get === "function" ? res.headers.get(REFUSAL_HEADER) : null;
  return typeof raw === "string" && raw.length > 0 ? raw : null;
}

/**
 * The status a failed pointer write answers with, plus the system message the host named for it
 * (e.g. `500 (OutOfMemory)`). The message is the reason core's flow logs, so an unexplained store
 * failure records its cause instead of only the status code.
 * @param {{ headers?: { get?: (name: string) => string | null } }} res
 * @param {string} status
 * @returns {string}
 */
function pointerErrorText(res, status) {
  const raw = typeof res.headers?.get === "function" ? res.headers.get(FAILURE_HEADER) : null;
  return typeof raw === "string" && raw.length > 0 ? `${status} (${raw})` : status;
}

/**
 * Hand core's Config to the host, which stores it in `config.json`.
 * @param {Config} config
 * @param {typeof fetch} fetchFn
 * @returns {Promise<PersistResult>}
 */
export async function persistConfig(config, fetchFn) {
  const res = await fetchFn(HOST_CONFIG_BODY_PATH, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(config),
  });
  if (!res.ok) return { ok: false, error: `HTTP ${res.status}` };
  return { ok: true };
}

/**
 * The host's own words in a refusal body, trimmed; empty when it wrote none (or the fake has no body).
 * @param {{ text?: () => Promise<string> }} res
 * @returns {Promise<string>}
 */
async function refusalText(res) {
  if (typeof res.text !== "function") return "";
  return (await res.text()).trim();
}

/**
 * Whether the host's answer says it wrote the default file; false when the answer has no body (a fake host).
 * @param {{ json?: () => Promise<{ is_default?: unknown } | null> }} res
 * @returns {Promise<boolean>}
 */
async function wroteDefault(res) {
  if (typeof res.json !== "function") return false;
  const payload = await res.json();
  return payload?.is_default === true;
}

/** @typedef {{ folder?: import("./types").Folder, isDefault?: boolean, uri?: string | null }} CurrentFileWhere */

/**
 * POST to `/current-file`, naming the file by `saveName` in the headers; the host answers whether the file it
 * recorded is the default file. A refused write names which settings repair applies in `reason` (the host's header) and keeps
 * the host's own sentence in `hostSaid`; the technical status stays in `error`, which is what core's log takes.
 * @param {BodyInit | undefined} body the bytes for the host to write; undefined for a pointer only
 * @param {typeof fetch} fetchFn
 * @param {string | null} saveName
 * @param {CurrentFileWhere} where
 * @returns {Promise<import("./types").PointerWriteResult>}
 */
async function postCurrentFile(body, fetchFn, saveName, { folder = saveHandle.FOLDER.DEFAULT, isDefault = false, uri = null }) {
  /** @type {Record<string, string>} */
  const headers = { "Content-Type": "application/octet-stream" };
  if (typeof saveName === "string" && saveName.length > 0) headers[FILENAME_HEADER] = saveName;
  headers[FOLDER_HEADER] = folder;
  if (isDefault) headers[DEFAULT_HEADER] = "true";
  if (uri) headers[URI_HEADER] = uri;
  const res = await fetchFn(CURRENT_FILE_PATH, { method: "POST", headers, body });
  if (!res.ok) return { ok: false, error: pointerErrorText(res, `current-file persist failed: ${res.status}`), hostSaid: await refusalText(res), reason: refusalReason(res) };
  return { ok: true, is_default: await wroteDefault(res) };
}

/**
 * Write SUD0 bytes as the host copy (`/current-file`). `folder` is the Folder asked for (`data_dir` keeps
 * it out of the visible folder), `isDefault` whether the platform says the file is its default.
 * @param {Uint8Array} bytes
 * @param {typeof fetch} [fetchFn]
 * @param {string | null} [saveName]
 * @param {CurrentFileWhere} [where]
 * @returns {Promise<import("./types").PointerWriteResult>}
 */
export function persistCurrentFileBytes(bytes, fetchFn = globalThis.fetch, saveName = null, where = {}) {
  return postCurrentFile(/** @type {BodyInit} */ (bytes), fetchFn, saveName, where);
}

/**
 * Tell the host which media store file is now current, without sending bytes: the app's bridge wrote
 * the player's file, which is the only copy of the game.
 * @param {typeof fetch} fetchFn
 * @param {import("./types").SaveHandle} target the SaveHandle the bridge answered; its locator, default flag and Uri go to the host
 * @param {import("./types").Folder} folder the Folder asked of the host
 * @returns {Promise<import("./types").PointerWriteResult>}
 */
export function persistCurrentFilePointer(fetchFn, target, folder) {
  const where = { folder, isDefault: target.is_default, uri: target.scheme === "media_store" ? target.uri : null };
  return postCurrentFile(undefined, fetchFn, target.locator, where);
}

/**
 * Whether the host's write of `saveName` would land on an existing file the user can see.
 * @param {string | null} saveName
 * @param {typeof fetch} [fetchFn]
 */
export async function hostCurrentFileExists(saveName, fetchFn = globalThis.fetch) {
  /** @type {Record<string, string>} */
  const headers = {};
  if (typeof saveName === "string" && saveName.length > 0) headers[FILENAME_HEADER] = saveName;
  const res = await fetchFn(CURRENT_FILE_EXISTS_PATH, { headers });
  if (!res.ok) throw new Error(`current-file check failed: ${res.status}`);
  const payload = await res.json();
  return payload?.exists === true;
}
