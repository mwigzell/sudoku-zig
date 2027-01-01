// web_file_menu.js — the browser's File menu: Import and Export each hold a Puzzle and a Saved game item.

import { OWN_LABEL } from "./menu_bar.js";

/** @typedef {import("../types").MenuBarControls} MenuBarControls */

/** Submenus the browser shows; `items` name the existing File controls, moved in order under the label. */
const SUBMENUS = [
  {
    label: "Import",
    items: [
      { control: "import", label: "Puzzle…" },
      { control: "open", label: "Saved game…" },
    ],
  },
  {
    label: "Export",
    items: [
      { control: "export", label: "Puzzle…" },
      { control: "saveAs", label: "Saved game…" },
    ],
  },
];

/**
 * One submenu: a trigger over a fly-out panel holding `items`.
 * @param {string} label
 * @param {(tag: string) => HTMLElement} createElement
 */
function buildSubmenu(label, createElement) {
  const el = createElement("div");
  el.className = "menu-sub";
  // A div, not a button: the dropdown closes on a click of any menu button; this only opens its panel.
  const trigger = createElement("div");
  trigger.className = "menu-sub-trigger";
  trigger.setAttribute("tabindex", "0");
  trigger.setAttribute("role", "menuitem");
  trigger.setAttribute("aria-haspopup", "menu");
  trigger.textContent = label;
  const panel = createElement("div");
  panel.className = "menu-subpanel";
  panel.setAttribute("role", "menu");
  el.append(trigger, panel);
  return { el, panel };
}

/**
 * Move the File items into Import and Export submenus, each at the place of its first item,
 * and relabel them. The controls keep their identity, so their wiring is unchanged.
 * @param {Partial<MenuBarControls>} controls
 * @param {(tag: string) => HTMLElement} createElement
 * @returns {{ label: string, el: HTMLElement }[]}
 */
export function groupFileItems(controls, createElement) {
  return SUBMENUS.map((spec) => {
    const { el, panel } = buildSubmenu(spec.label, createElement);
    const first = controls[/** @type {keyof MenuBarControls} */ (spec.items[0].control)];
    first?.before(el);
    for (const item of spec.items) {
      const control = controls[/** @type {keyof MenuBarControls} */ (item.control)];
      if (!control) continue;
      control.textContent = item.label;
      // The menubar labels command items from core's table; these words belong to the page.
      control.dataset[OWN_LABEL] = "true";
      panel.append(control);
    }
    return { label: spec.label, el };
  });
}
