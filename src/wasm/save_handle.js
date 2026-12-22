// save_handle.js — the one place the page builds a SaveHandle (the wire shape of core's `SaveHandle`) and the ReadSource that carries one.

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

/**
 * The source of a read that the session adopts as its current file.
 * @param {SaveHandle} target
 * @returns {import("./types").ReadSource}
 */
export function adopted(target) {
  return { kind: "adopted", target };
}

/**
 * The source of a read that is only named: core labels the game with it and the current file stays.
 * An empty name names no file, so it is the unlabelled source.
 * @param {string} name
 * @returns {import("./types").ReadSource}
 */
export function named(name) {
  if (name.length === 0) return unlabelled();
  return { kind: "named", name };
}

/**
 * The source of bytes with no file behind them (a paste, the host's copy of the current file).
 * @returns {import("./types").ReadSource}
 */
export function unlabelled() {
  return { kind: "unlabelled" };
}
