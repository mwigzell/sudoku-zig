// web_file_menu.test.mjs — the browser's File menu groups its file items into Import and Export submenus.

import assert from "node:assert/strict";
import * as webFileMenu from "./web_file_menu.js";
import * as menuBar from "./menu_bar.js";
import { asFake, commandTable, fakeElement } from "../test_support.mjs";

/** A menu button that records where it was placed: `before` inserts a node ahead of it. */
function button(label) {
  const el = fakeElement("button");
  el.textContent = label;
  el.inserted = [];
  el.before = (node) => el.inserted.push(node);
  return el;
}

/** Find the submenu a node holds: the first child that is a panel. */
const panelOf = (sub) => sub.children.find((child) => child.className === "menu-subpanel");

{
  const controls = asFake({ open: button("Open"), import: button("Import"), export: button("Export"), saveAs: button("Save As") });
  const subs = webFileMenu.groupFileItems(controls, (tag) => asFake(fakeElement(tag)));

  assert.deepEqual(subs.map((sub) => sub.label), ["Import", "Export"]);
  const importPanel = panelOf(subs[0].el);
  const exportPanel = panelOf(subs[1].el);
  assert.deepEqual(importPanel.children, [controls.import, controls.open]);
  assert.deepEqual(exportPanel.children, [controls.export, controls.saveAs]);
  assert.equal(controls.import.textContent, "Puzzle…");
  assert.equal(controls.open.textContent, "Saved game…");
  assert.equal(controls.export.textContent, "Puzzle…");
  assert.equal(controls.saveAs.textContent, "Saved game…");
  // Each submenu sits where the first of its items was.
  assert.deepEqual(controls.import.inserted, [subs[0].el]);
  assert.deepEqual(controls.export.inserted, [subs[1].el]);
}
// The menubar labels every command item from core's table; the grouped items keep the submenu's own wording.
{
  const controls = asFake({ open: button("Open"), import: button("Import"), export: button("Export"), saveAs: button("Save As") });
  webFileMenu.groupFileItems(controls, (tag) => asFake(fakeElement(tag)));
  menuBar.labelCommandItems(controls, commandTable);

  assert.equal(controls.import.textContent, "Puzzle…");
  assert.equal(controls.open.textContent, "Saved game…");
  assert.equal(controls.export.textContent, "Puzzle…");
  assert.equal(controls.saveAs.textContent, "Saved game…");
}
