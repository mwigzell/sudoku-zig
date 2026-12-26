// menu_bar.js — top menu bar: legend-driven enablement; Config items labelled from core's config table.

import * as settings from "./settings.js";
import * as menuKeys from "./menu_keys.js";
import * as faces from "../faces.js";

/** @typedef {import("../types").Config} Config */
/** @typedef {import("../types").ConfigTable} ConfigTable */

/** Wasm legend JSON key — pairs with Zig `Legend.@"export"` / `CommandTag.@"export"` (see legend.zig). */
export const LEGEND_WIRE_EXPORT = "export";
export const LEGEND_WIRE_OPEN = "open";
export const LEGEND_WIRE_IMPORT = "import";
export const LEGEND_WIRE_SAVE = "save";
export const LEGEND_WIRE_SAVE_AS = "save_as";
export const LEGEND_WIRE_COPY = "copy";
export const LEGEND_WIRE_PASTE = "paste";
export const LEGEND_WIRE_GAME_INFO = "game_info";

/**
 * Web menu skeleton — no Quit (legend.quit ignored on web). The words come from core: a menu's `key` names its
 * title in the command table (`labelMenuTitles`), an item's `tag` its row (`labelCommandItems`); the View items and Auto Save take theirs from the config table.
 */
export const MENU_BAR_MENUS = [
  {
    name: "file",
    key: "menu_file",
    items: [
      { id: "new", tag: "new", legendKey: "new" },
      { id: "open", tag: "open", legendKey: LEGEND_WIRE_OPEN },
      { id: "import", tag: "import", legendKey: LEGEND_WIRE_IMPORT },
      { id: "export", tag: "export", legendKey: LEGEND_WIRE_EXPORT },
      { id: "save", tag: "save", legendKey: LEGEND_WIRE_SAVE },
      { id: "saveAs", tag: "save_as", legendKey: LEGEND_WIRE_SAVE_AS },
      { id: "gameInfo", tag: "game_info", legendKey: LEGEND_WIRE_GAME_INFO },
      { id: "autoSave" },
      { id: "settings", tag: "settings" },
    ],
  },
  {
    name: "edit",
    key: "menu_edit",
    items: [
      { id: "undo", tag: "undo", legendKey: "undo" },
      { id: "redo", tag: "redo", legendKey: "redo" },
      // Pinning is always possible; Rewind greys through core's legend flag.
      { id: "bookmark", tag: "bookmark" },
      { id: "rewind", tag: "rewind", legendKey: "rewind" },
      { id: "copy", tag: "copy", legendKey: LEGEND_WIRE_COPY },
      { id: "paste", tag: "paste", legendKey: LEGEND_WIRE_PASTE },
      { id: "solve", tag: "solve", legendKey: "solve" },
      { id: "hint", tag: "hint", legendKey: "hint" },
    ],
  },
  {
    name: "view",
    key: "menu_view",
    items: [{ id: "viewSystem" }, { id: "viewLight" }, { id: "viewDark" }, { id: "viewRegion" }, { id: "viewMarks" }],
  },
  {
    name: "help",
    key: "menu_help",
    items: [{ id: "about", tag: "about" }],
  },
];

/**
 * The extra Help rows the platform listed on the page global; none where it lists none (web).
 * @param {{ platformMenuRows?: import("../types").PlatformMenuRow[] }} win the page's global object
 * @returns {import("../types").PlatformMenuRow[]}
 */
export function platformMenuRows(win) {
  return win.platformMenuRows ?? [];
}

/**
 * Append the platform's rows to a menu panel, after a divider that keeps them apart from the shell's own
 * items. The rows are menuitem buttons like About, so drag-release and close-on-click already apply to them;
 * the divider is not a button. No rows adds nothing, not even the divider.
 * @param {{ append: (...els: any[]) => void }} panel
 * @param {import("../types").PlatformMenuRow[]} rows
 * @param {Document} doc
 */
export function appendPlatformRows(panel, rows, doc) {
  if (rows.length === 0) return;
  const divider = doc.createElement("div");
  divider.setAttribute("role", "separator");
  divider.className = "menu-divider";
  panel.append(divider);
  for (const row of rows) {
    const button = doc.createElement("button");
    button.type = "button";
    button.setAttribute("role", "menuitem");
    button.id = row.id;
    button.textContent = row.label;
    button.addEventListener("click", row.onClick);
    panel.append(button);
  }
}

/**
 * Mirror wasm Legend flags onto File + Edit controls. View/Help stay enabled, except View →
 * Show Pencil Marks while Auto Pencil is on: core draws its candidates there, so the player's
 * setting has no pick to make.
 * @param {Record<string, boolean>} legend
 * @param {Record<string, HTMLButtonElement | null | undefined>} controls
 * @param {import("../types").Config} [config]
 */
export function syncMenuBar(legend, controls, config) {
  for (const menu of MENU_BAR_MENUS) {
    for (const item of menu.items) {
      if (!item.legendKey) continue;
      const control = controls[item.id];
      if (control) control.disabled = !legend[item.legendKey];
    }
  }
  // The file label is the same command as View → Game Info, so it greys with it.
  if (controls.currentFile) controls.currentFile.disabled = !legend[LEGEND_WIRE_GAME_INFO];
  if (controls.viewSystem) controls.viewSystem.disabled = false;
  if (controls.viewLight) controls.viewLight.disabled = false;
  if (controls.viewDark) controls.viewDark.disabled = false;
  if (controls.viewRegion) controls.viewRegion.disabled = false;
  if (controls.viewMarks) controls.viewMarks.disabled = config?.auto_pencil === true;
  if (controls.about) controls.about.disabled = false;
  if (controls.settings) controls.settings.disabled = false;
}

/**
 * File → Auto Save shows its row label and core's word for the current value, e.g. "Auto Save (On)".
 * @param {{ autoSave?: HTMLButtonElement | null }} controls
 * @param {Config} config
 * @param {ConfigTable} table
 */
export function syncAutoSave(controls, config, table) {
  if (!controls.autoSave) return;
  const on = config?.auto_save === true;
  controls.autoSave.disabled = false;
  controls.autoSave.setAttribute("aria-checked", on ? "true" : "false");
  controls.autoSave.textContent = `${settings.configRow(table, settings.AUTO_SAVE_FIELD).label} (${settings.onOffLabel(table, on)})`;
}

/**
 * Every menu item that runs a command (or opens Settings or About) shows core's label for it.
 * @param {Record<string, HTMLButtonElement | null | undefined>} controls
 * @param {import("../types").CommandTable} table core's command table
 */
export function labelCommandItems(controls, table) {
  for (const menu of MENU_BAR_MENUS) {
    for (const item of menu.items) {
      if (!item.tag) continue;
      const control = controls[item.id];
      const face = faces.commandFace(table, item.tag);
      if (control && face) control.textContent = face.label;
    }
  }
}

/**
 * Each menu's title button shows core's label for the menu: `name` is the page's `data-menu`, `key` its entry
 * in the command table.
 * @param {ParentNode} root
 * @param {import("../types").CommandTable} table core's command table
 */
export function labelMenuTitles(root, table) {
  for (const { name, key } of MENU_BAR_MENUS) {
    const trigger = root.querySelector(`[data-menu="${name}"] .menu-trigger`);
    const face = faces.commandFace(table, key);
    if (trigger && face) trigger.textContent = face.label;
  }
}

/** The menubar's two icon buttons and the command-table row each one is named from. */
const MENU_ICON_ROWS = [
  { selector: "#menu-toggle", tag: "menu" },
  { selector: "#settings-gear", tag: "settings" },
];

/**
 * The hamburger and gear keep their pictures; core's label is their tooltip and accessible name.
 * @param {ParentNode} root
 * @param {import("../types").CommandTable} table core's command table
 */
export function nameMenuIcons(root, table) {
  for (const { selector, tag } of MENU_ICON_ROWS) {
    const control = /** @type {HTMLElement | null} */ (root.querySelector(selector));
    const face = faces.commandFace(table, tag);
    if (control && face) faces.name(control, face);
  }
}

/**
 * View items that set a Config field carry the table's words: the theme choices and the on/off rows.
 * @param {{ viewSystem?: HTMLButtonElement | null, viewLight?: HTMLButtonElement | null, viewDark?: HTMLButtonElement | null, viewRegion?: HTMLButtonElement | null, viewMarks?: HTMLButtonElement | null }} controls
 * @param {ConfigTable} table
 */
export function labelConfigItems(controls, table) {
  const themeItems = { system: controls.viewSystem, light: controls.viewLight, dark: controls.viewDark };
  for (const [name, el] of Object.entries(themeItems)) {
    if (el) el.textContent = settings.choiceLabel(table, settings.THEME_FIELD, name);
  }
  if (controls.viewRegion) controls.viewRegion.textContent = settings.configRow(table, settings.SHOW_REGION_FIELD).label;
  if (controls.viewMarks) controls.viewMarks.textContent = settings.configRow(table, settings.SHOW_MARKS_FIELD).label;
}

/**
 * The page's button for a selector, or null. The shell's menu items are all `<button>`s.
 * @param {ParentNode} root
 * @param {string} selector
 * @returns {HTMLButtonElement | null}
 */
function menuButton(root, selector) {
  return /** @type {HTMLButtonElement | null} */ (root.querySelector(selector));
}

/**
 * Resolve menu control elements from the page shell.
 * @param {ParentNode} root
 */
export function collectMenuBarControls(root) {
  /** @param {string} id */
  const byId = (id) => menuButton(root, `#${id}`);
  return {
    new: byId("file-new"),
    open: byId("file-open"),
    import: byId("file-import"),
    export: byId("file-export"),
    save: byId("file-save"),
    saveAs: byId("file-save-as"),
    autoSave: byId("file-auto-save"),
    gameInfo: byId("view-game-info"),
    settings: byId("file-settings"),
    currentFile: byId("current-file-desktop"),
    undo: byId("edit-undo"),
    redo: byId("edit-redo"),
    bookmark: byId("edit-bookmark"),
    rewind: byId("edit-rewind"),
    copy: byId("edit-copy"),
    paste: byId("edit-paste"),
    solve: byId("edit-solve"),
    hint: byId("edit-hint"),
    viewSystem: byId("view-system"),
    viewLight: byId("view-light"),
    viewDark: byId("view-dark"),
    viewRegion: byId("view-region"),
    viewMarks: byId("view-marks"),
    about: byId("help-about"),
  };
}

/**
 * Menubar dropdowns: open on mousedown, drag across titles, release on an item to run it; Escape or a click outside closes.
 * The titles sit behind the hamburger (`#menu-toggle`): it shows them, and closing everything hides them again.
 * @param {Document} [root]
 */
export function wireMenuDropdowns(root = document) {
  const menus = /** @type {HTMLElement[]} */ ([...root.querySelectorAll("#menu-bar .menu")]);
  /** @param {HTMLElement} menu */
  const panelOf = (menu) => /** @type {HTMLElement | null} */ (menu.querySelector(".menu-panel"));

  const bar = /** @type {HTMLElement | null} */ (root.querySelector?.("#menu-bar") ?? null);
  const toggle = /** @type {HTMLElement | null} */ (root.querySelector?.("#menu-toggle") ?? null);

  /** Show or hide the menu titles behind the hamburger. @param {boolean} expanded */
  const setTitlesExpanded = (expanded) => {
    if (bar) bar.dataset.expanded = expanded ? "true" : "false";
    toggle?.setAttribute("aria-expanded", expanded ? "true" : "false");
  };

  /** Close every dropdown panel; the titles stay as they are. */
  const closePanels = () => {
    for (const menu of menus) {
      menu.dataset.open = "false";
      const panel = panelOf(menu);
      const trigger = menu.querySelector(".menu-trigger");
      if (panel) panel.hidden = true;
      if (trigger) trigger.setAttribute("aria-expanded", "false");
    }
  };

  /** Close every panel and hide the titles behind the hamburger. */
  const closeAll = () => {
    closePanels();
    setTitlesExpanded(false);
  };

  /** @param {HTMLElement} menu */
  const openMenu = (menu) => {
    closePanels();
    menu.dataset.open = "true";
    const panel = panelOf(menu);
    const trigger = menu.querySelector(".menu-trigger");
    if (panel) panel.hidden = false;
    if (trigger) trigger.setAttribute("aria-expanded", "true");
  };

  /** True while the primary button is down after a menu-trigger press — enables drag-across. */
  let barDragging = false;
  /** Trigger pressed while its menu was open; mouseup on that same trigger toggles closed. */
  /** @type {Element | null} */
  let pendingCloseTrigger = null;

  /** @param {Event} event */
  const endBarDrag = (event) => {
    if (pendingCloseTrigger && event.target === pendingCloseTrigger) closeAll();
    barDragging = false;
    pendingCloseTrigger = null;
  };

  const doc = root.ownerDocument ?? globalThis.document;
  const panelItemSelector = menuKeys.MENU_ITEM_SELECTOR;

  /** Trigger mousedown suppresses the item's native click — activate release target ourselves. */
  /** @param {MouseEvent} event */
  const activateDragReleaseMenuItem = (event) => {
    if (!barDragging || event.button !== 0) return;
    if (typeof doc.elementFromPoint !== "function") return;
    const hit = doc.elementFromPoint(event.clientX, event.clientY);
    const item = /** @type {HTMLButtonElement | null} */ (hit?.closest?.(panelItemSelector) ?? null);
    if (!item || item.disabled) return;
    const panel = /** @type {HTMLElement | null} */ (item.closest?.(".menu-panel"));
    if (!panel || panel.hidden) return;
    const menu = /** @type {HTMLElement | null} */ (panel.closest?.(".menu"));
    if (menu?.dataset?.open !== "true") return;
    item.click();
  };

  /** @param {MouseEvent} event */
  const onBarMouseUp = (event) => {
    activateDragReleaseMenuItem(event);
    endBarDrag(event);
  };

  if (doc?.addEventListener) {
    doc.addEventListener("mouseup", onBarMouseUp, { capture: true });
  } else {
    root.addEventListener?.("mouseup", onBarMouseUp);
  }

  for (const menu of menus) {
    const trigger = menu.querySelector(".menu-trigger");
    trigger?.addEventListener("mousedown", (event) => {
      event.preventDefault();
      event.stopPropagation();
      barDragging = true;
      if (menu.dataset.open === "true") pendingCloseTrigger = trigger;
      else {
        pendingCloseTrigger = null;
        openMenu(menu);
      }
    });
    // Drag across menu titles switches the open panel.
    menu.addEventListener("mouseenter", () => {
      if (!barDragging) return;
      openMenu(menu);
    });
    // Swallow the click that follows mousedown so root click does not instantly close. A keyboard activation
    // arrives as a click with no pointer (detail 0): it toggles this menu, as mousedown does for the mouse.
    trigger?.addEventListener("click", (event) => {
      event.stopPropagation();
      if (/** @type {MouseEvent} */ (event).detail > 0) return;
      if (menu.dataset.open === "true") closePanels();
      else openMenu(menu);
    });
    const panel = menu.querySelector(".menu-panel");
    panel?.addEventListener?.("click", (event) => {
      event.stopPropagation();
      // Menu actions should always dismiss the dropdown after activation.
      const target = /** @type {Element | null} */ (event.target);
      const item = /** @type {HTMLButtonElement | null} */ (target?.closest?.(panelItemSelector) ?? null);
      if (item && !item.disabled) closeAll();
    });
  }

  /** Show the titles, or hide them when already shown. */
  const toggleTitles = () => {
    if (bar?.dataset.expanded === "true") closeAll();
    else setTitlesExpanded(true);
  };
  // Like a title, the hamburger opens on mousedown so the player can drag from it across the titles.
  toggle?.addEventListener("mousedown", (event) => {
    event.preventDefault();
    event.stopPropagation();
    barDragging = true;
    toggleTitles();
  });
  // A keyboard activation arrives as a click with no pointer (detail 0); a mouse click was handled on mousedown.
  toggle?.addEventListener("click", (event) => {
    event.stopPropagation();
    if (event.detail > 0) return;
    toggleTitles();
  });

  // Wired before the Escape handler below: Escape on an item moves focus to its title before the panel hides.
  menuKeys.wireMenuKeys(root, menus, openMenu);
  root.addEventListener("click", () => closeAll());
  root.addEventListener("keydown", (event) => {
    if (event.key === "Escape") closeAll();
  });

  closeAll();
  return { closeAll, openMenu };
}

/**
 * Wire the dropdowns, label the Config items from the table, and keep enablement and Auto Save in step with the session.
 * @param {import("../types").MenuBarControls} controls
 * @param {import("../types").WebSession} session
 * @param {Document} [root]
 * @param {typeof globalThis} [win] where the platform lists its extra Help rows
 */
export function wireMenuBar(controls, session, root, win = globalThis) {
  const dropdowns = root ? wireMenuDropdowns(root) : null;
  const helpPanel = root?.querySelector("#menu-help-panel");
  if (root && helpPanel) appendPlatformRows(helpPanel, platformMenuRows(win), root);
  labelConfigItems(controls, session.configTable);
  labelCommandItems(controls, session.commandTable);
  if (root) nameMenuIcons(root, session.commandTable);
  if (root) labelMenuTitles(root, session.commandTable);
  const sync = () => {
    syncMenuBar(session.legend, controls, session.config);
    syncAutoSave(controls, session.config, session.configTable);
  };
  sync();
  return { sync, closeAll: () => dropdowns?.closeAll() };
}
