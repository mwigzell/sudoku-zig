// Minimum Layout on a phone: no legend gutter in either orientation, and in landscape no status bar and Hint off.

import { evaluate, openShell, setMinimumLayout } from "./browser.mjs";
import { drainPageErrors, measure, scrollDownAndRead } from "./measure.mjs";
import { sharedFitFailures } from "./fit_common.mjs";
import { LANDSCAPE_FLOOR } from "./viewports.mjs";

/** The compact phone shot in portrait (the reference render's size). */
const PORTRAIT_PHONE = { width: 360, height: 568, label: "device" };

/** The frame's own border, the most the play grid may sit inside it when the gutter is gone. */
const FRAME_BORDER_PX = 1;

/** Gutter wider than this is the legend gutter still drawn. */
const GUTTER_SLACK_PX = 2 * FRAME_BORDER_PX + 1;

/**
 * Probe the page: the gutter around the play grid, the status bar and the two Hint controls.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @returns {Promise<{ attribute: string, gutter: number, playWidth: number, statusDisplay: string, padHintOff: boolean, menuHintOff: boolean }>}
 */
async function probe(cdp) {
  return evaluate(
    cdp,
    `(() => {
      const frame = document.querySelector(".board-frame").getBoundingClientRect();
      const play = document.querySelector(".board-play").getBoundingClientRect();
      return {
        attribute: document.documentElement.dataset.minimumLayout ?? "off",
        gutter: Math.max(play.left - frame.left, frame.right - play.right),
        playWidth: play.width,
        statusDisplay: getComputedStyle(document.getElementById("status-bar")).display,
        padHintOff: document.querySelector('[data-pad-command="hint"]').disabled,
        menuHintOff: document.getElementById("edit-hint").disabled,
      };
    })()`,
  );
}

/**
 * Open the shell at a size with Minimum Layout on or off and measure it.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @param {{ width: number, height: number, label: string }} viewport window size
 * @param {boolean} on the Config value the page boots with
 */
async function measureWith(cdp, url, viewport, on) {
  setMinimumLayout(on);
  await openShell(cdp, url, viewport);
  const layout = await measure(cdp);
  const scrollY = await scrollDownAndRead(cdp);
  return { layout, scrollY, page: await probe(cdp) };
}

/**
 * Failures common to both orientations: the attribute, the gutter and the bigger grid.
 * @param {string} name viewport name for messages
 * @param {Awaited<ReturnType<typeof measureWith>>} off the page with the setting off
 * @param {Awaited<ReturnType<typeof measureWith>>} on the page with the setting on
 * @returns {string[]} human-readable failures
 */
function gutterFailures(name, off, on) {
  const failures = [];
  if (off.page.attribute !== "off") failures.push(`${name}: off still sets the attribute (${off.page.attribute})`);
  if (on.page.attribute !== "on") failures.push(`${name}: on does not set the attribute (${on.page.attribute})`);
  if (off.page.gutter <= GUTTER_SLACK_PX) failures.push(`${name}: off has no legend gutter (${off.page.gutter}px)`);
  if (on.page.gutter > GUTTER_SLACK_PX) failures.push(`${name}: on keeps a ${on.page.gutter}px legend gutter`);
  if (on.page.playWidth <= off.page.playWidth) {
    failures.push(`${name}: the grid is not larger on (${on.page.playWidth}px) than off (${off.page.playWidth}px)`);
  }
  // A hidden status bar has no box, so the shared check's "no rendered size" is the wanted answer for it.
  const fit = sharedFitFailures(on.layout, on.scrollY).filter(
    (failure) => !(on.page.statusDisplay === "none" && failure.startsWith("#status-bar")),
  );
  failures.push(...fit.map((failure) => `${name}: on: ${failure}`));
  return failures;
}

/**
 * Portrait phone: the gutter goes; the status bar and Hint stay.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
async function portraitFailures(cdp, url) {
  const name = `${PORTRAIT_PHONE.width}x${PORTRAIT_PHONE.height} portrait`;
  const off = await measureWith(cdp, url, PORTRAIT_PHONE, false);
  const on = await measureWith(cdp, url, PORTRAIT_PHONE, true);
  const failures = gutterFailures(name, off, on);
  if (on.page.statusDisplay === "none") failures.push(`${name}: on hides the status bar in portrait`);
  if (on.page.padHintOff || on.page.menuHintOff) failures.push(`${name}: on greys Hint in portrait`);
  return failures;
}

/**
 * Landscape phone: the gutter and the status bar go, the board takes the height, and Hint is off.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
async function landscapeFailures(cdp, url) {
  const name = `${LANDSCAPE_FLOOR.width}x${LANDSCAPE_FLOOR.height} landscape`;
  const off = await measureWith(cdp, url, LANDSCAPE_FLOOR, false);
  const on = await measureWith(cdp, url, LANDSCAPE_FLOOR, true);
  const failures = gutterFailures(name, off, on);
  if (off.page.statusDisplay === "none") failures.push(`${name}: off hides the status bar`);
  if (off.page.padHintOff || off.page.menuHintOff) failures.push(`${name}: off greys Hint`);
  if (on.page.statusDisplay !== "none") failures.push(`${name}: on still shows the status bar`);
  if (!on.page.padHintOff) failures.push(`${name}: on leaves the pad's Hint key enabled`);
  if (!on.page.menuHintOff) failures.push(`${name}: on leaves Edit > Hint enabled`);
  const heightOn = on.layout.regions["#board"]?.height ?? 0;
  const heightOff = off.layout.regions["#board"]?.height ?? 0;
  if (heightOn <= heightOff) failures.push(`${name}: the board is not taller on (${heightOn}px) than off (${heightOff}px)`);
  return failures;
}

/**
 * Minimum Layout at the compact phone size in each orientation. The #status-bar region is allowed to be hidden in
 * landscape, so the shared fit check is not asked of it there.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
export async function minimumLayoutFailures(cdp, url) {
  drainPageErrors();
  const failures = [...await portraitFailures(cdp, url), ...await landscapeFailures(cdp, url)];
  setMinimumLayout(false);
  for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
  return failures;
}
