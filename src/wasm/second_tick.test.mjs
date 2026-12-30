// second_tick.test.mjs — subscribers share one beat and stop it when the last leaves.

import assert from "node:assert/strict";
import { test } from "node:test";
import * as secondTick from "./second_tick.js";

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

test("subscribers fire together on one beat, in subscription order", async () => {
  const onBeat = secondTick.createTicker(10);
  const seen = [];
  const stopA = onBeat(() => seen.push("a"));
  const stopB = onBeat(() => seen.push("b"));
  await wait(35);
  stopA();
  stopB();
  assert.ok(seen.length >= 4);
  assert.deepEqual(seen.slice(0, 2), ["a", "b"]);
  for (let i = 0; i + 1 < seen.length; i += 2) assert.deepEqual(seen.slice(i, i + 2), ["a", "b"]);
});

test("the beat stops when the last subscriber leaves, and a later one restarts it", async () => {
  const onBeat = secondTick.createTicker(10);
  let fired = 0;
  onBeat(() => fired++)();
  await wait(30);
  assert.equal(fired, 0);
  const stop = onBeat(() => fired++);
  await wait(35);
  stop();
  assert.ok(fired >= 2);
});
