// title_fit.js — shrinks the menubar's title text when the row of titles has no room to its right.

/** Property on the root element that scales the title font; the page's CSS multiplies it into the title size. */
export const TITLE_SCALE_PROPERTY = "--menu-title-scale";

/** Titles are never drawn at less than this share of their normal size. */
export const MIN_TITLE_SCALE = 0.5;

/** Each attempt takes this much off the scale. */
export const TITLE_SCALE_STEP = 0.05;

/**
 * The largest scale at which the title row fits, found by stepping down from full size.
 * @param {(scale: number) => number} overflowAt pixels the row runs past the right edge at a scale (0 or less fits)
 * @returns {number} the scale, between MIN_TITLE_SCALE and 1
 */
export function findTitleScale(overflowAt) {
  let scale = 1;
  while (scale > MIN_TITLE_SCALE && overflowAt(scale) > 0) {
    scale = Math.max(MIN_TITLE_SCALE, Number((scale - TITLE_SCALE_STEP).toFixed(2)));
  }
  return scale;
}

/**
 * The right edge the title row must stay inside: the menubar's, or the page's when that is nearer. In landscape the
 * menubar is one column beside the board, so a row that fits the page can still run onto the board.
 * @param {number} pageWidth width of the page
 * @param {number | null} barRight right edge of the menubar; null when there is none
 * @returns {number}
 */
export function titleLimitPx(pageWidth, barRight) {
  return barRight === null ? pageWidth : Math.min(pageWidth, barRight);
}

/**
 * Pixels the last menu title ends past the right edge it must stay inside (see titleLimitPx). The titles are hidden
 * until the hamburger is pressed, so they are shown invisibly for the measure and put back.
 * @param {Document} doc
 * @returns {number}
 */
export function titleOverflowPx(doc) {
  const titles = /** @type {HTMLElement | null} */ (doc.getElementById("menu-titles"));
  const last = /** @type {HTMLElement | null} */ (doc.querySelector("#menu-titles .menu:last-child"));
  if (!titles || !last) return 0;
  const before = { display: titles.style.display, visibility: titles.style.visibility };
  titles.style.display = "flex";
  titles.style.visibility = "hidden";
  const right = last.getBoundingClientRect().right;
  titles.style.display = before.display;
  titles.style.visibility = before.visibility;
  const bar = doc.getElementById("menu-bar");
  const barRight = bar ? bar.getBoundingClientRect().right : null;
  return right - titleLimitPx(doc.documentElement.clientWidth, barRight);
}

/**
 * Set the title scale so the row fits the page. Call after anything that changes the room or the title size.
 * @param {Document} doc
 * @returns {number} the scale applied
 */
export function fitMenuTitles(doc) {
  const root = doc.documentElement;
  const scale = findTitleScale((candidate) => {
    root.style.setProperty(TITLE_SCALE_PROPERTY, String(candidate));
    return titleOverflowPx(doc);
  });
  root.style.setProperty(TITLE_SCALE_PROPERTY, String(scale));
  return scale;
}
