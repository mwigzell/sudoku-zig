// session.js — the web session: the game core last showed, and the current-file label in the menu bar.

import * as statusBar from "../status_bar.js";

export const CURRENT_FILE_DESKTOP_ID = "current-file-desktop";

/** The web session before startup has shown a game: the engine's idle board, its Config and core's two tables.
 * @param {{ snapshot: import("../types").GameSnapshot, config_table: import("../types").ConfigTable, command_table: import("../types").CommandTable }} boot
 */
export function createWebSessionFromStartup(boot) {
  return {
    snapshot: boot.snapshot,
    legend: boot.snapshot.legend,
    configTable: boot.config_table,
    commandTable: boot.command_table,
  };
}

/**
 * Shows the file the displayed game belongs to in the menu-bar filename slot. The words are core's
 * (`snapshot.file_label`); the page keeps no copy of them.
 * @param {string} label the snapshot's file label
 * @param {Document} [root]
 */
export function showCurrentFileLabel(label, root = globalThis.document) {
  if (!root || typeof root.getElementById !== "function") return;
  const desktop = root.getElementById(CURRENT_FILE_DESKTOP_ID);
  // The slot is a live region: rewriting the same name on every redraw would make a screen reader repeat it.
  if (desktop && desktop.textContent !== label) desktop.textContent = label;
}

/**
 * A result snapshot; each field present replaces the session's.
 * @typedef {{ snapshot?: import("../types").GameSnapshot, legend?: Record<string, boolean>, msg?: string | null, statusLife?: string }} SessionOutcome
 */

/**
 * Apply a result snapshot to session state without inventing local adapter policy.
 * @param {import("../types").WebSession} session
 * @param {SessionOutcome} outcome
 */
export function applySessionOutcome(
  session,
  { snapshot, legend },
) {
  if (snapshot !== undefined) session.snapshot = snapshot;
  if (legend !== undefined) session.legend = legend;
}

/**
 * Canonical session+status update path for successful command outcomes.
 * @param {import("../types").WebSession} session
 * @param {HTMLElement | null} statusEl
 * @param {SessionOutcome} outcome
 */
export function applySessionOutcomeStatus(
  session,
  statusEl,
  { snapshot, legend, msg, statusLife },
) {
  applySessionOutcome(session, { snapshot, legend });
  if (statusEl) statusBar.showStepStatus(statusEl, { text: msg, status_life: statusLife });
}
