// generating.js — blocking “Generating…” modal; user dismisses via Continue when ready.

import * as clientLog from "../client_log.js";
import * as genProgressRows from "../gen/gen_progress_rows.js";

/** Let the browser paint modal open/close before sync wasm work blocks the main thread. */
function waitForDialogPaint() {
  if (typeof requestAnimationFrame !== "function") return Promise.resolve();
  return new Promise((resolve) => {
    requestAnimationFrame(() => requestAnimationFrame(resolve));
  });
}

/**
 * Wire the dialog's buttons; all grey until core's offer lights them (`showOffer`).
 * `genText` is core's dialog text (`game.getGenText()`); `createElement` defaults to the page's `document`.
 * @param {{ genText: import("../types").GenText, el: HTMLElement, titleEl: HTMLElement, continueBtn: HTMLButtonElement, cancelBtn: HTMLButtonElement, retryBtn?: HTMLButtonElement, spinnerEl: HTMLElement, msgEl: HTMLElement, progressRowsEl: HTMLElement, createElement?: (tag: string) => HTMLElement }} elements
 */
export function wireGeneratingModal({
  genText,
  el,
  titleEl,
  continueBtn,
  cancelBtn,
  retryBtn,
  spinnerEl,
  msgEl,
  progressRowsEl,
  createElement,
}) {
  /** Which button ended the wait for the player's answer. @typedef {"cancel" | "continue" | "retry"} Choice */
  /** @type {((choice: Choice) => void) | null} */
  let continueResolve = null;
  /** @type {(() => void) | null} */
  let cancelHandler = null;
  let progressRowState = genProgressRows.createGenProgressRowState();
  /** @type {import("../types").CreateElement | null} */
  const mkEl =
    createElement ??
    (typeof document !== "undefined" ? (tag) => document.createElement(tag) : null);

  let spinning = false;

  /** Show or hide the spinner; logs once per change, not per call. @param {boolean} visible */
  const showSpinner = (visible) => {
    if (spinnerEl) spinnerEl.hidden = !visible;
    if (visible === spinning) return;
    spinning = visible;
    clientLog.clientLog("generating", "info", visible ? "spinner_start" : "spinner_stop");
  };

  /** @param {string} text */
  const setMessage = (text) => {
    if (msgEl) msgEl.textContent = text;
  };

  if (titleEl) titleEl.textContent = genText.title;

  /** @param {boolean} disabled */
  const setButtonsDisabled = (disabled) => {
    continueBtn.disabled = disabled;
    if (cancelBtn) cancelBtn.disabled = disabled;
    if (retryBtn) retryBtn.disabled = disabled;
  };

  /** Answer the pending wait with the button the player pressed. @param {Choice} choice */
  const answer = (choice) => {
    if (!continueResolve) return;
    continueResolve(choice);
    continueResolve = null;
  };

  continueBtn.addEventListener("click", () => {
    if (!continueBtn.disabled) answer("continue");
  });

  retryBtn?.addEventListener("click", () => {
    if (!retryBtn.disabled) answer("retry");
  });

  // While generating the handler stops the worker; once a puzzle is offered Cancel answers core instead.
  cancelBtn?.addEventListener("click", () => {
    if (cancelBtn.disabled) return;
    if (cancelHandler) cancelHandler();
    else answer("cancel");
  });

  return {
    el,
    continueBtn,
    cancelBtn,
    open() {
      el.hidden = false;
      setButtonsDisabled(true);
      if (cancelBtn) cancelBtn.disabled = false;
      continueBtn.disabled = true;
      showSpinner(true);
      setMessage(genText.busy);
      if (progressRowsEl && mkEl) {
        progressRowState = genProgressRows.createGenProgressRowState();
        genProgressRows.renderGenProgressRows(progressRowsEl, progressRowState, mkEl, genText);
        genProgressRows.setProgressRowsVisible(progressRowsEl, true);
      }
    },
    close() {
      el.hidden = true;
      cancelHandler = null;
      setButtonsDisabled(true);
      showSpinner(false);
      setMessage(genText.busy);
      if (progressRowsEl && mkEl) {
        genProgressRows.setProgressRowsVisible(progressRowsEl, false);
        progressRowState = genProgressRows.createGenProgressRowState();
        genProgressRows.renderGenProgressRows(progressRowsEl, progressRowState, mkEl, genText);
      }
    },
    /** The puzzle is ready: stop the spinner and say so; the buttons stay grey until core's offer names which are lit. @param {boolean} ready */
    setReady(ready) {
      setButtonsDisabled(true);
      if (ready) {
        showSpinner(false);
        setMessage(genText.done);
      }
    },
    /** Light the buttons core enabled on its `generated_ready` step; a button is matched by its label. @param {string[]} enabled */
    showOffer(enabled) {
      const lit = (/** @type {HTMLButtonElement | undefined} */ btn) => {
        if (btn) btn.disabled = !enabled.includes((btn.textContent ?? "").trim());
      };
      lit(cancelBtn);
      lit(retryBtn);
      lit(continueBtn);
    },
    setCancelling() {
      setButtonsDisabled(true);
      showSpinner(false);
      setMessage(genText.cancelling);
      if (progressRowsEl) genProgressRows.setProgressRowsVisible(progressRowsEl, false);
    },
    /** @param {import("../types").GenProgressRowState} state */
    renderProgressRows(state) {
      if (!progressRowsEl || !mkEl) return;
      progressRowState = state;
      genProgressRows.renderGenProgressRows(progressRowsEl, progressRowState, mkEl, genText);
    },
    /** @param {(() => void) | null | undefined} fn */
    setCancelHandler(fn) {
      cancelHandler = fn ?? null;
    },
    /** Resolves with the button the player pressed once generation succeeded. @returns {Promise<Choice>} */
    waitForContinue() {
      return new Promise((resolve) => {
        continueResolve = resolve;
      });
    },
  };
}

/**
 * Open modal, run gen task. On success the modal stays open, buttons grey until core's `generated_ready`
 * step lights them (`showOffer`); on cancel or failure it closes.
 * @param {import("../types").GeneratingModal} modal
 * @param {(cancelRef: import("../types").CancelRef) => Promise<import("../types").GenerateResult>} task
 * @returns {Promise<import("../types").GenerateResult>}
 */
export async function runWithGeneratingDialog(modal, task) {
  modal.open();
  /** @type {import("../types").CancelRef} */
  const cancelRef = { fn: null };
  modal.setCancelHandler(() => {
    modal.setCancelling();
    cancelRef.fn?.();
  });
  await waitForDialogPaint();
  const result = await task(cancelRef);
  modal.setCancelHandler(null);
  if (!result.ok && /** @type {{ cancelled?: boolean }} */ (result).cancelled) {
    modal.close();
    return result;
  }
  if (!result.ok) {
    modal.close();
    return result;
  }
  modal.setReady(true);
  return result;
}
