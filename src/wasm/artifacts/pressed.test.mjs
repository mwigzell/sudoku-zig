// pressed.test.mjs — a pad key paints a distinct background while pressed, in both themes; a cell does not.
// Boots headless Chromium over CDP against the real page and forces `:active` on the element.

import assert from "node:assert/strict";
import { evaluate, openShell, startSession } from "./shell_fit/browser.mjs";
import { PORTRAIT_FLOOR } from "./shell_fit/viewports.mjs";

const THEMES = ["dark", "light"];

/** Selectors of the elements under test: an enabled key, a disabled key, a cell. */
const KEY = '[data-pad-command="auto_pencil"]';
const DISABLED_KEY = '[data-pad-command="undo"]';
const CELL = '#board [role="gridcell"]';

const { url, cdp, close } = await startSession();

/**
 * Computed background of the first match of a selector.
 * @param {string} selector element to read
 * @returns {Promise<string>} computed background colour
 */
function resting(selector) {
  return evaluate(cdp, `getComputedStyle(document.querySelector(${JSON.stringify(selector)})).backgroundColor`);
}

/**
 * Background of the first match of a selector while the pointer is down on it: `:active` is forced, read, then released.
 * @param {string} selector element to press
 * @returns {Promise<string>} computed background colour while pressed
 */
async function held(selector) {
  const { root } = await cdp.send("DOM.getDocument", { depth: 0 });
  const { nodeId } = await cdp.send("DOM.querySelector", { nodeId: root.nodeId, selector });
  await cdp.send("CSS.forcePseudoState", { nodeId, forcedPseudoClasses: ["active"] });
  const colour = await resting(selector);
  await cdp.send("CSS.forcePseudoState", { nodeId, forcedPseudoClasses: [] });
  return colour;
}

try {
  await openShell(cdp, url, PORTRAIT_FLOOR);
  await cdp.send("DOM.enable");
  await cdp.send("CSS.enable");
  for (const theme of THEMES) {
    await evaluate(cdp, `document.documentElement.dataset.theme = ${JSON.stringify(theme)}; true`);
    const keyBase = await resting(KEY);
    const cellBase = await resting(CELL);
    assert.notEqual(await held(KEY), keyBase, `${theme}: a pressed key looks unpressed`);
    // Cells are not buttons: pressing one changes nothing until core selects it.
    assert.equal(await held(CELL), cellBase, `${theme}: a pressed cell shows a pressed look`);
    assert.equal(await resting(KEY), keyBase, `${theme}: a key keeps its pressed look after release`);

    const disabledBase = await resting(DISABLED_KEY);
    assert.equal(await held(DISABLED_KEY), disabledBase, `${theme}: a disabled key shows a pressed look`);
  }
} finally {
  close();
}

console.log("pressed.test.mjs OK");
