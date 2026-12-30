// dialog_feed.test.mjs — the feed reads core's text when its source fires and hands it to the dialog.

import assert from "node:assert/strict";
import { test } from "node:test";
import * as dialogFeed from "./dialog_feed.js";
import * as secondTick from "../second_tick.js";

test("a refresh gives the dialog the text core answered", () => {
  const shown = [];
  const refresh = dialogFeed.createFeed(() => ({ text: "00:05" }), (text) => shown.push(text));
  refresh();
  refresh();
  assert.deepEqual(shown, ["00:05", "00:05"]);
});

test("a refresh leaves the dialog alone when core has no text", () => {
  const shown = [];
  dialogFeed.createFeed(() => null, (text) => shown.push(text))();
  assert.deepEqual(shown, []);
});

test("the timer source rides the page's shared beat", async () => {
  let beats = 0;
  const stopLabel = secondTick.onSecond(() => beats++);
  let fed = 0;
  const stopFeed = dialogFeed.timerSource(() => fed++);
  await new Promise((resolve) => setTimeout(resolve, secondTick.TICK_MS + 200));
  stopFeed();
  stopLabel();
  assert.equal(fed, beats, "the feed fires exactly when the label's beat does");
  assert.ok(fed >= 1);
});
