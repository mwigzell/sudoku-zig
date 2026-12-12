// title_fit.test.mjs — the title scale is the largest step that leaves the row inside the page.

import assert from "node:assert/strict";
import { test } from "node:test";
import { findTitleScale, MIN_TITLE_SCALE } from "./title_fit.js";

test("a row that fits keeps full size", () => {
  assert.equal(findTitleScale(() => -10), 1);
});

test("a row too wide shrinks to the first step that fits", () => {
  // 100px of text at full size: it runs 24px past the edge, and every 5% of scale gives back 5px.
  // At 0.8 it is still 4px over; 0.75 is the first scale inside the page.
  const overflowAt = (scale) => 24 - (1 - scale) * 100;
  assert.equal(findTitleScale(overflowAt), 0.75);
});

test("a row that never fits stops at the floor", () => {
  assert.equal(findTitleScale(() => 500), MIN_TITLE_SCALE);
});
