// status_bar.test.mjs — status bar shows core's text and clears on an empty message.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as statusBar from "./status_bar.js";
import { asFake, coreText, fillText } from "./test_support.mjs";

{
  /** @type {HTMLElement} */
  const status = asFake({ textContent: fillText(coreText.SAVED_TO_FMT, "foo"), className: "" });
  statusBar.applyEventStatus(status, { ok: true, msg: null });
  assert.equal(status.textContent, "");

  statusBar.applyEventStatus(status, { ok: true, msg: fillText(coreText.OPENED_FMT, "bar") });
  assert.equal(status.textContent, fillText(coreText.OPENED_FMT, "bar"));
  assert.equal(status.className, "");
}

// ── a preserved status is not rewritten (a rewrite is what a screen reader announces again) ──
{
  let writes = 0;
  let text = "kept";
  /** @type {HTMLElement} */
  const status = asFake({
    className: "",
    get textContent() {
      return text;
    },
    set textContent(value) {
      writes += 1;
      text = value;
    },
  });
  statusBar.showStepStatus(status, { text: "kept", status_life: "preserve" });
  assert.equal(writes, 0);
  statusBar.showStepStatus(status, { text: "news" });
  assert.equal(writes, 1);
  assert.equal(status.textContent, "news");
  statusBar.showStepStatus(status, { text: null, status_life: "set" });
  assert.equal(status.textContent, "");
}

// ── the same message twice in a row is written twice, so the live region announces it each time ──
{
  let writes = 0;
  /** @type {HTMLElement} */
  const status = asFake({
    className: "",
    set textContent(_value) {
      writes += 1;
    },
  });
  statusBar.showStepStatus(status, { text: "E5 takes 5.", status_life: "set" });
  statusBar.showStepStatus(status, { text: "E5 takes 5.", status_life: "set" });
  assert.equal(writes, 2);
}

// ── overflow: `data-more` while text is hidden below; a new message starts from its first line ──
{
  const handlers = {};
  let observed;
  const win = {
    addEventListener(type, fn) {
      handlers[`win:${type}`] = fn;
    },
    MutationObserver: class {
      constructor(fn) {
        observed = fn;
      }
      observe() {}
    },
  };
  /** @type {any} */
  const status = asFake({
    dataset: {},
    scrollTop: 0,
    clientHeight: 20,
    scrollHeight: 20,
    addEventListener(type, fn) {
      handlers[type] = fn;
    },
  });
  statusBar.wireStatusOverflow(status, asFake(win));
  assert.equal(status.dataset.more, "false", "one line: nothing hidden");

  status.scrollHeight = 60;
  status.scrollTop = 25;
  observed();
  assert.equal(status.scrollTop, 0, "a new message is shown from its first line");
  assert.equal(status.dataset.more, "true", "a longer message shows the fade");

  status.scrollTop = 40;
  handlers.scroll();
  assert.equal(status.dataset.more, "false", "scrolled to the end: the fade goes");

  status.scrollTop = 10;
  handlers["win:resize"]();
  assert.equal(status.dataset.more, "true");
}

// ── the bar is a Tab stop, so a keyboard or screen-reader player can go back and read the message ──
{
  const html = readFileSync(new URL("./artifacts/page.html", import.meta.url), "utf8");
  const tag = html.match(/<div id="status-bar"[^>]*>/)?.[0];
  assert.ok(tag, "page.html has the status bar");
  assert.match(tag, /tabindex="0"/);
  assert.match(tag, /role="status"/);
}

console.log("status_bar.test.mjs OK");
