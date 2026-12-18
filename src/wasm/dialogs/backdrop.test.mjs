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

/** A root that keeps the click listener the module wires. */
function wire() {
  const root = { listener: null, addEventListener(type, fn) { if (type === "click") this.listener = fn; } };
  backdrop.wireBackdrop(asFake(root));
  return root;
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
