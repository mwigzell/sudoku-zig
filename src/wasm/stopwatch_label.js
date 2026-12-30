// The stopwatch time in the menubar, beside the file label: it draws core's text and nothing else.
// Core owns the clock, the format and the pause rules; the page asks once a second, on the shared beat.

import * as secondTick from "./second_tick.js";

/** Element id of the time text. */
export const STOPWATCH_ID = "stopwatch-desktop";
/** Element id of the pause button beside the time; the file menu wiring sends core's pause on its click. */
export const PAUSE_ID = "stopwatch-pause";
const SVG_NS = "http://www.w3.org/2000/svg";

/**
 * Draw core's stopwatch label; a game that has not started playing has none.
 * @param {import("./types").StopwatchView | null | undefined} stopwatch
 * @param {Document} [root]
 */
export function showStopwatch(stopwatch, root = globalThis.document) {
  if (!root || typeof root.getElementById !== "function") return;
  const label = root.getElementById(STOPWATCH_ID);
  if (label) {
    const text = stopwatch?.label ?? "";
    // The slot is not a live region: a screen reader would otherwise speak every second.
    if (label.textContent !== text) label.textContent = text;
    label.hidden = text === "";
  }
  showPause(stopwatch, root);
}

/**
 * Draw the pause button: core's shape and name, there only while the stopwatch counts.
 * @param {import("./types").StopwatchView | null | undefined} stopwatch
 * @param {Document} root
 */
function showPause(stopwatch, root) {
  const button = root.getElementById(PAUSE_ID);
  if (!button) return;
  const counting = stopwatch?.phase === "running";
  button.hidden = !counting;
  if (!counting || !stopwatch) return;
  const path = button.querySelector("path");
  if (path?.getAttribute("d") !== stopwatch.pause_icon) path?.setAttribute("d", stopwatch.pause_icon);
  button.setAttribute("aria-label", stopwatch.pause_label);
  button.title = stopwatch.pause_label;
}

/**
 * Read the stopwatch from core every second and draw it; no board is built for the read.
 * @param {import("./types").GameApi} game
 * @param {Document} [root]
 * @returns {() => void} stops the tick
 */
export function startTick(game, root = globalThis.document) {
  return secondTick.onSecond(() => showStopwatch(game.getStopwatch(), root));
}
