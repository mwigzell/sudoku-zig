// backdrop.test.mjs — a backdrop tap presses the open modal's `[data-back]` button; a tap inside does not.

import assert from "node:assert/strict";
import * as backdrop from "./backdrop.js";
import { asFake } from "../test_support.mjs";

/** A modal box with an optional `[data-back]` button; counts its presses. */
function modal({ back = true, disabled = false } = {}) {
  const button = { disabled, presses: 0, click() { this.presses++; } };
  const inner = { matches: () => false };
  const el = {
    matches: (selector) => selector.includes("aria-modal"),
    querySelector: (selector) => (back && selector === "[data-back]" ? button : null),
  };
  return { el, inner, button };
}

/** A root that keeps the click listener the module wires; `outside` counts the outside taps reported. */
function wire() {
  const root = {
    listener: null,
    capture: false,
    outside: 0,
    addEventListener(type, fn, capture) {
      if (type !== "click") return;
      this.listener = fn;
      this.capture = capture === true;
    },
  };
  backdrop.wireBackdrop(asFake(root), () => { root.outside++; });
  return root;
}

/** A tap target that is not a modal; `inside` names the container it sits in, if any. */
function tapTarget(inside = null) {
  return { matches: () => false, closest: (selector) => (selector === inside ? {} : null) };
}

{
  // A cell tap redraws the board before the click bubbles, so the listener must see the tap in the capture phase.
  assert.equal(wire().capture, true, "the outside-tap listener runs in the capture phase");
}

for (const name of ["Settings", "About", "New-difficulty", "prompt with dismiss", "Help viewer"]) {
  const root = wire();
  const m = modal();
  root.listener({ target: m.el });
  assert.equal(m.button.presses, 1, `${name}: a backdrop tap presses data-back`);
}

{
  const root = wire();
  const m = modal();
  root.listener({ target: m.inner });
  assert.equal(m.button.presses, 0, "a tap inside the box does nothing");
}

{
  const root = wire();
  const m = modal({ back: false });
  root.listener({ target: m.el });
  assert.equal(m.button.presses, 0, "Unsaved game: no data-back, stays open");
}

{
  const root = wire();
  const m = modal({ disabled: true });
  root.listener({ target: m.el });
  assert.equal(m.button.presses, 0, "Generating with Cancel disabled stays open");
}

{
  const root = wire();
  root.listener({ target: modal().el });
  assert.equal(root.outside, 1, "a modal backdrop tap is an outside tap too");
}

{
  const root = wire();
  root.listener({ target: tapTarget() });
  assert.equal(root.outside, 1, "a tap on the page backdrop is an outside tap");
}

{
  const root = wire();
  root.listener({ target: tapTarget('[aria-modal="true"]:not([hidden])') });
  root.listener({ target: tapTarget("[data-row][data-col]") });
  assert.equal(root.outside, 0, "a tap inside a dialog box or on a board cell is not an outside tap");
}

{
  const root = wire();
  const control = { matches: () => false, closest: (selector) => (selector.includes("button") ? {} : null) };
  root.listener({ target: control });
  assert.equal(root.outside, 0, "a tap on a control (pad button, menu item) is not an outside tap");
}
