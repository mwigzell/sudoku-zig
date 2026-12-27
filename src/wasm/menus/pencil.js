// pencil.js — the pad's Pencil and Auto Pencil switches, both run through core.

import * as board from "../board.js";
import * as settings from "./settings.js";

/** @typedef {import("../types").GameApi} GameApi */
/** @typedef {import("../types").FlowHandlers} FlowHandlers */
/** @typedef {import("../types").WebSession} WebSession */

const TOGGLE_PENCIL_MODE = "toggle_pencil_mode";

/**
 * The two switches. Each redraws the board, because either changes the marks core draws.
 * @param {GameApi} game
 * @param {WebSession} session
 * @param {HTMLElement} boardEl
 * @param {{ onChange?: () => void, steps: FlowHandlers, createElement?: (tag: string) => HTMLElement }} options
 */
export function wirePencilSwitches(game, session, boardEl, { onChange, steps, createElement }) {
  /** @param {import("../types").ExecAction} action */
  const run = (action) =>
    board.runBoardCommand(game, action, {
      boardEl,
      createElement,
      steps,
      onShown: () => onChange?.(),
    });

  return {
    togglePencilMode: () => run({ action: TOGGLE_PENCIL_MODE }),
    toggleAutoPencil: () => run(settings.toggleConfigAction(session.snapshot.config, settings.AUTO_PENCIL_FIELD)),
  };
}
