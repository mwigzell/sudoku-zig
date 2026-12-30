// second_tick.js — the page's one once-a-second beat. Everything that shows a changing clock (the menubar's
// stopwatch label, an open dialog's text) subscribes here, so they refresh in the same instant and never lag
// one another.

/** How often the page's beat fires: the stopwatch counts seconds. */
export const TICK_MS = 1000;

/**
 * A beat that fires every `tickMs` while anything is subscribed, in subscription order.
 * @param {number} tickMs
 * @returns {(fn: () => void) => () => void} subscribe; the returned function unsubscribes
 */
export function createTicker(tickMs) {
  /** @type {Set<() => void>} */
  const subscribers = new Set();
  /** @type {ReturnType<typeof setInterval> | null} */
  let id = null;
  return (fn) => {
    subscribers.add(fn);
    if (id === null) id = setInterval(() => subscribers.forEach((each) => each()), tickMs);
    return () => {
      subscribers.delete(fn);
      if (subscribers.size === 0 && id !== null) {
        clearInterval(id);
        id = null;
      }
    };
  };
}

/** Subscribe to the page's one-second beat. */
export const onSecond = createTicker(TICK_MS);
