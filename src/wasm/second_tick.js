// second_tick.js — the page's one once-a-second beat. Everything that shows a changing clock (the menubar's
// stopwatch label, an open dialog's text) subscribes here, so they refresh in the same instant and never lag
// one another.

/** How often the page's beat fires: the stopwatch counts seconds. */
export const TICK_MS = 1000;

/**
 * The beat: subscribe with a function (the returned function unsubscribes); `idle` stops the interval while
 * subscribers stay subscribed, and `wake` starts it again and fires the subscribers once so they redraw at once.
 * @typedef {((fn: () => void) => () => void) & { idle: () => void, wake: () => void }} Ticker
 */

/**
 * A beat that fires every `tickMs` while anything is subscribed and it is not idle, in subscription order.
 * @param {number} tickMs
 * @returns {Ticker}
 */
export function createTicker(tickMs) {
  /** @type {Set<() => void>} */
  const subscribers = new Set();
  /** @type {ReturnType<typeof setInterval> | null} */
  let id = null;
  let idle = false;
  const fire = () => subscribers.forEach((each) => each());
  const subscribe = (/** @type {() => void} */ fn) => {
    subscribers.add(fn);
    if (id === null && !idle) id = setInterval(fire, tickMs);
    return () => {
      subscribers.delete(fn);
      if (subscribers.size === 0 && id !== null) {
        clearInterval(id);
        id = null;
      }
    };
  };
  // Idle holds the interval off, whoever subscribes, until wake; the app does no work while it is off screen.
  const stopInterval = () => {
    idle = true;
    if (id !== null) clearInterval(id);
    id = null;
  };
  const wake = () => {
    idle = false;
    if (subscribers.size === 0) return;
    if (id === null) id = setInterval(fire, tickMs);
    fire();
  };
  return Object.assign(subscribe, { idle: stopInterval, wake });
}

/** Subscribe to the page's one-second beat. */
export const onSecond = createTicker(TICK_MS);
