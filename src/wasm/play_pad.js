// play_pad.js — the always-shown play pad: digits and Clear for the selected cell, plus Undo, Redo, Pencil, Hint and Region.

import * as faces from "./faces.js";

/** `data-pad-command` values on the pad's command row. */
export const PAD_UNDO = "undo";
export const PAD_REDO = "redo";
export const PAD_PENCIL = "pencil";
export const PAD_HINT = "hint";
export const PAD_REGION = "region";

/** The command each pad key sends, by control name: the tag in core's command table. */
const PAD_COMMAND_TAGS = {
  clear: "clear",
  undo: "undo",
  redo: "redo",
  pencil: "toggle_pencil_mode",
  hint: "hint",
};

/** The setting the Region key flips: its field in core's config table. */
const PAD_REGION_FIELD = "show_region";

/** `data-play-key` of the Clear button; the other cell keys are digits. */
const CLEAR_KEY = "0";

/**
 * @typedef {Object} PlayPadControls
 * @property {HTMLButtonElement[]} digits Digit keys: they fill the selected cell, or toggle its mark in Pencil.
 * @property {HTMLButtonElement | null} clear Clears the selected cell.
 * @property {HTMLButtonElement | null} undo
 * @property {HTMLButtonElement | null} redo
 * @property {HTMLButtonElement | null} pencil Toggle; `aria-pressed` mirrors core's `is_pencil`.
 * @property {HTMLButtonElement | null} hint
 * @property {HTMLButtonElement | null} region Toggle; `aria-pressed` mirrors `config.show_region`.
 */

/**
 * Resolve the pad's buttons.
 * @param {HTMLElement | null} padEl
 * @returns {PlayPadControls}
 */
export function collectPlayPadControls(padEl) {
  /**
   * @param {string} name
   * @returns {HTMLButtonElement | null}
   */
  const command = (name) => padEl?.querySelector?.(`[data-pad-command="${name}"]`) ?? null;
  const cellKeys = /** @type {HTMLButtonElement[]} */ (
    padEl?.querySelectorAll ? [...padEl.querySelectorAll("[data-play-key]")] : []
  );
  return {
    digits: cellKeys.filter((key) => key.dataset.playKey !== CLEAR_KEY),
    clear: cellKeys.find((key) => key.dataset.playKey === CLEAR_KEY) ?? null,
    undo: command(PAD_UNDO),
    redo: command(PAD_REDO),
    pencil: command(PAD_PENCIL),
    hint: command(PAD_HINT),
    region: command(PAD_REGION),
  };
}

/**
 * Give each command key core's label, accessible name and icon. The page chooses the keys; core owns the words.
 * @param {PlayPadControls} controls
 * @param {import("./types").CommandTable} commandTable
 * @param {import("./types").ConfigTable} configTable
 */
export function dressPlayPad(controls, commandTable, configTable) {
  for (const [name, tag] of Object.entries(PAD_COMMAND_TAGS)) {
    const key = controls[/** @type {keyof typeof PAD_COMMAND_TAGS} */ (name)];
    const face = faces.commandFace(commandTable, tag);
    if (key && face) faces.dress(key, face);
  }
  const regionFace = faces.settingFace(configTable, PAD_REGION_FIELD);
  if (controls.region && regionFace) faces.dress(controls.region, regionFace);
}

/**
 * Show core's state on the pad: Undo, Redo and Hint from the legend, Region from config, Pencil from the game.
 * Digits need a selected cell core marks `fillable`; Clear needs one core marks `clearable`.
 * @param {PlayPadControls} controls
 * @param {Record<string, boolean>} legend
 * @param {{ show_region?: boolean }} config
 * @param {{ clearable?: boolean, fillable?: boolean } | null} selectedCell The selected cell's snapshot, or null when none is selected.
 * @param {boolean} pencilMode Core's Pencil.
 */
export function syncPlayPad(controls, legend, config, selectedCell, pencilMode) {
  for (const key of controls.digits) key.disabled = selectedCell?.fillable !== true;
  if (controls.clear) controls.clear.disabled = selectedCell?.clearable !== true;
  if (controls.undo) controls.undo.disabled = !legend[PAD_UNDO];
  if (controls.redo) controls.redo.disabled = !legend[PAD_REDO];
  if (controls.hint) controls.hint.disabled = !legend[PAD_HINT];
  controls.region?.setAttribute("aria-pressed", config?.show_region === true ? "true" : "false");
  controls.pencil?.setAttribute("aria-pressed", pencilMode === true ? "true" : "false");
}

/**
 * Wire the command row to the same actions the Edit and View menus run. Digit and Clear clicks are the play loop's.
 * @param {PlayPadControls} controls
 * @param {{ runEdit: (action: string) => unknown, toggleRegion: () => unknown, togglePencilMode: () => unknown }} actions
 */
export function wirePlayPad(controls, { runEdit, toggleRegion, togglePencilMode }) {
  for (const action of /** @type {const} */ ([PAD_UNDO, PAD_REDO, PAD_HINT])) {
    controls[action]?.addEventListener("click", () => runEdit(action));
  }
  controls.region?.addEventListener("click", () => toggleRegion());
  controls.pencil?.addEventListener("click", () => togglePencilMode());
}
