// Shared measuring for the shell-fit gate: layout boxes, scroll probe, board floor and page-error collection.

import { evaluate } from "./browser.mjs";

/** Shell regions that must stay fully visible: menubar, status bar, board and play pad. */
export const REGION_SELECTORS = ["#app", "#menu-bar", "#status-bar", "#board", "#play-pad"];

/** Regions that share the board's column and must be centred on it. */
export const BAR_SELECTORS = ["#status-bar", "#play-pad"];

/** Subpixel slack for layout rounding; anything larger is a real overflow. */
export const EDGE_TOLERANCE_PX = 1;

/** @typedef {import("./browser.mjs").Cdp} Cdp */

/** @typedef {{ top: number, left: number, bottom: number, right: number, width: number, height: number }} Box */

/** @typedef {{ scrollHeight: number, padOverflow: number, scrollWidth: number, innerWidth: number, innerHeight: number, icons: { menu: { width: number, height: number } | null, gear: { width: number, height: number } | null }, regions: Record<string, Box | null> }} Layout */

/**
 * Measure the shell in the loaded page.
 * @param {Cdp} cdp client
 * @returns {Promise<Layout>} measured layout
 */
export async function measure(cdp) {
  const expression = `(() => {
    const scrolling = document.scrollingElement || document.documentElement;
    const regions = {};
    for (const selector of ${JSON.stringify(REGION_SELECTORS)}) {
      const el = document.querySelector(selector);
      if (!el) { regions[selector] = null; continue; }
      const r = el.getBoundingClientRect();
      regions[selector] = { top: r.top, left: r.left, bottom: r.bottom, right: r.right, width: r.width, height: r.height };
    }
    // The menubar's two icons are drawn, not typed, so one size means one look on every font.
    const iconSize = (selector) => {
      const icon = document.querySelector(selector + ' svg');
      if (!icon) return null;
      const r = icon.getBoundingClientRect();
      return { width: r.width, height: r.height };
    };
    const icons = { menu: iconSize('#menu-toggle'), gear: iconSize('#settings-gear') };
    const padBox = document.querySelector('#play-pad').getBoundingClientRect();
    const keyBottoms = [...document.querySelectorAll('#play-pad .play-pad-btn')].map((el) => el.getBoundingClientRect().bottom);
    return {
      // How far the lowest key hangs below the pad's own box: positive means the pad clips its last row.
      padOverflow: Math.max(...keyBottoms) - padBox.bottom,
      scrollHeight: scrolling.scrollHeight,
      scrollWidth: scrolling.scrollWidth,
      innerWidth: window.innerWidth,
      innerHeight: window.innerHeight,
      icons,
      regions,
    };
  })()`;
  return evaluate(cdp, expression);
}

/**
 * Scroll the document and report where it came to rest.
 * @param {Cdp} cdp client
 * @returns {Promise<number>} `window.scrollY` after scrolling down 40px
 */
export async function scrollDownAndRead(cdp) {
  return evaluate(
    cdp,
    `new Promise((resolve) => {
      window.scrollTo(0, 40);
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(window.scrollY)));
    })`,
  );
}

/**
 * Read the board's CSS floor and its drawn width, so the two can be compared.
 * @param {Cdp} cdp client
 * @returns {Promise<{ width: number, floor: number }>} board width in px and its min-width
 */
export async function measureBoardFloor(cdp) {
  return evaluate(
    cdp,
    `(() => {
      const board = document.getElementById("board");
      const style = getComputedStyle(board);
      return { width: board.getBoundingClientRect().width, floor: parseFloat(style.minWidth) || 0 };
    })()`
  );
}

/** Page errors raised since the last drain: a broken page is as much a failure as a scrolling one. */
const pageErrors = [];

/**
 * Start collecting the page's uncaught exceptions and console errors from this session's client.
 * @param {Cdp} cdp the session's client
 */
export function collectPageErrors(cdp) {
  cdp.on((message) => {
    if (message.method === "Runtime.exceptionThrown") {
      const details = message.params?.exceptionDetails ?? {};
      const text = details.exception?.description ?? details.text ?? "uncaught page error";
      pageErrors.push(text.split("\n")[0].trim());
      return;
    }
    // The page handles window error events itself, so a swallowed error still has to fail the gate.
    if (message.method === "Runtime.consoleAPICalled" && message.params?.type === "error") {
      const said = (message.params.args ?? []).map((arg) => arg.value ?? arg.description ?? arg.type).join(" ");
      pageErrors.push(said.split("\n")[0].trim());
    }
  });
}

/**
 * Take the page errors seen so far, deduplicated, and clear the buffer.
 * @returns {string[]} distinct error messages
 */
export function drainPageErrors() {
  const seen = [...new Set(pageErrors)];
  pageErrors.length = 0;
  return seen;
}
