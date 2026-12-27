// play_pad.js — the always-shown play pad: digits and Clear for the selected cell, plus Undo, Redo, Pencil, Auto Pencil and Hint.

import * as faces from "./faces.js";

/** `data-pad-command` values on the pad's command row. */
export const PAD_UNDO = "undo";
export const PAD_REDO = "redo";
export const PAD_PENCIL = "pencil";
export const PAD_AUTO_PENCIL = "auto_pencil";
export const PAD_HINT = "hint";

/** The command each pad key sends, by control name: the tag in core's command table. */
const PAD_COMMAND_TAGS = {
  clear: "clear",
  undo: "undo",
  redo: "redo",
  pencil: "toggle_pencil_mode",
  hint: "hint",
};

/** The setting the Auto Pencil key flips: its field in core's config table. */
const PAD_AUTO_PENCIL_FIELD = "auto_pencil";

/** Attribute on each digit key mirroring core's `config.auto_pencil`; `page.html` sizes the digit from it. */
const DIGIT_AUTO_PENCIL_ATTR = "data-auto-pencil";

/** `data-play-key` of the Clear button; the other cell keys are digits. */
const CLEAR_KEY = "0";

/**
 * @typedef {Object} PlayPadControls
 * @property {HTMLButtonElement[]} digits Digit keys: they fill the selected cell, or toggle its mark in Pencil.
 * @property {HTMLButtonElement | null} clear Clears the selected cell.
 * @property {HTMLButtonElement | null} undo
 * @property {HTMLButtonElement | null} redo
 * @property {HTMLButtonElement | null} pencil Toggle; `aria-pressed` mirrors core's `is_pencil`.
 * @property {HTMLButtonElement | null} autoPencil Toggle; `aria-pressed` mirrors `config.auto_pencil`.
 * @property {HTMLButtonElement | null} hint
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
    autoPencil: command(PAD_AUTO_PENCIL),
    hint: command(PAD_HINT),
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
  const autoPencilFace = faces.settingFace(configTable, PAD_AUTO_PENCIL_FIELD);
  if (controls.autoPencil && autoPencilFace) faces.dress(controls.autoPencil, autoPencilFace);
}

/**
 * Show core's state on the pad: Undo, Redo and Hint from the legend, Auto Pencil from config, Pencil from the game.
 * Digits need a selected cell core marks `fillable`; Clear needs one core marks `clearable`.
 * @param {PlayPadControls} controls
 * @param {Record<string, boolean>} legend
 * @param {{ auto_pencil?: boolean }} config
 * @param {{ clearable?: boolean, fillable?: boolean } | null} selectedCell The selected cell's snapshot, or null when none is selected.
 * @param {boolean} pencilMode Core's Pencil.
 * @param {number} [completeDigits] Core's `complete_digits` mask (bit k = digit k + 1); those digit keys are off.
 */
export function syncPlayPad(controls, legend, config, selectedCell, pencilMode, completeDigits = 0) {
  // The digit keys carry core's Auto Pencil so the page's CSS can set their size; the web holds no state of its own.
  const autoPencil = config?.auto_pencil === true ? "true" : "false";
  for (const key of controls.digits) {
    const digitBit = 1 << (Number(key.dataset.playKey) - 1);
    key.disabled = selectedCell?.fillable !== true || (completeDigits & digitBit) !== 0;
    key.setAttribute(DIGIT_AUTO_PENCIL_ATTR, autoPencil);
  }
  if (controls.clear) controls.clear.disabled = selectedCell?.clearable !== true;
  if (controls.undo) controls.undo.disabled = !legend[PAD_UNDO];
  if (controls.redo) controls.redo.disabled = !legend[PAD_REDO];
  if (controls.hint) controls.hint.disabled = !legend[PAD_HINT];
  controls.autoPencil?.setAttribute("aria-pressed", config?.auto_pencil === true ? "true" : "false");
  controls.pencil?.setAttribute("aria-pressed", pencilMode === true ? "true" : "false");
}

/**
 * Wire the command row to the same actions the Edit and View menus run. Digit and Clear clicks are the play loop's.
 * @param {PlayPadControls} controls
 * @param {{ runEdit: (action: string) => unknown, togglePencilMode: () => unknown, toggleAutoPencil: () => unknown }} actions
 */
export function wirePlayPad(controls, { runEdit, togglePencilMode, toggleAutoPencil }) {
  for (const action of /** @type {const} */ ([PAD_UNDO, PAD_REDO, PAD_HINT])) {
    controls[action]?.addEventListener("click", () => runEdit(action));
  }
  controls.autoPencil?.addEventListener("click", () => toggleAutoPencil());
  controls.pencil?.addEventListener("click", () => togglePencilMode());
}
