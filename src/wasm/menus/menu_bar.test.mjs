// menu_bar.test.mjs — menu bar legend sync contract.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import * as menuBar from "./menu_bar.js";
import * as settings from "./settings.js";
import { asFake, commandTable, configTable } from "../test_support.mjs";

const rowLabel = (field) => settings.configRow(configTable, field).label;
const choiceLabel = (field, name) => settings.choiceLabel(configTable, field, name);

function makeBtn() {
  return { disabled: false, textContent: "", setAttribute() {} };
}

/** @returns {Parameters<typeof menuBar.syncMenuBar>[1]} */
function makeControls() {
  return asFake(makeFakeControls());
}

function makeFakeControls() {
  return {
    new: makeBtn(),
    open: makeBtn(),
    import: makeBtn(),
    export: makeBtn(),
    save: makeBtn(),
    saveAs: makeBtn(),
    autoSave: makeBtn(),
    settings: makeBtn(),
    undo: makeBtn(),
    redo: makeBtn(),
    copy: makeBtn(),
    paste: makeBtn(),
    solve: makeBtn(),
    viewSystem: makeBtn(),
    viewLight: makeBtn(),
    viewDark: makeBtn(),
    viewRegion: makeBtn(),
    viewMarks: makeBtn(),
    about: makeBtn(),
  };
}

// ── Game Info and the file label (the same command) follow legend.game_info ──
{
  const controls = makeControls();
  controls.gameInfo = makeBtn();
  controls.currentFile = makeBtn();
  menuBar.syncMenuBar({ game_info: false }, controls, { auto_save: false });
  assert.equal(controls.gameInfo.disabled, true);
  assert.equal(controls.currentFile.disabled, true);
  menuBar.syncMenuBar({ game_info: true }, controls, { auto_save: false });
  assert.equal(controls.gameInfo.disabled, false);
  assert.equal(controls.currentFile.disabled, false);
}

// ── File + Edit items follow legend flags ──
{
  const controls = makeControls();
  menuBar.syncMenuBar(
    {
      new: true,
      open: false,
      save: true,
      save_as: false,
      undo: true,
      redo: false,
    },
    controls,
    { auto_save: false },
  );
  assert.equal(controls.new.disabled, false);
  assert.equal(controls.open.disabled, true);
  assert.equal(controls.save.disabled, false);
  assert.equal(controls.saveAs.disabled, true);
  assert.equal(controls.undo.disabled, false);
  assert.equal(controls.redo.disabled, true);
  assert.equal(controls.solve.disabled, true);
  // Import mirrors legend.import.
  menuBar.syncMenuBar({ import: true }, controls);
  assert.equal(controls.import.disabled, false);
  menuBar.syncMenuBar({ import: false }, controls);
  assert.equal(controls.import.disabled, true);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_EXPORT]: true }, controls);
  assert.equal(controls.export.disabled, false);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_EXPORT]: false }, controls);
  assert.equal(controls.export.disabled, true);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_COPY]: true }, controls);
  assert.equal(controls.copy.disabled, false);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_COPY]: false }, controls);
  assert.equal(controls.copy.disabled, true);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_PASTE]: true }, controls);
  assert.equal(controls.paste.disabled, false);
  menuBar.syncMenuBar({ [menuBar.LEGEND_WIRE_PASTE]: false }, controls);
  assert.equal(controls.paste.disabled, true);
}

{
  const controls = makeControls();
  menuBar.syncMenuBar({ save: false }, controls);
  assert.equal(controls.save.disabled, true, "core's legend turns Save off while Auto Save is on");
}

// ── Auto Save shows its row label and core's word for its value ──
{
  const controls = makeControls();
  menuBar.syncAutoSave(controls, { auto_save: true }, configTable);
  assert.equal(controls.autoSave.textContent, `${rowLabel("auto_save")} (${configTable.on})`);
  menuBar.syncAutoSave(controls, { auto_save: false }, configTable);
  assert.equal(controls.autoSave.textContent, `${rowLabel("auto_save")} (${configTable.off})`);
}

// ── View items that set a Config field carry the table's labels ──
{
  const controls = makeControls();
  menuBar.labelConfigItems(controls, configTable);
  assert.equal(controls.viewSystem.textContent, choiceLabel("theme", "system"));
  assert.equal(controls.viewLight.textContent, choiceLabel("theme", "light"));
  assert.equal(controls.viewDark.textContent, choiceLabel("theme", "dark"));
  assert.equal(controls.viewRegion.textContent, rowLabel("show_region"));
  assert.equal(controls.viewMarks.textContent, rowLabel("show_marks"));
}


{
  const controls = makeControls();
  menuBar.syncMenuBar({}, controls, { auto_pencil: false });
  assert.equal(controls.viewMarks.disabled, false, "Show Pencil Marks is free with Auto Pencil off");
  menuBar.syncMenuBar({}, controls, { auto_pencil: true });
  assert.equal(controls.viewMarks.disabled, true, "Auto Pencil draws its own candidates, so the item is unavailable");
}

{
  const controls = makeControls();
  menuBar.syncMenuBar(
    { new: true, open: true, save: true, save_as: true, undo: false, redo: false, solve: true },
    controls,
  );
  assert.equal(controls.solve.disabled, false);
}

// ── View + Help stay enabled (no legend flags) ──
{
  const controls = makeControls();
  controls.viewLight.disabled = true;
  controls.viewDark.disabled = true;
  controls.viewRegion.disabled = true;
  controls.about.disabled = true;
  menuBar.syncMenuBar({ new: false, open: false, save: false, save_as: false, undo: false, redo: false }, controls);
  assert.equal(controls.viewLight.disabled, false);
  assert.equal(controls.viewDark.disabled, false);
  assert.equal(controls.about.disabled, false);
}

// ── every item that runs a command shows core's label for it; no Quit on web ──
{
  const controls = makeControls();
  menuBar.labelCommandItems(controls, commandTable);
  /** @param {string} tag */
  const label = (tag) => commandTable.rows.find((row) => row.tag === tag).label;
  const items = menuBar.MENU_BAR_MENUS.flatMap((menu) => menu.items).filter((item) => item.tag);
  for (const item of items) {
    if (controls[item.id]) assert.equal(controls[item.id].textContent, label(item.tag), `${item.id} shows core's label`);
  }
  assert.equal(controls.saveAs.textContent, label("save_as"));
  const tags = items.map((item) => item.tag);
  assert.ok(!tags.includes("quit"));
  assert.ok(tags.includes("bookmark"));
  assert.ok(tags.includes("rewind"));
}

// ── the hamburger and gear keep their pictures and take core's label as tooltip and accessible name ──
{
  /** @param {string} name */
  const makeIcon = (name) => ({ name, attrs: {}, setAttribute(key, value) { this.attrs[key] = value; } });
  const hamburger = makeIcon("menu");
  const gear = makeIcon("settings");
  const root = { querySelector: (sel) => ({ "#menu-toggle": hamburger, "#settings-gear": gear })[sel] ?? null };
  menuBar.nameMenuIcons(asFake(root), commandTable);
  assert.equal(hamburger.attrs.title, "Menu");
  assert.equal(hamburger.attrs["aria-label"], "Menu");
  assert.equal(gear.attrs.title, "Settings");
  assert.equal(gear.attrs["aria-label"], "Settings");
}

// ── each menu's title shows core's label for the menu, and the page carries no title text of its own ──
{
  /** @type {Record<string, { textContent: string }>} */
  const triggers = {};
  for (const { name } of menuBar.MENU_BAR_MENUS) triggers[`[data-menu="${name}"] .menu-trigger`] = { textContent: "" };
  const root = { querySelector: (sel) => triggers[sel] ?? null };
  menuBar.labelMenuTitles(asFake(root), commandTable);
  for (const { name, key } of menuBar.MENU_BAR_MENUS) {
    const row = commandTable.rows.find((r) => r.tag === key);
    assert.ok(row.label.length > 0, `${key} has a label in core's table`);
    assert.equal(triggers[`[data-menu="${name}"] .menu-trigger`].textContent, row.label);
  }
  const page = readFileSync(new URL("../artifacts/page.html", import.meta.url), "utf8");
  assert.doesNotMatch(page, /class="menu-trigger"[^>]*>[^<]+</, "no menu title text in page.html");
}

// ── wireMenuBar syncs from session legend on init ──
{
  const controls = makeControls();
  const session = {
    legend: { new: true, open: true, save: true, save_as: true, undo: false, redo: false },
    config: { auto_save: true },
    configTable,
    commandTable,
  };
  menuBar.wireMenuBar(asFake(controls), asFake(session));
  assert.equal(controls.autoSave.textContent, `${rowLabel("auto_save")} (${configTable.on})`);
  assert.equal(controls.undo.disabled, true);
  assert.equal(controls.redo.disabled, true);
  assert.equal(controls.new.disabled, false);
}

// ── collectMenuBarControls resolves menu buttons ──
{
  const root = {
    querySelector(id) {
      return { id, disabled: false };
    },
  };
  const controls = menuBar.collectMenuBarControls(asFake(root));
  assert.equal(controls.new.id, "#file-new");
  assert.equal(controls.undo.id, "#edit-undo");
  assert.equal(controls.about.id, "#help-about");
  assert.equal(controls.deselect, undefined);
  assert.equal(controls.bookmark.id, "#edit-bookmark");
  assert.equal(controls.rewind.id, "#edit-rewind");
}

// ── dropdown panels hidden until menu opened ──
{
  const panels = [];
  const triggers = [];
  const root = {
    querySelectorAll(selector) {
      if (selector !== "#menu-bar .menu") return [];
      return [
        {
          dataset: { open: "false" },
          querySelector(sel) {
            if (sel === ".menu-panel") return panels[0];
            if (sel === ".menu-trigger") return triggers[0];
            return null;
          },
          addEventListener() {},
        },
      ];
    },
    addEventListener() {},
  };
  const panel = { _hidden: false };
  Object.defineProperty(panel, "hidden", {
    get() {
      return this._hidden;
    },
    set(v) {
      this._hidden = v;
    },
  });
  panels.push(panel);
  const triggerListeners = {};
  triggers.push({
    attrs: {},
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    addEventListener(type, fn) {
      triggerListeners[type] = fn;
    },
  });

  const dropdowns = menuBar.wireMenuDropdowns(asFake(root));
  assert.equal(panels[0].hidden, true);
  dropdowns.openMenu(asFake(root.querySelectorAll("#menu-bar .menu")[0]));
  assert.equal(panels[0].hidden, false);
  assert.equal(triggers[0].attrs["aria-expanded"], "true");

  panels[0].hidden = true;
  triggers[0].attrs["aria-expanded"] = "false";
  let prevented = false;
  triggerListeners.mousedown({
    preventDefault() {
      prevented = true;
    },
    stopPropagation() {},
  });
  assert.equal(prevented, true);
  assert.equal(panels[0].hidden, false);

  // A keyboard press on a title arrives as a click with no pointer (detail 0): it toggles the menu.
  const keyboardClick = { stopPropagation() {}, detail: 0 };
  triggerListeners.click(keyboardClick);
  assert.equal(panels[0].hidden, true, "a keyboard press on an open title closes its menu");
  triggerListeners.click(keyboardClick);
  assert.equal(panels[0].hidden, false, "a keyboard press on a closed title opens its menu");
  triggerListeners.click(keyboardClick);
  assert.equal(panels[0].hidden, true);
  triggerListeners.click({ stopPropagation() {}, detail: 1 });
  assert.equal(panels[0].hidden, true, "a mouse click was handled on mousedown and does nothing here");
}

// ── drag across menu triggers while mouse down ──
{
  const menus = [
    { id: "file", dataset: { open: "false" }, panel: { _hidden: true }, trigger: { attrs: {} } },
    { id: "edit", dataset: { open: "false" }, panel: { _hidden: true }, trigger: { attrs: {} } },
  ];
  for (const menu of menus) {
    Object.defineProperty(menu.panel, "hidden", {
      get() {
        return this._hidden;
      },
      set(v) {
        this._hidden = v;
      },
    });
    menu.querySelector = (sel) => {
      if (sel === ".menu-panel") return menu.panel;
      if (sel === ".menu-trigger") return menu.trigger;
      return null;
    };
    menu.trigger.setAttribute = (name, value) => {
      menu.trigger.attrs[name] = value;
    };
    menu.listeners = {};
    menu.addEventListener = (type, fn) => {
      menu.listeners[type] = fn;
    };
  }

  const triggerListeners = [{}, {}];
  for (let i = 0; i < menus.length; i += 1) {
    menus[i].trigger.addEventListener = (type, fn) => {
      triggerListeners[i][type] = fn;
    };
  }

  const docListeners = {};
  const doc = {
    elementFromPoint() {
      return null;
    },
    addEventListener(type, fn, opts) {
      if (type === "mouseup" && opts?.capture) docListeners.mouseup = fn;
    },
  };
  const root = {
    ownerDocument: doc,
    querySelectorAll(selector) {
      if (selector === "#menu-bar .menu") return menus;
      return [];
    },
    addEventListener() {},
  };

  menuBar.wireMenuDropdowns(asFake(root));

  triggerListeners[0].mousedown({ preventDefault() {}, stopPropagation() {}, button: 0 });
  assert.equal(menus[0].panel.hidden, false);
  assert.equal(menus[0].dataset.open, "true");

  menus[1].listeners.mouseenter();
  assert.equal(menus[0].panel.hidden, true);
  assert.equal(menus[1].panel.hidden, false);
  assert.equal(menus[1].dataset.open, "true");

  docListeners.mouseup({ button: 0, target: menus[1].trigger, clientX: 0, clientY: 0 });
  assert.equal(menus[1].panel.hidden, false, "menu stays open after mouseup on trigger");
}

// ── drag File → New: release over item runs its click handler ──
{
  let newClicks = 0;
  const fileTrigger = {
    attrs: {},
    closest(sel) {
      return sel === ".menu-trigger" ? fileTrigger : null;
    },
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
  };
  let fileMenuEl;
  const filePanel = {
    _hidden: false,
    closest(sel) {
      if (sel === ".menu") return fileMenuEl;
      return null;
    },
  };
  Object.defineProperty(filePanel, "hidden", {
    get() {
      return this._hidden;
    },
    set(v) {
      this._hidden = v;
    },
  });
  fileMenuEl = {
    dataset: { open: "false" },
    querySelector(sel) {
      if (sel === ".menu-panel") return filePanel;
      if (sel === ".menu-trigger") return fileTrigger;
      return null;
    },
    addEventListener() {},
  };
  const newBtn = {
    disabled: false,
    closest(sel) {
      if (typeof sel === "string" && sel.includes("menu-panel button")) return newBtn;
      if (sel === ".menu-panel") return filePanel;
      if (sel === ".menu") return fileMenuEl;
      return null;
    },
    click() {
      newClicks += 1;
    },
  };
  const triggerListeners = {};
  fileTrigger.addEventListener = (type, fn) => {
    triggerListeners[type] = fn;
  };
  const docListeners = {};
  const doc = {
    elementFromPoint() {
      return newBtn;
    },
    addEventListener(type, fn, opts) {
      if (type === "mouseup" && opts?.capture) docListeners.mouseup = fn;
    },
  };
  const root = {
    ownerDocument: doc,
    querySelectorAll(sel) {
      return sel === "#menu-bar .menu" ? [fileMenuEl] : [];
    },
    addEventListener() {},
  };
  menuBar.wireMenuDropdowns(asFake(root));
  triggerListeners.mousedown({ preventDefault() {}, stopPropagation() {}, button: 0 });
  filePanel._hidden = false;
  docListeners.mouseup({
    button: 0,
    clientX: 10,
    clientY: 10,
    target: fileTrigger,
  });
  assert.equal(newClicks, 1);
}

// ── clicking a menu action closes the open dropdown ──
{
  const trigger = {
    attrs: {},
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
  };
  const panelListeners = {};
  const panel = {
    _hidden: true,
    addEventListener(type, fn) {
      panelListeners[type] = fn;
    },
  };
  Object.defineProperty(panel, "hidden", {
    get() {
      return this._hidden;
    },
    set(v) {
      this._hidden = v;
    },
  });
  const menu = {
    dataset: { open: "false" },
    querySelector(sel) {
      if (sel === ".menu-panel") return panel;
      if (sel === ".menu-trigger") return trigger;
      return null;
    },
    addEventListener() {},
  };
  trigger.addEventListener = () => {};
  const root = {
    querySelectorAll(sel) {
      return sel === "#menu-bar .menu" ? [menu] : [];
    },
    addEventListener() {},
  };
  const dropdowns = menuBar.wireMenuDropdowns(asFake(root));
  dropdowns.openMenu(asFake(menu));
  assert.equal(menu.dataset.open, "true");
  assert.equal(panel.hidden, false);
  const action = {
    disabled: false,
    closest(sel) {
      if (typeof sel === "string" && sel.includes("menu-panel button")) return action;
      return null;
    },
  };
  panelListeners.click({ stopPropagation() {}, target: action });
  assert.equal(menu.dataset.open, "false");
  assert.equal(panel.hidden, true);
}

// ── File menu groups: New/Open/Save, then Import/Export, then Settings ──
{
  const html = readFileSync(new URL("../artifacts/page.html", import.meta.url), "utf8");
  const panel = html.match(/<div class="menu-panel" id="menu-file-panel"[^>]*>([\s\S]*?)\n\s*<\/div>\n/)?.[1];
  assert.ok(panel, "page.html has the File menu panel");
  const entries = [...panel.matchAll(/<button[^>]*id="([^"]+)"|role="separator"/g)].map((m) => m[1] ?? "|");
  assert.deepEqual(entries, [
    "file-new", "file-open", "file-save", "file-save-as", "file-auto-save",
    "|", "file-import", "file-export",
    "|", "file-settings",
  ]);
  // A separator is a plain div, so the item selectors that drive clicks and drag-release never match it.
  assert.ok(!/<button[^>]*role="separator"/.test(panel));
}

// ── The menu titles sit behind the hamburger: it shows and hides them, and closeAll collapses them ──
{
  const bar = { dataset: {} };
  const listeners = {};
  const toggle = {
    attrs: {},
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    addEventListener(type, fn) {
      listeners[type] = fn;
    },
  };
  const root = {
    querySelector(sel) {
      if (sel === "#menu-toggle") return toggle;
      if (sel === "#menu-bar") return bar;
      return null;
    },
    querySelectorAll: () => [],
    addEventListener() {},
  };
  const dropdowns = menuBar.wireMenuDropdowns(asFake(root));
  assert.equal(bar.dataset.expanded, "false", "the titles start hidden");
  assert.equal(toggle.attrs["aria-expanded"], "false");
  listeners.click({ stopPropagation() {} });
  assert.equal(bar.dataset.expanded, "true", "the hamburger shows the titles");
  assert.equal(toggle.attrs["aria-expanded"], "true");
  listeners.click({ stopPropagation() {} });
  assert.equal(bar.dataset.expanded, "false", "the hamburger hides them again");
  listeners.click({ stopPropagation() {} });
  dropdowns.closeAll();
  assert.equal(bar.dataset.expanded, "false", "closeAll collapses the titles");
}

// ── The menubar is opaque: page content must never show through it ──
{
  const html = readFileSync(new URL("../artifacts/page.html", import.meta.url), "utf8");
  const rule = html.match(/\n\s*#menu-bar \{([\s\S]*?)\n\s*\}/)?.[1];
  assert.ok(rule, "page.html has the #menu-bar rule");
  const background = rule.match(/(?:^|\s)background(?:-color)?:\s*([^;]+);/)?.[1].trim();
  assert.ok(background, "#menu-bar declares a background");
  const transparent = /^(?:transparent|none|initial|unset)$/i.test(background) || /rgba?\([^)]*,\s*0(?:\.0+)?\s*\)$/.test(background);
  assert.ok(!transparent, `#menu-bar background must not be transparent (got ${background})`);
}

// ── The platform lists its extra Help rows on the page global; no list means no rows ──
{
  assert.deepEqual(menuBar.platformMenuRows({}), []);
  const row = { id: "rate", label: "Rate Me", onClick() {} };
  assert.deepEqual(menuBar.platformMenuRows({ platformMenuRows: [row] }), [row]);
}

// ── Platform rows follow a divider in the Help panel; a divider is not a button; no rows, no divider ──
{
  const makeEl = (tag) => ({
    tag,
    attrs: {},
    listeners: {},
    textContent: "",
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    addEventListener(type, fn) {
      this.listeners[type] = fn;
    },
  });
  const doc = { createElement: makeEl };
  const makePanel = () => ({ children: [], append(...els) { this.children.push(...els); } });

  const empty = makePanel();
  menuBar.appendPlatformRows(empty, [], asFake(doc));
  assert.equal(empty.children.length, 0, "no rows: the panel is unchanged, no divider");

  let clicks = 0;
  const panel = makePanel();
  const rows = [{ id: "rate", label: "Rate Me", onClick: () => (clicks += 1) }];
  menuBar.appendPlatformRows(panel, rows, asFake(doc));
  const [divider, button] = panel.children;
  assert.equal(panel.children.length, 2);
  assert.equal(divider.attrs.role, "separator");
  assert.notEqual(divider.tag, "button", "the divider is not a button: no Tab stop, no click");
  assert.equal(button.tag, "button");
  assert.equal(button.attrs.role, "menuitem", "same role as About, so drag-release and close-on-click apply");
  assert.equal(button.id, "rate");
  assert.equal(button.textContent, "Rate Me");
  button.listeners.click();
  assert.equal(clicks, 1);
}

// ── Releasing a drag over an appended platform row runs its handler ──
{
  const makeButton = (tag) => {
    const button = {
      tag,
      attrs: {},
      listeners: {},
      textContent: "",
      disabled: false,
      setAttribute(name, value) {
        this.attrs[name] = value;
      },
      addEventListener(type, fn) {
        this.listeners[type] = fn;
      },
      closest(sel) {
        if (sel === ".menu-panel") return helpPanel;
        return typeof sel === "string" && sel.includes("menu-panel button") ? button : null;
      },
      click() {
        this.listeners.click();
      },
    };
    return button;
  };
  const helpTrigger = { attrs: {}, setAttribute() {}, closest: (sel) => (sel === ".menu-trigger" ? helpTrigger : null) };
  const helpPanel = { hidden: false, children: [], append(...els) { this.children.push(...els); } };
  const helpMenu = {
    dataset: { open: "false" },
    querySelector: (sel) => (sel === ".menu-panel" ? helpPanel : sel === ".menu-trigger" ? helpTrigger : null),
    addEventListener() {},
  };
  helpPanel.closest = (sel) => (sel === ".menu" ? helpMenu : null);

  let rowClicks = 0;
  const rows = [{ id: "rate", label: "Rate Me", onClick: () => (rowClicks += 1) }];
  menuBar.appendPlatformRows(helpPanel, rows, asFake({ createElement: makeButton }));
  const row = helpPanel.children[1];

  const triggerListeners = {};
  helpTrigger.addEventListener = (type, fn) => {
    triggerListeners[type] = fn;
  };
  const docListeners = {};
  // The pointer is over the row, not the trigger, as in a real drag-release.
  const doc = {
    elementFromPoint: () => row,
    addEventListener(type, fn, opts) {
      if (type === "mouseup" && opts?.capture) docListeners.mouseup = fn;
    },
  };
  const root = {
    ownerDocument: doc,
    querySelectorAll: (sel) => (sel === "#menu-bar .menu" ? [helpMenu] : []),
    addEventListener() {},
  };
  menuBar.wireMenuDropdowns(asFake(root));
  triggerListeners.mousedown({ preventDefault() {}, stopPropagation() {}, button: 0 });
  helpPanel.hidden = false;
  docListeners.mouseup({ button: 0, clientX: 10, clientY: 10, target: helpTrigger });
  assert.equal(rowClicks, 1, "the row's handler ran on drag-release");
}

// ── wireMenuBar puts the platform's rows under Help; with none listed the panel is untouched ──
{
  const makeEl = (tag) => ({ tag, setAttribute() {}, addEventListener() {} });
  const wireWith = (win) => {
    const helpPanel = { children: [], append(...els) { this.children.push(...els); } };
    const root = {
      ownerDocument: { createElement: makeEl, addEventListener() {} },
      createElement: makeEl,
      querySelectorAll: () => [],
      querySelector: (sel) => (sel === "#menu-help-panel" ? helpPanel : null),
      addEventListener() {},
    };
    const session = { legend: {}, config: { auto_save: false }, configTable, commandTable };
    menuBar.wireMenuBar(asFake(makeFakeControls()), asFake(session), asFake(root), asFake(win));
    return helpPanel;
  };
  assert.equal(wireWith({}).children.length, 0, "web lists no rows: Help is unchanged");
  const rows = [{ id: "rate", label: "Rate Me", onClick() {} }];
  assert.equal(wireWith({ platformMenuRows: rows }).children.length, 2, "a divider and the row");
}

console.log("menu_bar.test.mjs OK");
