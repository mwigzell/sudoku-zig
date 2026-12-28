// shell_fit.test.mjs — measured layout: the shipped shell must fit the viewport without the document scrolling.
// Thin runner: boots headless Chromium over CDP against the real page, then dispatches each viewport to its orientation's checks.

import assert from "node:assert/strict";
import { openShell, setColorBlind, setHandedness, startSession } from "./shell_fit/browser.mjs";
import { landscapeFitFailures, landscapeOverlayFailures, resizeFailures } from "./shell_fit/landscape.mjs";
import { collectPageErrors, drainPageErrors, measure, scrollDownAndRead } from "./shell_fit/measure.mjs";
import { minimumLayoutFailures } from "./shell_fit/minimum_layout.mjs";
import { pageStateFailures } from "./shell_fit/page_state.mjs";
import { boardFloorFailures, portraitFitFailures, portraitOverlayFailures } from "./shell_fit/portrait.mjs";
import { VIEWPORTS, isLandscape } from "./shell_fit/viewports.mjs";

/** The two Handedness values core offers; the whole gate runs once for each. */
const HANDEDNESS_VALUES = ["right", "left"];

const { browserPath, url, cdp, close } = await startSession();
collectPageErrors(cdp);

/** Per-viewport outcome lines, printed together so one run shows every broken size. */
const report = [];
let failedViewports = 0;

/**
 * Run every check once with the host serving `handedness`.
 * @param {string} handedness the Config value this pass boots with
 * @param {Record<string, Record<string, string>>} portraitBoxes portrait layouts seen so far, by viewport label then handedness
 */
async function runPass(handedness, portraitBoxes) {
  setHandedness(handedness);
  const tag = `[${handedness}-handed] `;
  /** @param {string} line */
  const note = (line) => report.push(line.startsWith("  - ") ? line : tag + line);
  for (const viewport of VIEWPORTS) {
    drainPageErrors();
    await openShell(cdp, url, viewport);
    const layout = await measure(cdp);
    const scrollY = await scrollDownAndRead(cdp);
    const failures = isLandscape(viewport)
      ? landscapeFitFailures(layout, scrollY, handedness)
      : portraitFitFailures(layout, scrollY, viewport.bands);
    failures.push(...await pageStateFailures(cdp, layout, viewport.bands));
    for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
    const name = `${viewport.width}x${viewport.height} (${viewport.label})`;
    if (failures.length > 0) failedViewports += 1;
    note(`${name}: ${failures.length === 0 ? "fits" : "FAILS"}`);
    for (const failure of failures) note(`  - ${failure}`);
    if (layout.innerWidth < layout.innerHeight) {
      portraitBoxes[name] = { ...(portraitBoxes[name] ?? {}), [handedness]: JSON.stringify(layout.regions) };
    }
  }
  const later = [
    await resizeFailures(cdp, url),
    await boardFloorFailures(cdp, url),
    await landscapeOverlayFailures(cdp, url),
    await portraitOverlayFailures(cdp, url),
  ];
  for (const failure of later.flat()) {
    failedViewports += 1;
    note(`  - ${tag}${failure}`);
  }
}

/**
 * The color-blind palette changes colors only: every region sits where it sat with the palette off.
 * @returns {Promise<string[]>} human-readable failures
 */
async function paletteLayoutFailures() {
  const failures = [];
  for (const viewport of VIEWPORTS) {
    const regions = [];
    for (const on of [false, true]) {
      setColorBlind(on);
      await openShell(cdp, url, viewport);
      const layout = await measure(cdp);
      const palette = await cdp.send("Runtime.evaluate", {
        expression: "document.documentElement.dataset.colorBlind ?? 'off'",
        returnByValue: true,
      });
      if (palette.result.value !== (on ? "on" : "off")) failures.push(`${viewport.label}: palette attribute is ${palette.result.value}`);
      regions.push(JSON.stringify(layout.regions));
    }
    if (regions[0] !== regions[1]) failures.push(`${viewport.width}x${viewport.height} (${viewport.label}): the color-blind palette moves a region`);
  }
  setColorBlind(false);
  return failures;
}

try {
  /** @type {Record<string, Record<string, string>>} */
  const portraitBoxes = {};
  for (const handedness of HANDEDNESS_VALUES) await runPass(handedness, portraitBoxes);
  // Portrait ignores handedness: every region is where it was with the other value.
  for (const [name, byValue] of Object.entries(portraitBoxes)) {
    if (new Set(Object.values(byValue)).size > 1) {
      failedViewports += 1;
      report.push(`  - ${name}: portrait layout differs between right- and left-handed`);
    }
  }
  for (const failure of await paletteLayoutFailures()) {
    failedViewports += 1;
    report.push(`  - ${failure}`);
  }
  for (const failure of await minimumLayoutFailures(cdp, url)) {
    failedViewports += 1;
    report.push(`  - ${failure}`);
  }
} finally {
  close();
}

console.log(report.join("\n"));
assert.equal(
  failedViewports,
  0,
  `the shell does not fit ${failedViewports} of ${VIEWPORTS.length} viewports (see the report above) with ${browserPath}`,
);

console.log("shell_fit.test.mjs OK");
