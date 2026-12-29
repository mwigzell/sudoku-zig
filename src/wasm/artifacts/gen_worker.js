// gen_worker.js — puzzle generation in a Web Worker (same wasm + glue as the page).

import * as glue from "./glue.js";

/** @type {import("../types").GameApi | null} */
let game = null;

const CANCEL_URL = "/cancel";
const CANCEL_SET = "1";

/**
 * Whether the page cancelled the running task. This Worker is blocked inside one wasm call and cannot read
 * a message, so core's cancel poll asks the host synchronously (no SharedArrayBuffer in the Android WebView).
 */
function cancelRequested() {
  try {
    const request = new XMLHttpRequest();
    request.open("GET", CANCEL_URL, false);
    request.send();
    return request.responseText === CANCEL_SET;
  } catch (err) {
    self.postMessage({ type: "log", level: "warn", scope: "gen_worker", text: `cancel flag unreadable (${/** @type {Error} */ (err)?.message})` });
    return false;
  }
}

self.onmessage = async (event) => {
  const msg = event.data;
  if (msg?.type === "cancel") {
    game?.requestGenAbort?.();
    return;
  }
  if (msg?.type !== "run") return;

  try {
    if (!game) {
      game = await glue.loadArtifact(msg.wasmBytes, { cancelRequested });
      game.setLogListener((level, scope, text) => self.postMessage({ type: "log", level, scope, text }));
    }
    game.setGenProgressListener((/** @type {number} */ phase, /** @type {string} */ text) => {
      self.postMessage({ type: "progress", phase, text });
    });
    const result = game.generatePuzzle({ difficulty: msg.difficulty, logLevel: msg.logLevel });
    game.setGenProgressListener(null);
    if (result.error === "cancelled") {
      self.postMessage({ type: "cancelled" });
      return;
    }
    if (!result.ok) {
      self.postMessage({ type: "error", error: result.error ?? "generate failed" });
      return;
    }
    self.postMessage({ type: "done", line: result.line });
  } catch (err) {
    game?.setGenProgressListener(null);
    self.postMessage({ type: "error", error: /** @type {import("../types").ErrorLike} */ (err)?.message ?? String(err) });
  }
};
