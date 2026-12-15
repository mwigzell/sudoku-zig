// What the page decided at a viewport (status-line count, system-bars flag, plate colour); the same rules in both orientations.

import { evaluate } from "./browser.mjs";
import { viewportKind } from "./viewports.mjs";

/** Height the status bar keeps for its two rule lines, on or off (the `+ 2px` in the page's CSS). */
const STATUS_RULE_RESERVE_PX = 2;

/**
 * Read what the page decided at the current viewport: the status bar's line count, the system-bars flag, the colours
 * of the plate F and the window, and the pad outline with the colour it should have.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @returns {Promise<{ lines: number, systemBarsHidden: string, appBg: string, bodyBg: string }>} the page's state
 */
export async function readPageState(cdp) {
  return evaluate(
    cdp,
    `(() => {
      const status = document.getElementById("status-bar");
      const s = getComputedStyle(status);
      const padY = parseFloat(s.paddingTop) + parseFloat(s.paddingBottom);
      const lines = Math.round((status.getBoundingClientRect().height - ${STATUS_RULE_RESERVE_PX} - padY) / parseFloat(s.lineHeight));
      return {
        lines,
        systemBarsHidden: getComputedStyle(document.documentElement).getPropertyValue("--system-bars-hidden").trim(),
        appBg: getComputedStyle(document.getElementById("app")).backgroundColor,
        bodyBg: getComputedStyle(document.body).backgroundColor,
      };
    })()`,
  );
}

/**
 * The status bar shows two lines in a portrait window with spare height for the second (bands not "none"), else one.
 * The 590px viewport has room for the second line and only a sliver for the bands, so it leaves `bands` unset.
 * @param {{ lines: number }} state page state
 * @param {ReturnType<typeof viewportKind>} kind viewport facts
 * @param {"cap" | "some" | "none" | undefined} bands the viewport's known F bands
 * @returns {string[]} human-readable failures
 */
export function statusLineFailures(state, kind, bands) {
  const expected = !kind.landscape && bands !== "none" ? 2 : 1;
  if (state.lines === expected) return [];
  return [`status bar shows ${state.lines} line(s), expected ${expected} at ${kind.size}`];
}

/**
 * Only a phone in landscape asks Android to hide its system bars.
 * @param {{ systemBarsHidden: string }} state page state
 * @param {ReturnType<typeof viewportKind>} kind viewport facts
 * @returns {string[]} human-readable failures
 */
export function systemBarsFailures(state, kind) {
  const expected = kind.phone && kind.landscape ? "1" : "0";
  if (state.systemBarsHidden === expected) return [];
  return [`--system-bars-hidden is ${state.systemBarsHidden}, expected ${expected} at ${kind.size}`];
}

/**
 * A phone draws F as the window colour; a tablet draws it as a plate.
 * @param {{ appBg: string, bodyBg: string }} state page state
 * @param {ReturnType<typeof viewportKind>} kind viewport facts
 * @returns {string[]} human-readable failures
 */
export function plateFailures(state, kind) {
  const plateIsWindow = state.appBg === state.bodyBg;
  if (plateIsWindow === kind.phone) return [];
  const drawn = plateIsWindow ? "the window color" : "a plate color";
  return [`F is ${drawn} on a ${kind.phone ? "phone" : "tablet"}; a phone draws F as the window`];
}

/**
 * Check what the page's one phone query and its status-line rule decide at the current viewport.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {import("./measure.mjs").Layout} layout measured layout of the same viewport
 * @param {"cap" | "some" | "none" | undefined} bands the viewport's known F bands
 * @returns {Promise<string[]>} human-readable failures
 */
export async function pageStateFailures(cdp, layout, bands) {
  const state = await readPageState(cdp);
  const kind = viewportKind(layout);
  return [
    ...statusLineFailures(state, kind, bands),
    ...systemBarsFailures(state, kind),
    ...plateFailures(state, kind),
  ];
}
