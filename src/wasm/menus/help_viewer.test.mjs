// help_viewer.test.mjs — Help viewer contract: section rows, contents, one entry, Back routing.

import assert from "node:assert/strict";
import * as helpViewer from "./help_viewer.js";
import * as stepRunner from "../flows/step_runner.js";
import { asFake, loadGame, startNewGame } from "../test_support.mjs";

const CONTENTS = {
  sections: [
    { id: "rules", title: "Rules", entries: [{ id: "rules", title: "The Rules" }] },
    {
      id: "features",
      title: "Features",
      entries: [
        { id: "pencil", title: "Pencil marks" },
        { id: "hint", title: "Hint" },
      ],
    },
  ],
};

function makeEl(tag = "div") {
  return {
    tag,
    attrs: {},
    listeners: {},
    children: [],
    hidden: false,
    _text: "",
    // Setting the text replaces the content, so it empties the children as the DOM does.
    get textContent() {
      return this._text;
    },
    set textContent(value) {
      this._text = value;
      this.children.length = 0;
    },
    innerHTML: "",
    scrollTop: 5,
    scrolled: false,
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    removeAttribute(name) {
      delete this.attrs[name];
    },
    addEventListener(type, fn) {
      this.listeners[type] = fn;
    },
    parent: null,
    append(...els) {
      for (const el of els) el.parent = this;
      this.children.push(...els);
    },
    insertBefore(el, ref) {
      el.parent = this;
      const at = ref ? this.children.indexOf(ref) : -1;
      if (at < 0) this.children.push(el);
      else this.children.splice(at, 0, el);
    },
    remove() {
      const siblings = this.parent?.children ?? [];
      const at = siblings.indexOf(this);
      if (at >= 0) siblings.splice(at, 1);
    },
    scrollIntoView() {
      this.scrolled = true;
    },
  };
}

function makeView() {
  const view = {
    el: makeEl(),
    titleEl: makeEl("h2"),
    tocEl: makeEl("nav"),
    bodyEl: makeEl("article"),
    contentsBtn: makeEl("button"),
    closeBtn: makeEl("button"),
  };
  view.el.hidden = true;
  view.titleEl.textContent = "Help";
  view.contentsBtn.hidden = true;
  view.closeBtn.attrs["data-back"] = "";
  return view;
}

function wire(game) {
  const view = makeView();
  const about = makeEl("button");
  const panel = makeEl();
  panel.append(about);
  let menusClosed = 0;
  const viewer = helpViewer.wireHelpViewer({
    game: asFake(game),
    view: asFake(view),
    panel: asFake(panel),
    before: asFake(about),
    closeMenus: () => (menusClosed += 1),
    doc: asFake({ createElement: makeEl }),
  });
  return { view, panel, about, viewer, closed: () => menusClosed };
}

const game = {
  getHelpContents: () => CONTENTS,
  getHelpEntry: (id) => ({ ok: true, id, title: `Title ${id}`, html: `<p>body ${id}</p>` }),
};

// ── one menu row per section, in front of About ──
{
  const { panel, about } = wire(game);
  const rows = panel.children.slice(0, -1);
  assert.deepEqual(
    rows.map((row) => row.textContent),
    ["Rules", "Features"],
  );
  assert.equal(panel.children.at(-1), about, "About stays last");
  assert.ok(rows.every((row) => row.attrs.role === "menuitem" && row.tag === "button"));
}

// ── a section of one entry opens that entry; a longer one opens the contents ──
{
  const { view, panel } = wire(game);
  panel.children[0].listeners.click();
  assert.equal(view.el.hidden, false);
  assert.equal(view.bodyEl.innerHTML, "<p>body rules</p>", "Rules has one entry: it opens straight to it");
  assert.equal(view.tocEl.hidden, true);
  assert.ok("data-back" in view.contentsBtn.attrs, "Back from it goes to the contents");

  view.contentsBtn.listeners.click();
  assert.equal(view.tocEl.hidden, false);
  view.closeBtn.listeners.click();
  panel.children[1].listeners.click();
  assert.equal(view.tocEl.hidden, false, "Features has several entries: it opens the contents");
  assert.equal(view.bodyEl.hidden, true);
}

// ── a section's row opens the viewer on the contents, scrolled to that section ──
{
  const { view, panel, closed } = wire(game);
  panel.children[1].listeners.click();
  assert.equal(view.el.hidden, false);
  assert.equal(view.tocEl.hidden, false);
  assert.equal(view.bodyEl.hidden, true);
  assert.equal(closed(), 1, "the menu closes");
  assert.equal(view.tocEl.children[1].scrolled, true, "the Features section is scrolled to");
  assert.equal(view.tocEl.children[0].scrolled, false);
}

// ── the contents list every section with its entries by title ──
{
  const { view, viewer } = wire(game);
  viewer.open(null);
  const [, features] = view.tocEl.children;
  const [heading, ...buttons] = features.children;
  assert.equal(heading.textContent, "Features");
  assert.deepEqual(
    buttons.map((button) => button.textContent),
    ["Pencil marks", "Hint"],
  );
}

// ── an entry shows core's HTML alone; Back (data-back) is the Contents button until it returns ──
{
  const { view, panel } = wire(game);
  panel.children[1].listeners.click();
  assert.ok("data-back" in view.closeBtn.attrs, "on the contents Back presses Close");
  assert.ok(!("data-back" in view.contentsBtn.attrs));

  view.tocEl.children[1].children[2].listeners.click();
  assert.equal(view.bodyEl.innerHTML, "<p>body hint</p>");
  assert.equal(view.bodyEl.scrollTop, 0, "an entry opens at its top");
  assert.equal(view.titleEl.textContent, "Title hint");
  assert.equal(view.tocEl.hidden, true, "never contents and entry side by side");
  assert.equal(view.contentsBtn.hidden, false);
  assert.ok("data-back" in view.contentsBtn.attrs, "on an entry Back presses Contents");
  assert.ok(!("data-back" in view.closeBtn.attrs));

  view.contentsBtn.listeners.click();
  assert.equal(view.titleEl.textContent, "Help");
  assert.equal(view.tocEl.hidden, false);
  assert.equal(view.contentsBtn.hidden, true);
  assert.ok("data-back" in view.closeBtn.attrs);
}

// ── Close hides the viewer; the next open starts on the contents ──
{
  const { view, panel } = wire(game);
  panel.children[1].listeners.click();
  view.tocEl.children[0].children[1].listeners.click();
  view.closeBtn.listeners.click();
  assert.equal(view.el.hidden, true);
  panel.children[1].listeners.click();
  assert.equal(view.tocEl.hidden, false);
  assert.equal(view.bodyEl.hidden, true);
}

// ── an unknown entry changes nothing ──
{
  const { view, panel } = wire({ ...game, getHelpEntry: () => ({ ok: false }) });
  panel.children[0].listeners.click();
  view.tocEl.children[0].children[1].listeners.click();
  assert.equal(view.tocEl.hidden, false);
  assert.equal(view.bodyEl.hidden, true, "a refused entry falls back to the contents");
}

// ── the Help row sends core the Help command; core's show_help step opens the viewer with the entry first ──
{
  let pressed = 0;
  const asked = [];
  const view = makeView();
  const about = makeEl("button");
  const panel = makeEl();
  panel.append(about);
  const withFocus = {
    ...game,
    getHelpContents: (focus = null) => ({ ...CONTENTS, focus: focus ? { id: focus, title: `Title ${focus}` } : null }),
  };
  const viewer = helpViewer.wireHelpViewer({
    game: asFake({ ...withFocus, getHelpContents: (focus) => (asked.push(focus), withFocus.getHelpContents(focus)) }),
    view: asFake(view),
    panel: asFake(panel),
    before: asFake(about),
    closeMenus: () => {},
    doc: asFake({ createElement: makeEl }),
    rootLabel: "Help label from core",
    onRoot: () => (pressed += 1),
  });
  const root = panel.children[0];
  assert.equal(root.textContent, "Help label from core");
  assert.equal(root.id, helpViewer.HELP_ROOT_ID);
  root.listeners.click();
  assert.equal(pressed, 1, "the row runs the Help command");
  assert.equal(view.el.hidden, true, "the row opens nothing itself: core's step does");

  viewer.open(null);
  assert.equal(view.el.hidden, false);
  assert.equal(view.tocEl.children.length, 2, "no entry named: the sections only");

  viewer.open("pencil");
  assert.equal(view.tocEl.children.length, 3);
  const top = view.tocEl.children[0];
  assert.equal(top.textContent, "Title pencil", "the entry core names is first");
  top.listeners.click();
  assert.equal(view.bodyEl.innerHTML, "<p>body pencil</p>");
  view.contentsBtn.listeners.click();
  assert.equal(view.tocEl.children.length, 3, "Back to the contents lists it again");

  panel.children[2].listeners.click();
  assert.equal(view.tocEl.children.length, 2, "a section row opens the contents without it");
  assert.equal(asked.at(-1), null);
}

// ── runHelp: core's Help command ends in its show_help step carrying the entry for the last command used ──
{
  const real = await loadGame();
  startNewGame(real);
  const opened = [];
  const handlers = {
    showHelp: (step) => opened.push(step.focus),
    showGame: () => {},
    persistConfig: () => ({ ok: true }),
  };
  await helpViewer.runHelp(real, asFake(handlers));
  await stepRunner.runCommand(real, { action: "toggle_pencil_mode" }, asFake(handlers));
  await helpViewer.runHelp(real, asFake(handlers));
  // The new game was the last command used, then Pencil.
  assert.deepEqual(opened, ["menu_file", "pencil"]);
}

console.log("help_viewer.test.mjs OK");
