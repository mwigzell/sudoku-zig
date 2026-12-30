// prompt_dialog.js — the one dialog for core's `prompt_message` step on web and Android: the gator with
// the type's badge, title, text and core's buttons; the answer is the index of the button pressed.

import * as dialogFeed from "./dialog_feed.js";

/** @typedef {import("../types").PromptContent} PromptStep */
/** @typedef {import("../types").PromptDialog} PromptDialog */
/** @typedef {import("../types").PromptDialogElements} PromptDialogElements */

/** The mark in each type's badge; the page colours and shapes the badge by `data-type`. */
export const TYPE_BADGES = Object.freeze({ information: "i", warning: "!", error: "✖" });
/** Id prefix of the n-th button, left to right. */
export const BUTTON_ID_PREFIX = "prompt-dialog-button-";
/** Class of the default (rightmost) button. */
export const DEFAULT_BUTTON_CLASS = "prompt-default";
/** Class of a button drawn as core's shape instead of its label. */
export const ICON_BUTTON_CLASS = "prompt-icon";
const SVG_NS = "http://www.w3.org/2000/svg";
/** The box core's shapes are drawn in. */
const ICON_VIEW_BOX = "0 0 24 24";

/**
 * A button's shape as an svg: core's path, filled with the text colour.
 * @param {Document} doc
 * @param {string} path core's SVG path in a 24 x 24 box
 */
function iconSvg(doc, path) {
  const svg = doc.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", ICON_VIEW_BOX);
  svg.setAttribute("aria-hidden", "true");
  const shape = doc.createElementNS(SVG_NS, "path");
  shape.setAttribute("d", path);
  svg.append(shape);
  return svg;
}

/**
 * Wire the dialog.
 * @param {PromptDialogElements} els
 * @returns {PromptDialog}
 */
export function wirePromptDialog({ el, badgeEl, titleEl, textEl, buttonsEl, doc, readText }) {
  /** Stops the feed that keeps a live dialog's text current. */
  let stopFeed = () => {};
  /** @type {{ step: PromptStep, resolve: (index: number) => void } | null} */
  let open = null;

  /** @param {number} index */
  const answer = (index) => {
    if (!open) return;
    const { resolve } = open;
    open = null;
    stopFeed();
    el.hidden = true;
    buttonsEl.replaceChildren();
    resolve(index);
  };

  const dismiss = () => {
    if (open && open.step.dismiss != null) answer(open.step.dismiss);
  };

  el.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    event.stopPropagation();
    event.preventDefault();
    dismiss();
  });

  return {
    show(step) {
      return new Promise((resolve) => {
        open = { step, resolve };
        el.dataset.type = step.type;
        badgeEl.textContent = TYPE_BADGES[step.type] ?? "";
        titleEl.textContent = step.title;
        textEl.textContent = step.text;
        // A live or shaped dialog is the Time dialog's face: the text large, the toggle a large shape.
        if (step.live || step.icons?.length) el.dataset.large = "";
        else delete el.dataset.large;
        stopFeed();
        if (step.live && readText) {
          const feed = dialogFeed.createFeed(readText, (text) => (textEl.textContent = text));
          stopFeed = dialogFeed.timerSource(feed);
        }
        const buttons = step.buttons.map((label, index) => {
          const button = doc.createElement("button");
          button.type = "button";
          button.id = `${BUTTON_ID_PREFIX}${index}`;
          const shape = step.icons?.[index];
          const classes = index === step.default ? [DEFAULT_BUTTON_CLASS] : [];
          if (shape) {
            // The label stays as the name a screen reader and a tooltip give the shape.
            classes.push(ICON_BUTTON_CLASS);
            button.setAttribute("aria-label", label);
            button.title = label;
            button.append(iconSvg(doc, shape));
          } else {
            button.textContent = label;
          }
          button.className = classes.join(" ");
          // The button Android's Back presses, the one the player gets by dismissing the dialog.
          if (index === step.dismiss) button.dataset.back = "";
          button.addEventListener("click", () => answer(index));
          return button;
        });
        buttonsEl.replaceChildren(...buttons);
        el.hidden = false;
        buttons[step.default]?.focus();
      });
    },
    dismiss,
  };
}
