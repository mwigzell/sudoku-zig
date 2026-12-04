// session.js — the web session: the game core last showed, its bound file, and the file label in the menu bar.

import * as statusBar from "../status_bar.js";

export const CURRENT_FILE_DESKTOP_ID = "current-file-desktop";
export const CURRENT_FILE_UNSAVED_LABEL = "unsaved";

export const REQUIRED_STARTUP_READY_KEYS = /** @type {const} */ (["default_save_filename"]);

/** The web session before startup has shown a game: the engine's idle board, its Config and core's config table, and the remembered file name when the host has one.
 * `fileHandle` is the browser file a save writes again; Android's bound file lives in the bridge.
 * @param {{ state: import("../types").GameState, legend: Record<string, boolean>, config: import("../types").Config, config_table: import("../types").ConfigTable, default_save_filename: string, startup_save_path?: string | null }} boot
 */
export function createWebSessionFromStartup(boot) {
  for (const key of REQUIRED_STARTUP_READY_KEYS) {
    if (boot?.[key] === undefined) {
      throw new Error(`startup boot payload: missing ${key}`);
    }
  }
  return {
    state: boot.state,
    legend: boot.legend,
    config: boot.config,
    configTable: boot.config_table,
    default_save_filename: boot.default_save_filename,
    // A remembered file is the current file even when Auto Restore skips reading it.
    boundFilename: boot.startup_save_path ? boot.default_save_filename : null,
    /** @type {FileSystemFileHandle | null} */
    fileHandle: null,
  };
}

/**
 * Bound save target label shown in the menu-bar filename slot.
 * @param {{ boundFilename?: string | null } | null | undefined} session
 */
export function currentFileLabel(session) {
  const name = session?.boundFilename;
  if (typeof name === "string" && name.length > 0) return name;
  return CURRENT_FILE_UNSAVED_LABEL;
}

/**
 * Keeps desktop/mobile filename chrome in sync with session binding state.
 * @param {{ boundFilename?: string | null }} session
 * @param {Document} [root]
 */
export function syncCurrentFileLabels(session, root = globalThis.document) {
  if (!root || typeof root.getElementById !== "function") return;
  const label = currentFileLabel(session);
  const desktop = root.getElementById(CURRENT_FILE_DESKTOP_ID);
  if (desktop) desktop.textContent = label;
}

/**
 * A result snapshot; each field present replaces the session's.
 * @typedef {{ state?: import("../types").GameState, legend?: Record<string, boolean>, config?: import("../types").Config, msg?: string | null }} SessionOutcome
 */

/**
 * Apply a result snapshot to session state without inventing local adapter policy.
 * @param {import("../types").WebSession} session
 * @param {SessionOutcome} outcome
 */
export function applySessionOutcome(
  session,
  { state, legend, config },
) {
  if (state !== undefined) session.state = state;
  if (legend !== undefined) session.legend = legend;
  if (config !== undefined) session.config = config;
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
  { state, legend, config, msg },
) {
  applySessionOutcome(session, { state, legend, config });
  if (statusEl) statusBar.showStatusText(statusEl, msg);
  syncCurrentFileLabels(session);
}
