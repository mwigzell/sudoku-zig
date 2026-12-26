// help_viewer.js — the Help viewer: a page-filling overlay showing core's contents, then one entry at a time.
// Core supplies the contents tree and each entry's HTML; this module only draws and routes them.

import * as stepRunner from "../flows/step_runner.js";

const SECTION_ROW_ID_PREFIX = "help-section-";
const BACK_ATTR = "data-back";
/** The Help menu's first row: it opens the contents. The F1 shortcut presses it. */
export const HELP_ROOT_ID = "help-root";

/**
 * Point Android's Back (and the Escape-style dismiss) at one of the viewer's two buttons: the Contents
 * button while an entry shows, Close on the contents. Only that button carries `data-back`.
 * @param {import("../types").HelpViewer} view
 * @param {HTMLElement} target
 */
function setBackTarget(view, target) {
  for (const button of [view.contentsBtn, view.closeBtn]) {
    if (button === target) button.setAttribute(BACK_ATTR, "");
    else button.removeAttribute(BACK_ATTR);
  }
}

/**
 * Build the contents list: each section's title, then one button per entry.
 * @param {import("../types").HelpViewer} view
 * @param {import("../types").HelpContents} contents
 * @param {(entryId: string) => void} onPick
 * @param {Document} doc
 * @returns {Map<string, HTMLElement>} each section's element, to scroll to
 */
function renderContents(view, contents, onPick, doc) {
  const sectionEls = new Map();
  view.tocEl.textContent = "";
  // Core lists first the entry for the control the player named, when there is one.
  if (contents.focus) {
    const focusId = contents.focus.id;
    const button = doc.createElement("button");
    button.type = "button";
    button.textContent = contents.focus.title;
    button.addEventListener("click", () => onPick(focusId));
    view.tocEl.append(button);
  }
  for (const section of contents.sections) {
    const sectionEl = doc.createElement("section");
    const heading = doc.createElement("h3");
    heading.textContent = section.title;
    sectionEl.append(heading);
    for (const entry of section.entries) {
      const button = doc.createElement("button");
      button.type = "button";
      button.textContent = entry.title;
      button.addEventListener("click", () => onPick(entry.id));
      sectionEl.append(button);
    }
    view.tocEl.append(sectionEl);
    sectionEls.set(section.id, sectionEl);
  }
  return sectionEls;
}

/**
 * Add one Help menu row per section, before `before` (About), each opening the viewer at its section.
 * @param {HTMLElement} panel the Help menu panel
 * @param {HTMLElement | null} before the row the new ones go in front of
 * @param {import("../types").HelpSection[]} sections
 * @param {(sectionId: string) => void} onOpen
 * @param {Document} doc
 */
export function insertSectionRows(panel, before, sections, onOpen, doc) {
  for (const section of sections) {
    const button = doc.createElement("button");
    button.type = "button";
    button.setAttribute("role", "menuitem");
    button.id = `${SECTION_ROW_ID_PREFIX}${section.id}`;
    button.textContent = section.title;
    button.addEventListener("click", () => onOpen(section.id));
    panel.insertBefore(button, before);
  }
}

/**
 * Run the Help command: core opens the viewer through its `show_help` step, naming the entry of the control
 * the player last used when there is one.
 * @param {import("../types").GameApi} game
 * @param {import("../types").FlowHandlers} steps
 * @param {string | null} focus the Help entry id of the control last used, or null
 */
export function runHelp(game, steps, focus) {
  const action = focus ? { action: /** @type {const} */ ("help"), focus } : { action: /** @type {const} */ ("help") };
  return stepRunner.runCommand(game, action, steps);
}

/**
 * Wire Help: section rows in the menu, and the viewer core's `show_help` step opens.
 * @param {{
 *   game: import("../types").GameApi,
 *   view: import("../types").HelpViewer,
 *   panel: HTMLElement,
 *   before: HTMLElement | null,
 *   closeMenus: () => void,
 *   doc: Document,
 *   rootLabel?: string,
 *   onRoot?: () => void,
 * }} parts `rootLabel` (core's label for Help) adds the Help row; `onRoot` runs when it is pressed, and sends core
 * the Help command.
 * @returns {{ open: (focus: string | null) => void }} `open` shows the contents, with `focus`'s entry first
 */
export function wireHelpViewer({ game, view, panel, before, closeMenus, doc, rootLabel, onRoot = () => {} }) {
  const sections = game.getHelpContents().sections;
  const contentsTitle = view.titleEl.textContent ?? "";

  /** @returns {boolean} whether the entry was shown */
  const showEntry = (/** @type {string} */ entryId) => {
    const entry = game.getHelpEntry(entryId);
    if (!entry.ok) return false;
    view.titleEl.textContent = entry.title ?? contentsTitle;
    view.bodyEl.innerHTML = entry.html ?? "";
    view.bodyEl.scrollTop = 0;
    view.tocEl.hidden = true;
    view.bodyEl.hidden = false;
    view.contentsBtn.hidden = false;
    setBackTarget(view, view.contentsBtn);
    return true;
  };

  // The entry core listed first for the Help command that opened the viewer; kept so Back to the contents lists it again.
  /** @type {string | null} */
  let focus = null;
  const showContents = (/** @type {string | undefined} */ sectionId) => {
    const sectionEls = renderContents(view, game.getHelpContents(focus), showEntry, doc);
    view.titleEl.textContent = contentsTitle;
    view.bodyEl.hidden = true;
    view.tocEl.hidden = false;
    view.contentsBtn.hidden = true;
    setBackTarget(view, view.closeBtn);
    sectionEls.get(sectionId ?? "")?.scrollIntoView?.();
  };

  view.contentsBtn.addEventListener("click", () => showContents(undefined));
  view.closeBtn.addEventListener("click", () => {
    view.el.hidden = true;
  });

  // A section of one entry opens that entry; a longer one opens the contents at its place.
  const openSection = (/** @type {string} */ sectionId) => {
    closeMenus();
    focus = null;
    const section = sections.find((candidate) => candidate.id === sectionId);
    const only = section?.entries.length === 1 ? section.entries[0] : undefined;
    if (!only || !showEntry(only.id)) showContents(sectionId);
    view.el.hidden = false;
  };
  if (rootLabel) {
    const root = doc.createElement("button");
    root.type = "button";
    root.setAttribute("role", "menuitem");
    root.id = HELP_ROOT_ID;
    root.textContent = rootLabel;
    root.addEventListener("click", () => {
      closeMenus();
      onRoot();
    });
    panel.insertBefore(root, panel.children[0] ?? before);
  }
  insertSectionRows(panel, before, sections, openSection, doc);
  return {
    open: (named) => {
      closeMenus();
      focus = named;
      showContents(undefined);
      view.el.hidden = false;
    },
  };
}
