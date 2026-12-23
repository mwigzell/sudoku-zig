// modal_focus.js — the page's one focus rule for every open `aria-modal` dialog: the page behind goes
// inert, focus moves into the dialog, and focus returns to where it came from when the dialog closes.

/** An open modal dialog. */
const OPEN_MODAL = '[aria-modal="true"]:not([hidden])';
/** Every modal, open or not: each one's `hidden` attribute is watched. */
const ANY_MODAL = '[aria-modal="true"]';
/** The page behind the dialogs; it is made inert while one is open. */
const BACKGROUND = "#app";
/** A control the player can Tab to. */
const FOCUSABLE = "button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled])";
/** Where focus lands when the control that opened a dialog is gone (a menu item closes with its menu). */
const FALLBACK_FOCUS = "#menu-toggle";

/**
 * What the seam remembers between two syncs.
 * @typedef {{ modal: Element | null, opener: HTMLElement | null }} ModalFocusState
 */

/** @returns {ModalFocusState} nothing open, nothing remembered */
export function newModalFocusState() {
  return { modal: null, opener: null };
}

/**
 * Bring focus and inertness in line with which modal is open now. A modal that opens takes focus unless
 * the dialog already placed it inside (the prompt dialog focuses its default button); one that closes
 * gives focus back to the control that opened it.
 * @param {ModalFocusState} state
 * @param {Document} root
 */
export function syncModalFocus(state, root) {
  const open = root.querySelector(OPEN_MODAL);
  const background = /** @type {HTMLElement | null} */ (root.querySelector(BACKGROUND));
  if (open) return enter(state, root, background, open);
  if (state.modal) leave(state, root, background);
}

/**
 * @param {ModalFocusState} state
 * @param {Document} root
 * @param {HTMLElement | null} background
 * @param {Element} open
 */
function enter(state, root, background, open) {
  if (!state.modal) state.opener = /** @type {HTMLElement | null} */ (root.activeElement);
  state.modal = open;
  if (background) background.inert = true;
  if (open.contains(root.activeElement)) return;
  /** @type {HTMLElement | null} */ (open.querySelector(FOCUSABLE))?.focus();
}

/**
 * @param {ModalFocusState} state
 * @param {Document} root
 * @param {HTMLElement | null} background
 */
function leave(state, root, background) {
  if (background) background.inert = false;
  const opener = state.opener;
  state.modal = null;
  state.opener = null;
  opener?.focus();
  // A control inside a closed menu cannot take focus; the menu button is the nearest place.
  if (!opener || root.activeElement !== opener) /** @type {HTMLElement | null} */ (root.querySelector(FALLBACK_FOCUS))?.focus();
}

/**
 * Watch every modal's `hidden` attribute and keep focus in step with it.
 * @param {Document} root
 * @param {typeof MutationObserver} [Observer] injected by tests
 */
export function wireModalFocus(root, Observer = globalThis.MutationObserver) {
  const state = newModalFocusState();
  const observer = new Observer(() => syncModalFocus(state, root));
  for (const modal of root.querySelectorAll(ANY_MODAL)) {
    observer.observe(modal, { attributes: true, attributeFilter: ["hidden"] });
  }
}
