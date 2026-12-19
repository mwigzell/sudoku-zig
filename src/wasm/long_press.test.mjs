// long_press.test.mjs — a long press fires once at the threshold; moving off or releasing early cancels; its release is swallowed.

import assert from "node:assert/strict";
import * as longPress from "./long_press.js";
import { asFake } from "./test_support.mjs";

/** A play grid that keeps its listeners and a document that says which cell is under the finger. */
function fixture() {
  const listeners = {};
  const cellUnderFinger = { current: { row: 2, col: 3 } };
  const playEl = {
    addEventListener: (type, fn) => (listeners[type] = fn),
    ownerDocument: { elementFromPoint: () => cellUnderFinger.current },
  };
  const timers = [];
  const fired = [];
  const press = longPress.wireLongPress(asFake(playEl), {
    cellFromElement: (el) => asFake(el),
    onLongPress: (cell) => fired.push(cell),
    setTimer: (fn, ms) => asFake(timers.push({ fn, ms, cleared: false }) - 1),
    clearTimer: (id) => (timers[asFake(id)].cleared = true),
  });
  const down = (cell = { row: 2, col: 3 }) => listeners.pointerdown({ target: cell });
  const run = () => timers.filter((t) => !t.cleared).forEach((t) => t.fn());
  return { listeners, cellUnderFinger, timers, fired, press, down, run };
}

{
  const f = fixture();
  f.down();
  assert.equal(f.timers[0].ms, longPress.LONG_PRESS_MS, "the timer runs from pointerdown for the threshold");
  assert.deepEqual(f.fired, [], "nothing fires before the threshold");
  f.run();
  assert.deepEqual(f.fired, [{ row: 2, col: 3 }], "it fires at the threshold with the pressed cell");
  f.listeners.pointerup({});
  assert.equal(f.press.consumeFired(), true, "the release that follows is swallowed");
  assert.equal(f.press.consumeFired(), false, "and only once");
}

{
  const f = fixture();
  f.down();
  f.listeners.pointerup({});
  f.run();
  assert.deepEqual(f.fired, [], "a release before the threshold cancels it");
  assert.equal(f.press.consumeFired(), false, "and that release is an ordinary tap");
}

{
  const f = fixture();
  f.down();
  f.cellUnderFinger.current = { row: 2, col: 4 };
  f.listeners.pointermove({ clientX: 1, clientY: 1 });
  f.run();
  assert.deepEqual(f.fired, [], "moving off the cell before the threshold cancels it");
}

{
  const f = fixture();
  f.down();
  f.listeners.pointermove({ clientX: 1, clientY: 1 });
  f.run();
  assert.equal(f.fired.length, 1, "moving within the cell does not cancel it");
}

{
  const f = fixture();
  f.down(null);
  assert.equal(f.timers.length, 0, "a press off the cells starts no timer");
}

{
  const f = fixture();
  let prevented = false;
  f.listeners.contextmenu({ preventDefault: () => (prevented = true) });
  assert.ok(prevented, "the WebView's context menu is suppressed");
}
