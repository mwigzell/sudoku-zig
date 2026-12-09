// save_handle.js — the one place the page builds a SaveHandle, the wire shape of core's `SaveHandle`.

/** @typedef {import("./types").Folder} Folder */
/** @typedef {import("./types").SaveHandle} SaveHandle */

/** The `Folder` values, named once: which folder the page asks the host to write a file into. */
export const FOLDER = Object.freeze({
  DEFAULT: /** @type {Folder} */ ("default"),
  DATA_DIR: /** @type {Folder} */ ("data_dir"),
});

/**
 * A SaveHandle for the file at `locator`.
 * @param {string} locator the file's opaque locator: a bare name, or a full path on a host that reports one
 * @param {boolean} isDefault whether the platform built this as its own default file
 * @param {string | null} [uri] the media store Uri of the file; null for a path file
 * @returns {SaveHandle}
 */
export function init(locator, isDefault, uri = null) {
  if (uri) return { locator, is_default: isDefault, scheme: "media_store", uri };
  return { locator, is_default: isDefault, scheme: "path" };
}
