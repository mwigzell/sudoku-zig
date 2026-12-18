// Menus and dialogs opened and measured at one viewport; both orientations judge the boxes with overlayBoxFailures.

import { openShell, evaluate } from "./browser.mjs";
import { EDGE_TOLERANCE_PX, drainPageErrors } from "./measure.mjs";
import { PLATFORM_ROWS } from "./viewports.mjs";

/** Dialog wrappers opened by unhiding them: their content comes from a flow the gate does not drive. */
export const UNHIDDEN_DIALOGS = ["prompt-dialog", "about-modal", "new-difficulty-modal", "generating-modal"];

/** The Help viewer's measured boxes: the page-filling overlay, its contents list and an entry. */
const HELP_VIEWER_BOXES = ["help viewer", "help contents", "help entry"];

/** The dialog box inside a wrapper, whichever of the four dialog classes it uses. */
export const DIALOG_BOX_SELECTOR = ".prompt-dialog, .about-dialog, .settings-dialog, .generating-dialog";

/**
 * Open the shell at a viewport, open every menu dropdown and dialog (Help with the platform rows) and measure each box.
 * Layout-agnostic: the caller picks the viewport and judges the result.
 * @param {import("./browser.mjs").Cdp} cdp client
 * @param {string} url shell page url
 * @param {{ width: number, height: number, label: string }} viewport window to measure at
 * @returns {Promise<any>} the measured boxes, title row, viewport and key text sizes
 */
export async function measureOverlays(cdp, url, viewport) {
  drainPageErrors();
  await openShell(cdp, url, viewport);
  const expression = `(async () => {
    const out = { boxes: [], padFont: 0, viewport: { width: innerWidth, height: innerHeight } };
    const settle = () => new Promise((resolve) => setTimeout(resolve, 100));
    // Help gets the platform rows the way the shell appends them, so its panel is measured with them.
    const menuBar = await import(new URL("../menus/menu_bar.js", location.href).href);
    const platformRows = ${JSON.stringify(PLATFORM_ROWS)}.map((row) => ({ ...row, onClick() {} }));
    menuBar.appendPlatformRows(document.getElementById("menu-help-panel"), platformRows, document);
    // Items whose text runs onto a second line: a text rect that starts below the first one's bottom.
    const wrappedItems = (box) => [...box.querySelectorAll("button")].filter((item) => {
      const range = document.createRange();
      range.selectNodeContents(item);
      const rects = [...range.getClientRects()].filter((rect) => rect.width > 0);
      return rects.length > 1 && rects.some((rect) => rect.top >= rects[0].bottom - 1);
    }).map((item) => item.textContent.trim());
    // A fly-out is clipped when an ancestor that does not overflow visibly ends before the fly-out does.
    const flyoutVisibility = async (panel) => {
      const seen = [];
      for (const sub of panel.querySelectorAll(".menu-sub")) {
        sub.querySelector(".menu-sub-trigger").focus();
        await settle();
        const r = sub.querySelector(".menu-subpanel").getBoundingClientRect();
        let clipped = r.width === 0;
        for (let el = sub.parentElement; el && el !== document.body; el = el.parentElement) {
          const style = getComputedStyle(el);
          const box = el.getBoundingClientRect();
          if (style.overflowX !== "visible" && (r.right > box.right + 1 || r.left < box.left - 1)) clipped = true;
          if (style.overflowY !== "visible" && (r.bottom > box.bottom + 1 || r.top < box.top - 1)) clipped = true;
        }
        seen.push({ name: sub.querySelector(".menu-sub-trigger").textContent.trim(), visible: !clipped });
      }
      return seen;
    };
    const record = async (name, box) => {
      const r = box.getBoundingClientRect();
      const overflowY = getComputedStyle(box).overflowY;
      out.boxes.push({
        name, top: r.top, bottom: r.bottom, left: r.left, right: r.right,
        scrolls: box.scrollHeight > box.clientHeight + ${EDGE_TOLERANCE_PX}, overflowY,
        wrapped: name.startsWith("menu ") ? wrappedItems(box) : [],
      });
    };
    document.getElementById("menu-toggle").click();
    await settle();
    const triggers = [...document.querySelectorAll(".menu-trigger")];
    out.titles = {
      right: Math.max(...triggers.map((t) => t.getBoundingClientRect().right)),
      barRight: document.getElementById("menu-bar").getBoundingClientRect().right,
      scale: parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--menu-title-scale")) || 1,
    };
    for (const trigger of triggers) {
      // The menubar opens a title on mousedown (drag-release), so the gate presses it the way a pointer does.
      trigger.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0 }));
      await settle();
      const panel = document.getElementById(trigger.getAttribute("aria-controls"));
      if (panel && !panel.hidden) await record("menu " + trigger.textContent.trim(), panel);
      if (trigger.textContent.trim() === "File") {
        const item = document.getElementById("file-settings");
        out.settingsInFileMenu = !!item && !!panel && panel.contains(item) && item.getBoundingClientRect().height > 0;
        out.flyouts = await flyoutVisibility(panel);
      }
    }
    document.getElementById("settings-gear").click();
    await settle();
    const settings = document.getElementById("settings-modal");
    if (settings && !settings.hidden) {
      await record("settings", settings.querySelector(${JSON.stringify(DIALOG_BOX_SELECTOR)}));
      settings.hidden = true;
    }
    for (const id of ${JSON.stringify(UNHIDDEN_DIALOGS)}) {
      const wrapper = document.getElementById(id);
      wrapper.hidden = false;
      await settle();
      await record(id, wrapper.querySelector(${JSON.stringify(DIALOG_BOX_SELECTOR)}));
      wrapper.hidden = true;
    }
    // The Help viewer opens through its menu row; the contents and the longest entry are each measured.
    document.getElementById("help-section-features").click();
    await settle();
    const viewer = document.getElementById("help-viewer");
    await record("help viewer", viewer);
    await record("help contents", document.getElementById("help-viewer-toc"));
    const controlsEntry = [...document.querySelectorAll("#help-viewer-toc button")].find((b) => b.textContent === "Game Controls");
    controlsEntry.click();
    await settle();
    await record("help entry", document.getElementById("help-viewer-body"));
    viewer.hidden = true;
    const keyFonts = [...document.querySelectorAll("#play-pad .play-pad-btn")].map((k) => parseFloat(getComputedStyle(k).fontSize));
    out.padFont = keyFonts.length > 0 ? Math.min(...keyFonts) : 0;
    const cell = document.querySelector("#board .cell");
    out.cellFont = cell ? parseFloat(getComputedStyle(cell).fontSize) : 0;
    return out;
  })()`;
  return evaluate(cdp, expression);
}

/**
 * Every menu and dialog must open and lie inside the viewport, scrolling inside itself when taller than it.
 * @param {{ viewport: { width: number, height: number }, boxes: any[], flyouts?: { name: string, visible: boolean }[] }} result from measureOverlays
 * @returns {string[]} human-readable failures
 */
export function overlayBoxFailures(result) {
  const failures = [];
  const { width, height } = result.viewport;
  const opened = new Set(result.boxes.map((box) => box.name));
  for (const expected of ["menu File", "menu Edit", "menu View", "menu Help", "settings", ...UNHIDDEN_DIALOGS, ...HELP_VIEWER_BOXES]) {
    if (!opened.has(expected)) failures.push(`${expected} did not open at the gate size`);
  }
  // Import and Export open beside the File panel; a panel that scrolls clips them away.
  for (const flyout of result.flyouts ?? []) {
    if (!flyout.visible) failures.push(`the ${flyout.name} fly-out opens but is not visible (clipped by the File menu)`);
  }
  if ((result.flyouts ?? []).length === 0) failures.push("the File menu has no Import or Export fly-out to measure");
  for (const box of result.boxes) {
    const outside =
      box.top < -EDGE_TOLERANCE_PX || box.left < -EDGE_TOLERANCE_PX ||
      box.bottom > height + EDGE_TOLERANCE_PX || box.right > width + EDGE_TOLERANCE_PX;
    if (outside) {
      failures.push(`${box.name} is outside the ${width}x${height} viewport (left ${box.left.toFixed(0)}, right ${box.right.toFixed(0)}, top ${box.top.toFixed(0)}, bottom ${box.bottom.toFixed(0)})`);
    }
    // A menu panel is as wide as its widest item; an item on two lines means the panel was sized too narrow.
    if (box.wrapped.length > 0) failures.push(`${box.name} wraps its items: ${box.wrapped.join(", ")}`);
    if (box.scrolls && box.overflowY !== "auto" && box.overflowY !== "scroll") {
      failures.push(`${box.name} is taller than its box but does not scroll inside itself`);
    }
  }
  return failures;
}
