// dialog_feed.js — keeps an open dialog's text current. Core words the text and answers a read of it; the feed
// asks whenever its source fires and hands what core said to the dialog. The dialog knows nothing of timers.

import * as secondTick from "../second_tick.js";

/**
 * A refresh: read core's current text for the open dialog and give it to the dialog.
 * @param {() => ({ text: string } | null)} read core's answer for the open dialog; null when it has none
 * @param {(text: string) => void} setText the dialog's text setter
 * @returns {() => void} one refresh, for a source to call
 */
export function createFeed(read, setText) {
  return () => {
    const current = read();
    if (current) setText(current.text);
  };
}

/**
 * The timer source: fires `refresh` on the page's shared one-second beat, the same beat that redraws the
 * menubar's stopwatch, so the two never lag one another.
 * @param {() => void} refresh
 * @returns {() => void} stops the source
 */
export function timerSource(refresh) {
  return secondTick.onSecond(refresh);
}
