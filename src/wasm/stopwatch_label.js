// The stopwatch time in the menubar, beside the file label: it draws core's text and nothing else.
// Core owns the clock, the format and the pause rules; the page asks once a second and forwards lifecycle.

/** Element id of the time button; clicking it sends core's `time` command. */
export const STOPWATCH_ID = "stopwatch-desktop";
/** How often the page asks core for the stopwatch text. */
export const TICK_MS = 1000;

/**
 * Draw core's stopwatch label; a game that has not started playing has none.
 * @param {import("./types").StopwatchView | null | undefined} stopwatch
 * @param {Document} [root]
 */
export function showStopwatch(stopwatch, root = globalThis.document) {
  if (!root || typeof root.getElementById !== "function") return;
  const button = root.getElementById(STOPWATCH_ID);
  if (!button) return;
  const text = stopwatch?.label ?? "";
  // The slot is not a live region: a screen reader would otherwise speak every second.
  if (button.textContent !== text) button.textContent = text;
  button.hidden = text === "";
}

/**
 * Read the stopwatch from core every second and draw it; no board is built for the read.
 * @param {import("./types").GameApi} game
 * @param {Document} [root]
 * @returns {() => void} stops the tick
 */
export function startTick(game, root = globalThis.document) {
  const id = setInterval(() => showStopwatch(game.getStopwatch(), root), TICK_MS);
  return () => clearInterval(id);
}

/**
 * Pause the stopwatch when the page is hidden; showing the page again does nothing, the Time dialog waits for Play.
 * @param {Document} root
 * @param {(payload: import("./types").ExecAction) => Promise<unknown> | unknown} send runs one command through the page's flow
 */
export function wirePauseWhenHidden(root, send) {
  root.addEventListener?.("visibilitychange", () => {
    if (root.hidden) void send({ action: "stopwatch", state: "pause" });
  });
}
