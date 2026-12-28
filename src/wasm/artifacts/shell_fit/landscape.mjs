// Landscape checks: column arrangement by handedness, board fill and floor, resize stability, and the landscape-floor overlays.
// Handedness is always a parameter; portrait never reads it.

import { openShell } from "./browser.mjs";
import { sharedFitFailures } from "./fit_common.mjs";
import { EDGE_TOLERANCE_PX, drainPageErrors } from "./measure.mjs";
import { measureOverlays, overlayBoxFailures } from "./overlays.mjs";
import { F_PER_BOARD, LANDSCAPE_FLOOR, PHONE_EDGE_PER_BOARD, TABLET_MIN_SHORT_SIDE_PX } from "./viewports.mjs";

/** Share of the room a landscape board must take, in the dimension that limits it. */
const LANDSCAPE_FILL_MIN = 0.8;

/** Right column's width as a multiple of the board (--pad-width-ratio in the page's CSS). */
const LANDSCAPE_PAD_RATIO = 0.7;

/** The F between the board and the pad column in compressed landscape, as a share of the board. */
const LANDSCAPE_MID_COMPRESSED_PER_BOARD = 0.15;

/** How long a resize gets to settle before its page errors are read. */
const RESIZE_SETTLE_MS = 350;

/** Smallest pad key text, in px: 1rem. */
const PAD_FONT_FLOOR_PX = 16;

/** Rounding slack when comparing the measured pad key text with its floor, in px. */
const PAD_FONT_TOLERANCE_PX = 0.5;

/** Smallest scale `title_fit.js` may give the menu titles. */
const MENU_TITLE_SCALE_FLOOR = 0.5;

/**
 * Landscape arrangement: the board on one side; the menubar over the pad on the other, both flush with the board's top and
 * bottom; the status bar spans below them, no wider than the aspect cap. Right-handed puts the board right, left-handed left.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {import("./measure.mjs").Box} board the board's box
 * @param {string} handedness the Config value the page booted with
 * @returns {string[]} human-readable failures
 */
function landscapeFailures(layout, board, handedness) {
  const failures = [];
  const rightHanded = handedness === "right";
  const bar = layout.regions["#menu-bar"];
  const pad = layout.regions["#play-pad"];
  const status = layout.regions["#status-bar"];
  if (!bar || !pad || !status) return ["menubar, play pad or status bar is missing from the layout"];
  const slack = 2 * EDGE_TOLERANCE_PX;
  // The controls column sits left of the board when right-handed, right of it when left-handed.
  const besideBoard = (box) => (rightHanded ? box.right <= board.left + EDGE_TOLERANCE_PX : box.left >= board.right - EDGE_TOLERANCE_PX);
  if (!besideBoard(pad)) failures.push(`play pad is not on the ${rightHanded ? "left" : "right"} of the board`);
  if (!besideBoard(bar)) failures.push(`menubar is not on the ${rightHanded ? "left" : "right"} of the board`);
  if (Math.abs(bar.top - board.top) > slack) failures.push(`menubar top is ${(bar.top - board.top).toFixed(1)}px off the board's top`);
  if (Math.abs(pad.bottom - board.bottom) > slack) {
    failures.push(`play pad bottom is ${(pad.bottom - board.bottom).toFixed(1)}px off the board's bottom`);
  }
  if (Math.abs(bar.right - pad.right) > slack || Math.abs(bar.left - pad.left) > slack) {
    failures.push("menubar and play pad edges differ");
  }
  if (bar.bottom > pad.top + EDGE_TOLERANCE_PX) failures.push("menubar overlaps the play pad");
  const below = Math.max(board.bottom, pad.bottom);
  if (status.top < below - EDGE_TOLERANCE_PX) failures.push("status bar overlaps the board or the pad");
  // F columns: left of the board, between it and the pad column, and right of the pad; the status bar runs from the board's left to the pad's right.
  // A phone (under 500px high) is compressed on both axes: no F columns and no F rows; from 500px up, one F band each.
  const tablet = layout.innerHeight >= TABLET_MIN_SHORT_SIDE_PX;
  const band = tablet ? F_PER_BOARD * board.width : 0;
  // The F between the board and the pad stays while compressed, wider so the pad reads as its own container.
  const midBand = (tablet ? F_PER_BOARD : LANDSCAPE_MID_COMPRESSED_PER_BOARD) * board.width;
  if (Math.abs(status.top - below - band) > slack) {
    failures.push(`gap between the board and the status bar is ${(status.top - below).toFixed(1)}px; expected ${band.toFixed(1)}px`);
  }
  const between = rightHanded ? board.left - pad.right : pad.left - board.right;
  if (Math.abs(between - midBand) > slack) {
    failures.push(`band between the board and the pad is ${between.toFixed(1)}px; it must be F (${midBand.toFixed(1)}px)`);
  }
  const app = layout.regions["#app"];
  // F rows above the box's content and below the status bar: the tablet band, or a phone's thin edge.
  const edge = (tablet ? F_PER_BOARD : PHONE_EDGE_PER_BOARD) * board.width;
  const above = Math.min(bar.top, board.top) - app.top;
  const underStatus = app.bottom - status.bottom;
  if (Math.abs(above - edge) > slack) failures.push(`F above the box is ${above.toFixed(1)}px; expected ${edge.toFixed(1)}px`);
  if (Math.abs(underStatus - edge) > slack) failures.push(`F below the status bar is ${underStatus.toFixed(1)}px; expected ${edge.toFixed(1)}px`);
  const outerLeft = (rightHanded ? pad.left : board.left) - app.left;
  const outerRight = app.right - (rightHanded ? board.right : pad.right);
  if (Math.abs(outerLeft - band) > slack) failures.push("band left of the box's first column is not F");
  if (Math.abs(outerRight - band) > slack) failures.push("band right of the box's last column is not F");
  const first = rightHanded ? pad : board;
  const last = rightHanded ? board : pad;
  if (Math.abs(status.left - first.left) > slack || Math.abs(status.right - last.right) > slack) {
    failures.push("status bar is not flush with the first column's left and the last column's right");
  }
  // The board takes the room it has: either the height above the status bar or the width its column split leaves.
  // A board far short of both means the fit shrank it (a fit loop settling on the minimum).
  const heightRoom = layout.innerHeight - status.height;
  const heightFilled = board.height >= LANDSCAPE_FILL_MIN * heightRoom;
  const boxWidth = status.right - status.left;
  const widthFilled = board.width + pad.width >= LANDSCAPE_FILL_MIN * boxWidth && board.width * (1 + LANDSCAPE_PAD_RATIO) >= LANDSCAPE_FILL_MIN * boxWidth;
  if (!heightFilled && !widthFilled) {
    failures.push(`board is ${board.width.toFixed(0)}px: it fills neither the height nor the width it was given`);
  }
  return failures;
}

/**
 * Report every way the shell fails to fit one landscape viewport — empty means it fits.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {number} scrollY document scroll offset after a downward scroll
 * @param {string} handedness the Config value the page booted with
 * @returns {string[]} human-readable failures
 */
export function landscapeFitFailures(layout, scrollY, handedness) {
  const failures = sharedFitFailures(layout, scrollY);
  const board = layout.regions["#board"];
  if (board) failures.push(...landscapeFailures(layout, board, handedness));
  return failures;
}

/**
 * Resize a live page instead of reloading it: a fit loop between observer and layout shows up here.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
export async function resizeFailures(cdp, url) {
  const failures = [];
  const sizes = [[1100, 760], [900, 700], [1280, 800], [1600, 900]];
  drainPageErrors();
  await openShell(cdp, url, { width: 1280, height: 800, label: "desktop" });
  for (const [width, height] of sizes) {
    await cdp.send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 1, mobile: false });
    await new Promise((resolve) => setTimeout(resolve, RESIZE_SETTLE_MS));
  }
  for (const error of drainPageErrors()) failures.push(`page error while resizing: ${error}`);
  return failures;
}

/**
 * LANDSCAPE ONLY: the menus, dialogs, title row and key text at the landscape floor. Do not call it at a portrait size;
 * portrait has portraitOverlayFailures.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
export async function landscapeOverlayFailures(cdp, url) {
  const result = await measureOverlays(cdp, url, LANDSCAPE_FLOOR);
  const failures = [];
  const { width, height } = result.viewport;
  // Guard against reuse at a portrait size: fail loudly instead of reporting a false overflow.
  if (width < height) throw new Error(`landscapeOverlayFailures ran at a portrait viewport (${width}x${height})`);
  if (!result.settingsInFileMenu) failures.push("Settings is not in the File menu (the gear is a shortcut, not a replacement)");
  // The menubar is one column beside the board: the title row stays inside it, not on the board. The bar is never
  // wider than the viewport, so this also keeps the row on screen.
  if (result.titles.right > result.titles.barRight + EDGE_TOLERANCE_PX) {
    failures.push(`menu titles end at ${result.titles.right.toFixed(0)}px, past the menubar's ${result.titles.barRight.toFixed(0)}px edge`);
  }
  if (result.titles.scale < MENU_TITLE_SCALE_FLOOR || result.titles.scale > 1) {
    failures.push(`menu title scale ${result.titles.scale} is outside ${MENU_TITLE_SCALE_FLOOR} to 1`);
  }
  failures.push(...overlayBoxFailures(result));
  if (result.padFont < PAD_FONT_FLOOR_PX - PAD_FONT_TOLERANCE_PX) {
    failures.push(`a pad key's text is ${result.padFont}px, below the ${PAD_FONT_FLOOR_PX}px floor`);
  }
  if (result.cellFont < result.padFont - PAD_FONT_TOLERANCE_PX) {
    failures.push(`board digits are ${result.cellFont.toFixed(1)}px, smaller than the ${result.padFont}px pad key text`);
  }
  for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
  return failures;
}
