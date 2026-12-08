// save_target.js — the one place the page builds a SaveTarget, the wire shape of core's `SaveTarget`.

/** @typedef {import("./types").Folder} Folder */
/** @typedef {import("./types").SaveTarget} SaveTarget */

/** The `Folder` values, named once: where a file lives, as core's `Folder` tags spell them. */
export const FOLDER = Object.freeze({
  DEFAULT: /** @type {Folder} */ ("default"),
  DATA_DIR: /** @type {Folder} */ ("data_dir"),
  OTHER: /** @type {Folder} */ ("other"),
});

/**
 * A SaveTarget for the file at `locator`.
 * @param {Folder} folder where the real file lives
 * @param {string} locator the file's opaque locator: a bare name, or a full path on a host that reports one
 * @param {Folder | null} [boundFolder] where the player's bound file lives; null when none is bound
 * @param {string | null} [uri] the media store Uri of the file; null for a path file
 * @returns {SaveTarget}
 */
export function init(folder, locator, boundFolder = null, uri = null) {
  if (uri) return { folder, locator, bound_folder: boundFolder, scheme: "media_store", uri };
  return { folder, locator, bound_folder: boundFolder, scheme: "path" };
}
