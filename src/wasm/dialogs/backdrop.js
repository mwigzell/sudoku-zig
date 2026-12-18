// backdrop.js — one rule for every modal: a tap on the backdrop presses the dialog's `[data-back]` button,
// as Android's Back does (android_bridge.js).

/** An open modal; its own box is the backdrop around the dialog content. */
const OPEN_MODAL = '[aria-modal="true"]:not([hidden])';
/** The button inside a modal that dismisses it: its Close, OK or Cancel. */
const BACK_BUTTON = "[data-back]";

/**
 * Wire the single backdrop listener. A modal with no `data-back` button, or a disabled one, stays open.
 * @param {Document} root
 */
export function wireBackdrop(root) {
  root.addEventListener("click", (/** @type {MouseEvent} */ event) => {
    const target = /** @type {Element | null} */ (event.target);
    if (typeof target?.matches !== "function" || !target.matches(OPEN_MODAL)) return;
    const back = /** @type {HTMLButtonElement | null} */ (target.querySelector(BACK_BUTTON));
    if (back && !back.disabled) back.click();
  });
}
