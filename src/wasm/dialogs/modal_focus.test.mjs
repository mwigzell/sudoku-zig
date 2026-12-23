// modal_focus.test.mjs — a modal that opens takes focus and makes the page inert; closing returns focus.

import assert from "node:assert/strict";
import * as modalFocus from "./modal_focus.js";

/** A page fake: one background, one modal, and a focus that only lands on a visible control. */
function makePage() {
  /** @type {any} */
  const page = { activeElement: null };
  const control = (/** @type {string} */ name) => ({
    name,
    visible: true,
    focus() {
      if (this.visible) page.activeElement = this;
    },
  });
  page.opener = control("opener");
  page.menuToggle = control("menu-toggle");
  page.first = control("first");
  page.background = { inert: false };
  page.modal = {
    hidden: true,
    contains: (/** @type {unknown} */ el) => el === page.first,
    querySelector: () => page.first,
  };
  page.querySelector = (/** @type {string} */ sel) => {
    if (sel === '[aria-modal="true"]:not([hidden])') return page.modal.hidden ? null : page.modal;
    if (sel === "#app") return page.background;
    if (sel === "#menu-toggle") return page.menuToggle;
    return null;
  };
  page.querySelectorAll = () => [page.modal];
  page.addEventListener = () => {};
  page.second = control("second");
  page.third = control("third");
  page.modal.querySelectorAll = () => [page.first, page.second, page.third];
  page.opener.focus();
  return page;
}

{
  const page = makePage();
  const state = modalFocus.newModalFocusState();
  modalFocus.syncModalFocus(state, page);
  assert.equal(page.background.inert, false, "no modal open: the page is live");
  assert.equal(page.activeElement, page.opener, "no modal open: focus is not touched");

  page.modal.hidden = false;
  modalFocus.syncModalFocus(state, page);
  assert.equal(page.background.inert, true, "an open modal makes the page behind inert");
  assert.equal(page.activeElement, page.first, "focus moves to the dialog's first control");

  page.modal.hidden = true;
  modalFocus.syncModalFocus(state, page);
  assert.equal(page.background.inert, false);
  assert.equal(page.activeElement, page.opener, "closing returns focus to the opener");
}

{
  // A dialog that placed focus itself (the prompt dialog's default button) keeps it.
  const page = makePage();
  const state = modalFocus.newModalFocusState();
  page.modal.contains = () => true;
  const placed = { focus() { page.activeElement = placed; } };
  placed.focus();
  page.modal.hidden = false;
  modalFocus.syncModalFocus(state, page);
  assert.equal(page.activeElement, placed, "focus already inside is left alone");
}

{
  // The opener was a menu item that closed with its menu: focus falls back to the menu button.
  const page = makePage();
  const state = modalFocus.newModalFocusState();
  page.modal.hidden = false;
  modalFocus.syncModalFocus(state, page);
  page.opener.visible = false;
  page.modal.hidden = true;
  modalFocus.syncModalFocus(state, page);
  assert.equal(page.activeElement, page.menuToggle, "a hidden opener falls back to the menu button");
}

{
  // With no modal open the arrows are not ours: nothing is prevented and focus does not move.
  const page = makePage();
  let prevented = false;
  modalFocus.moveModalFocus(page, /** @type {any} */ ({ key: "ArrowDown", target: page.first, preventDefault: () => (prevented = true) }));
  assert.equal(prevented, false);
  assert.equal(page.activeElement, page.opener);
}

{
  // The same, with the real control as the target.
  const page = makePage();
  page.modal.hidden = false;
  const key = (/** @type {string} */ k, /** @type {any} */ target) => modalFocus.moveModalFocus(page, /** @type {any} */ ({ key: k, target, preventDefault() {} }));
  key("ArrowDown", page.first);
  assert.equal(page.activeElement, page.second, "down moves to the next control");
  key("ArrowRight", page.second);
  assert.equal(page.activeElement, page.third);
  key("ArrowDown", page.third);
  assert.equal(page.activeElement, page.third, "it stops at the last control");
  key("ArrowUp", page.third);
  key("ArrowLeft", page.second);
  assert.equal(page.activeElement, page.first, "up and left move back");
  key("ArrowUp", page.first);
  assert.equal(page.activeElement, page.first, "it stops at the first control");
  page.second.matches = () => true;
  page.first.focus();
  key("ArrowDown", page.second);
  assert.equal(page.activeElement, page.first, "a drop-down or text field keeps its arrows");
}

{
  // The wiring watches each modal's hidden attribute and syncs on every change.
  const page = makePage();
  /** @type {any[]} */
  const watched = [];
  let notify = () => {};
  class FakeObserver {
    constructor(/** @type {() => void} */ callback) {
      notify = callback;
    }
    observe(/** @type {unknown} */ node, /** @type {unknown} */ options) {
      watched.push([node, options]);
    }
  }
  modalFocus.wireModalFocus(page, /** @type {any} */ (FakeObserver));
  assert.deepEqual(watched, [[page.modal, { attributes: true, attributeFilter: ["hidden"] }]]);
  page.modal.hidden = false;
  notify();
  assert.equal(page.activeElement, page.first, "a change to hidden moves focus");
}

console.log("modal_focus.test.mjs OK");
