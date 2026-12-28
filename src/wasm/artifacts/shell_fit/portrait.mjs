// Portrait checks: phone gutters, bar centring, F bands between the stacked parts, and the portrait-floor overlays.

import { openShell } from "./browser.mjs";
import { sharedFitFailures } from "./fit_common.mjs";
import { BAR_SELECTORS, EDGE_TOLERANCE_PX, drainPageErrors, measureBoardFloor } from "./measure.mjs";
import { measureOverlays, overlayBoxFailures } from "./overlays.mjs";
import { F_PER_BOARD, PHONE_EDGE_PER_BOARD, PORTRAIT_FLOOR, TABLET_MIN_SHORT_SIDE_PX } from "./viewports.mjs";

/** Side gutter phones keep between the screen edge and the board, status bar and pad. */
const COMPACT_GUTTER_PX = 8;

/**
 * Portrait has an F band below the menubar, the board, the status bar and the pad. Each is the cap (a share of the
 * board) when the window has spare height and 0 when it has none; a phone never has the one below the menubar.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {{ bottom: number, top: number, width: number }} board the board's box
 * @param {"cap" | "some" | "none" | undefined} bands what the viewport is known to give: the cap, some spare-limited
 *   share of it, or 0 (undefined: only check the cap)
 * @returns {string[]} human-readable failures
 */
function portraitGapFailures(layout, board, bands) {
  const app = layout.regions["#app"];
  const bar = layout.regions["#menu-bar"];
  const status = layout.regions["#status-bar"];
  const pad = layout.regions["#play-pad"];
  if (!app || !bar || !status || !pad) return [];
  const cap = F_PER_BOARD * board.width;
  const phone = layout.innerWidth < TABLET_MIN_SHORT_SIDE_PX;
  // "some" bands are checked as non-zero below; `full` is only the expected size for "cap" and "none".
  const full = bands === "cap" ? cap : bands === "some" ? EDGE_TOLERANCE_PX + 1 : 0;
  /** @type {Array<[string, number, number]>} */
  const gaps = [
    ["menubar and board", board.top - bar.bottom, phone ? 0 : full],
    ["board and status bar", status.top - board.bottom, full],
    ["status bar and play pad", pad.top - status.bottom, full],
  ];
  const failures = [];
  for (const [parts, gap, expected] of gaps) {
    if (gap > cap + EDGE_TOLERANCE_PX) failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; the cap is ${cap.toFixed(1)}px`);
    else if (bands === "some") {
      if (expected > 0 && gap <= EDGE_TOLERANCE_PX) failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; expected some`);
    } else if (bands && Math.abs(gap - expected) > EDGE_TOLERANCE_PX) {
      failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; expected ${expected.toFixed(1)}px`);
    }
  }
  // A phone keeps a thin F above the menubar and below the pad, spare height or not.
  if (phone) {
    const edge = PHONE_EDGE_PER_BOARD * board.width;
    const above = bar.top - app.top;
    const under = app.bottom - pad.bottom;
    if (Math.abs(above - edge) > EDGE_TOLERANCE_PX) failures.push(`F above the menubar is ${above.toFixed(1)}px; expected ${edge.toFixed(1)}px`);
    if (Math.abs(under - edge) > EDGE_TOLERANCE_PX) failures.push(`F below the play pad is ${under.toFixed(1)}px; expected ${edge.toFixed(1)}px`);
    return failures;
  }
  const below = app.bottom - pad.bottom;
  if (below > cap + EDGE_TOLERANCE_PX) {
    failures.push(`F below the play pad is ${below.toFixed(1)}px; the cap is ${cap.toFixed(1)}px`);
  } else if (bands === "some") {
    if (below <= EDGE_TOLERANCE_PX) failures.push(`F below the play pad is ${below.toFixed(1)}px; expected some`);
  } else if (bands && Math.abs(below - full) > EDGE_TOLERANCE_PX) {
    failures.push(`F below the play pad is ${below.toFixed(1)}px; expected ${full.toFixed(1)}px`);
  }
  return failures;
}

/**
 * Phone-only region checks in portrait: the menubar is as wide as the board; the other regions keep a side gutter.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {string} selector the region being checked
 * @returns {string[]} human-readable failures
 */
function portraitPhoneRegionFailures(layout, selector) {
  const { innerWidth, innerHeight } = layout;
  const portraitPhone = innerWidth < innerHeight && innerWidth < TABLET_MIN_SHORT_SIDE_PX;
  const failures = [];
  if (portraitPhone && selector === "#menu-bar") {
    // The menubar is the top of the game box, which is as wide as the board.
    const bar = layout.regions[selector];
    const board = layout.regions["#board"];
    if (bar && board && (Math.abs(bar.left - board.left) > EDGE_TOLERANCE_PX ||
      Math.abs(bar.right - board.right) > EDGE_TOLERANCE_PX)) {
      failures.push(`menubar is not as wide as the board (bar ${bar.left.toFixed(1)}..${bar.right.toFixed(1)}, board ${board.left.toFixed(1)}..${board.right.toFixed(1)})`);
    }
  }
  if (portraitPhone && selector !== "#menu-bar") {
    const inset = layout.regions[selector];
    if (inset && inset.left < COMPACT_GUTTER_PX - EDGE_TOLERANCE_PX) {
      failures.push(`${selector} touches the screen edge on a phone (left ${inset.left.toFixed(1)})`);
    }
    if (inset && innerWidth - inset.right < COMPACT_GUTTER_PX - EDGE_TOLERANCE_PX) {
      failures.push(`${selector} touches the screen edge on a phone (right gap ${(innerWidth - inset.right).toFixed(1)})`);
    }
  }
  return failures;
}

/**
 * Report every way the shell fails to fit one portrait viewport — empty means it fits.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {number} scrollY document scroll offset after a downward scroll
 * @param {"cap" | "some" | "none" | undefined} bands portrait F bands the viewport is known to give
 * @returns {string[]} human-readable failures
 */
export function portraitFitFailures(layout, scrollY, bands) {
  const failures = sharedFitFailures(layout, scrollY, (selector) => portraitPhoneRegionFailures(layout, selector));
  // Below the board the status bar owns the space: it is centred on it, and centred on the board's column.
  const board = layout.regions["#board"];
  if (board) {
    for (const selector of BAR_SELECTORS) {
      const rect = layout.regions[selector];
      if (!rect) continue;
      const leftGap = rect.left - board.left;
      const rightGap = board.right - rect.right;
      if (Math.abs(leftGap) > EDGE_TOLERANCE_PX || Math.abs(rightGap) > EDGE_TOLERANCE_PX) {
        failures.push(`${selector} is not centred on the board (left gap ${leftGap}, right gap ${rightGap})`);
      }
    }
    failures.push(...portraitGapFailures(layout, board, bands));
  }
  return failures;
}

/**
 * Portrait: menus and dialogs at the portrait floor must lie inside the viewport. The title-row, Settings-placement and
 * key-text checks are landscape's own and are not repeated here.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
export async function portraitOverlayFailures(cdp, url) {
  const result = await measureOverlays(cdp, url, PORTRAIT_FLOOR);
  const { width, height } = result.viewport;
  if (width >= height) throw new Error(`portraitOverlayFailures ran at a landscape viewport (${width}x${height})`);
  const failures = overlayBoxFailures(result);
  for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
  return failures;
}

/**
 * The board's CSS floor holds as the window shrinks and grows back, measured at portrait sizes (landscape has no width floor).
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
export async function boardFloorFailures(cdp, url) {
  const failures = [];
  const sizes = [
    { width: 700, height: 760, label: "roomy" },
    { width: 520, height: 600, label: "cramped" },
    // The narrowest portrait window that is not a phone: a phone has no floor, the screen is its limit.
    { width: TABLET_MIN_SHORT_SIDE_PX, height: 520, label: "tiny" },
    { width: 1100, height: 1200, label: "wide again" },
  ];
  const widths = [];
  let floor = 0;
  for (const size of sizes) {
    await openShell(cdp, url, size);
    const board = await measureBoardFloor(cdp);
    floor = board.floor;
    widths.push({ label: size.label, width: board.width });
  }
  const [roomy, cramped, tiny, wide] = widths;
  if (!(floor > 0)) failures.push("the board declares no minimum size; it can shrink into nothing");
  if (tiny.width < floor - EDGE_TOLERANCE_PX) {
    failures.push(`board shrank to ${tiny.width.toFixed(0)}px, below its ${floor.toFixed(0)}px minimum`);
  }
  if (Math.abs(cramped.width - tiny.width) > EDGE_TOLERANCE_PX) {
    failures.push(`board keeps shrinking past its minimum (${cramped.width.toFixed(0)}px then ${tiny.width.toFixed(0)}px)`);
  }
  if (!(wide.width > tiny.width + EDGE_TOLERANCE_PX)) {
    failures.push(`board does not grow back with the window (${tiny.width.toFixed(0)}px stayed ${wide.width.toFixed(0)}px)`);
  }
  if (!(roomy.width >= floor - EDGE_TOLERANCE_PX)) {
    failures.push(`board drew ${roomy.width.toFixed(0)}px in a roomy window, below its minimum`);
  }
  return failures;
}
