// faces.js — look up a row's face in core's tables and put it on a control: tooltip, accessible name, icon.

/** @typedef {import("./types").Face} Face */

/** The attribute that carries a control's Help entry id, read when the control takes focus. */
export const HELP_ATTR = "data-help";

/**
 * The face of one command.
 * @param {import("./types").CommandTable} table core's command table
 * @param {string} tag the command's tag (`clear`, `toggle_pencil_mode`, ...)
 * @returns {Face | null} null when core has no such command
 */
export function commandFace(table, tag) {
  return table.rows.find((row) => row.tag === tag) ?? null;
}

/**
 * The face of one setting.
 * @param {import("./types").ConfigTable} table core's config table
 * @param {string} field the Config field's name (`show_region`, ...)
 * @returns {Face | null} null when core has no such setting
 */
export function settingFace(table, field) {
  return table.rows.find((row) => row.field === field) ?? null;
}

/**
 * The inline SVG for one of core's icons: core's shapes in the stroke-only 24x24 frame.
 * @param {import("./types").Icon} icon
 * @returns {string}
 */
export function iconSvg(icon) {
  return `<svg class="pad-icon" viewBox="0 0 24 24" aria-hidden="true">${icon.shapes}</svg>`;
}

/**
 * Name a control from its face: `title` is the label, `aria-label` the accessible name and `data-help` its Help
 * entry. The control keeps the picture it already has.
 * @param {HTMLElement} control
 * @param {Face} face
 */
export function name(control, face) {
  control.setAttribute("title", face.label);
  control.setAttribute("aria-label", face.aria ?? face.label);
  if (face.help) control.setAttribute(HELP_ATTR, face.help);
}

/**
 * Dress a control from its face: `title` is the label, `aria-label` the accessible name, and the icon, when
 * core gives one, replaces the control's text.
 * @param {HTMLElement} control
 * @param {Face} face
 */
export function dress(control, face) {
  name(control, face);
  if (face.icon) control.innerHTML = iconSvg(face.icon);
  else control.textContent = face.label;
}
