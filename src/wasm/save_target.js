// save_target.js — the one place the page builds a SaveTarget, the wire shape of core's `SaveTarget`.

/** @typedef {import("./types").Folder} Folder */
/** @typedef {import("./types").SaveTarget} SaveTarget */

/**
 * A SaveTarget for the file at `locator`.
 * @param {Folder} folder where the real file lives
 * @param {string} locator the file's opaque locator: a bare name, or a full path on a host that reports one
 * @param {Folder | null} [boundFolder] where the player's bound file lives; null when none is bound
 * @returns {SaveTarget}
 */
export function init(folder, locator, boundFolder = null) {
  return { folder, locator, bound_folder: boundFolder };
}
