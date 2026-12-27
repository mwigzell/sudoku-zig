// gen_progress_rows_dom.test.mjs — render progressive row state into the generating modal.

import assert from "node:assert/strict";
import * as genProgressRows from "./gen_progress_rows.js";
import { genText } from "../test_support.mjs";

/** Stub DOM element implementing only what the progress rows touch. @returns {any} */
function makeElement(tag = "div") {
  const el = {
    tag,
    _children: [],
    className: "",
    textContent: "",
    hidden: false,
    style: { display: "none" },
    classList: {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
        el.className = [...this._set].join(" ");
      },
      remove(...names) {
        names.forEach((n) => this._set.delete(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
    appendChild(node) {
      el._children.push(node);
    },
    replaceChildren(...nodes) {
      el._children = nodes.length ? nodes : [];
    },
    querySelector(sel) {
      if (sel === `.${genProgressRows.GEN_PROGRESS_ATTEMPT_HINT_CLASS}`) {
        return el._children.find((c) => c.classList.contains(genProgressRows.GEN_PROGRESS_ATTEMPT_HINT_CLASS));
      }
      return undefined;
    },
    querySelectorAll(sel) {
      if (sel === `.${genProgressRows.GEN_PROGRESS_ROW_CLASS}`) {
        return el._children.filter((c) => c.classList.contains(genProgressRows.GEN_PROGRESS_ROW_CLASS));
      }
      return [];
    },
    insertBefore(node, ref) {
      const idx = ref ? el._children.indexOf(ref) : el._children.length;
      el._children.splice(idx >= 0 ? idx : el._children.length, 0, node);
    },
  };
  return el;
}

function makeCreateElement() {
  return (tag) => makeElement(tag);
}

{
  const container = makeElement();
  const createElement = makeCreateElement();
  const slots = genProgressRows.ensureProgressRowSlots(container, createElement);
  assert.equal(slots.length, genProgressRows.GEN_PROGRESS_DOM_ROW_COUNT);
  // The rows and the attempt hint.
  assert.equal(container._children.length, genProgressRows.GEN_PROGRESS_DOM_ROW_COUNT + 1);
  assert.ok(container.querySelector(`.${genProgressRows.GEN_PROGRESS_ATTEMPT_HINT_CLASS}`));
  const again = genProgressRows.ensureProgressRowSlots(container, createElement);
  assert.equal(again.length, genProgressRows.GEN_PROGRESS_DOM_ROW_COUNT);
  assert.equal(container._children.length, genProgressRows.GEN_PROGRESS_DOM_ROW_COUNT + 1);
}

{
  const container = makeElement();
  let state = genProgressRows.createGenProgressRowState();
  state = genProgressRows.applyGenProgressRowEvent(state, 0, "progress line 1");
  state = genProgressRows.applyGenProgressRowEvent(state, 2, "progress line 2");
  genProgressRows.renderGenProgressRows(container, state, makeCreateElement(), genText);
  const rows = container.querySelectorAll(`.${genProgressRows.GEN_PROGRESS_ROW_CLASS}`);
  assert.equal(rows[0].textContent, "progress line 1");
  assert.equal(rows[0].hidden, false);
  assert.equal(rows[1].textContent, "progress line 2");
  assert.equal(rows[1].hidden, false);
  assert.equal(rows[2].hidden, true);
  assert.equal(rows[3].hidden, true);
}

{
  const container = makeElement();
  const createElement = makeCreateElement();
  let state = genProgressRows.createGenProgressRowState();
  genProgressRows.setProgressRowsVisible(container, true);
  container.offsetHeight = 80;
  state = genProgressRows.applyGenProgressRowEvent(state, 3, "progress line 3");
  genProgressRows.renderGenProgressRows(container, state, createElement, genText);
  assert.equal(container.style.minHeight, "80px");
  container.offsetHeight = 40;
  state = genProgressRows.applyGenProgressRowEvent(state, 0, "progress line 1");
  genProgressRows.renderGenProgressRows(container, state, createElement, genText);
  assert.equal(container.style.minHeight, "80px", "the block never shrinks while it is shown");
  genProgressRows.setProgressRowsVisible(container, false);
  assert.equal(container.style.minHeight, "", "hiding releases the held height for the next generation");
}

{
  const container = makeElement();
  genProgressRows.setProgressRowsVisible(container, true);
  assert.equal(container.style.display, "block");
  genProgressRows.setProgressRowsVisible(container, false);
  assert.equal(container.style.display, "none");
}

{
  const container = makeElement();
  let state = genProgressRows.createGenProgressRowState();
  state = genProgressRows.applyGenProgressRowEvent(state, 0, "progress line 1");
  state = genProgressRows.applyGenProgressRowEvent(state, 2, "progress line 3");
  genProgressRows.renderGenProgressRows(container, state, makeCreateElement(), genText);
  const hint = container.querySelector(`.${genProgressRows.GEN_PROGRESS_ATTEMPT_HINT_CLASS}`);
  assert.ok(hint);
  assert.equal(hint.textContent, genText.fast_strip);
  assert.equal(hint.hidden, false);
  const rows = container.querySelectorAll(`.${genProgressRows.GEN_PROGRESS_ROW_CLASS}`);
  assert.equal(container._children.indexOf(hint), container._children.indexOf(rows[0]) + 1);
}
