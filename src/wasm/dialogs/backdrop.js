// backdrop.js — the page's one outside-tap listener. A tap on a modal's backdrop presses the dialog's
// `[data-back]` button, as Android's Back does (android_bridge.js); any tap outside a board cell and a
// dialog box is also reported to `onOutsideTap`.

/** An open modal; its own box is the backdrop around the dialog content. */
const OPEN_MODAL = '[aria-modal="true"]:not([hidden])';
/** The button inside a modal that dismisses it: its Close, OK or Cancel. */
const BACK_BUTTON = "[data-back]";
/** A board cell; a tap on one selects or deselects it in core, which also drops the hilight. */
const BOARD_CELL = "[data-row][data-col]";

/**
 * Wire the single outside-tap listener. A modal with no `data-back` button, or a disabled one, stays open.
 * A tap inside a dialog box or on a board cell does nothing here; any other tap, the modal backdrop included,
 * calls `onOutsideTap`.
 * @param {Document} root
 * @param {() => void} [onOutsideTap]
 */
export function wireBackdrop(root, onOutsideTap = () => {}) {
  root.addEventListener("click", (/** @type {MouseEvent} */ event) => {
    const target = /** @type {Element | null} */ (event.target);
    if (typeof target?.matches !== "function") return;
    if (target.matches(OPEN_MODAL)) {
      const back = /** @type {HTMLButtonElement | null} */ (target.querySelector(BACK_BUTTON));
      if (back && !back.disabled) back.click();
      onOutsideTap();
      return;
    }
    if (target.closest?.(OPEN_MODAL) || target.closest?.(BOARD_CELL)) return;
    onOutsideTap();
  });
}
