// long_press.js — a press held on a board cell fires once at the threshold; the release that follows is swallowed.

/** How long a finger stays down on one cell before the press counts as a long press. */
export const LONG_PRESS_MS = 500;

/** @typedef {{ row: number, col: number }} CellAt */
/** @typedef {ReturnType<typeof setTimeout>} TimerId */

/**
 * Watch `playEl` for a long press on a cell. Moving off the cell, or releasing, before the threshold cancels it.
 * The page decides nothing about the press: `onLongPress` hands the cell to core.
 * @param {HTMLElement} playEl
 * @param {{
 *   cellFromElement: (el: Element | null) => CellAt | null,
 *   onLongPress: (cell: CellAt) => void,
 *   setTimer?: (fn: () => void, ms: number) => TimerId,
 *   clearTimer?: (id: TimerId) => void,
 * }} options `setTimer` and `clearTimer` default to the page's timers; tests pass their own.
 * @returns {{ consumeFired: () => boolean }} `consumeFired` is true once after a press fired, so its release is not a tap.
 */
export function wireLongPress(playEl, { cellFromElement, onLongPress, setTimer = setTimeout, clearTimer = clearTimeout }) {
  /** @type {TimerId | null} */
  let timer = null;
  /** @type {CellAt | null} */
  let pressed = null;
  let fired = false;

  const cancel = () => {
    if (timer !== null) clearTimer(timer);
    timer = null;
  };

  playEl.addEventListener("pointerdown", (event) => {
    cancel();
    fired = false;
    pressed = cellFromElement(/** @type {Element | null} */ (event.target));
    if (!pressed) return;
    const cell = pressed;
    timer = setTimer(() => {
      timer = null;
      fired = true;
      onLongPress(cell);
    }, LONG_PRESS_MS);
  });

  playEl.addEventListener("pointermove", (event) => {
    if (timer === null) return;
    // A touch pointer stays targeted on the cell it went down on, so find the cell under the finger.
    const under = playEl.ownerDocument?.elementFromPoint?.(event.clientX, event.clientY) ?? null;
    const now = cellFromElement(under);
    if (now?.row !== pressed?.row || now?.col !== pressed?.col) cancel();
  });

  playEl.addEventListener("pointerup", cancel);
  playEl.addEventListener("pointercancel", cancel);
  // A long press would otherwise open the WebView's context menu over the hilight.
  playEl.addEventListener("contextmenu", (event) => event.preventDefault());

  return {
    consumeFired() {
      const was = fired;
      fired = false;
      return was;
    },
  };
}
