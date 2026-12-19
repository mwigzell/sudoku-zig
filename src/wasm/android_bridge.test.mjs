// android_bridge.test.mjs — the head script wraps the Java bridge before app code runs.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import * as appWire from "./app_wire.js";
import { asFake } from "./test_support.mjs";

const source = readFileSync(new URL("./android_bridge.js", import.meta.url), "utf8");

/** Run the head script against a fake window; returns the window. */
function runInWindow(win) {
  win.addEventListener ??= () => {};
  vm.runInNewContext(source, { globalThis: win, String, Number, JSON });
  return win;
}

// ── No Java bridge (desktop browser): nothing is defined ──
{
  const win = runInWindow({});
  assert.equal(win.AndroidFileBridge, undefined);
  assert.equal(win.platformMenuRows, undefined, "web lists no platform Help rows");
}

// ── Java bridge present: Android lists Rate Me and Share Me Help rows; each click asks Java to act ──
{
  const asked = [];
  const native = { rateApp: () => asked.push("rateApp"), shareApp: () => asked.push("shareApp") };
  const win = runInWindow({ __SudokuAndroidBridge: native });
  // The array is made inside the vm context, so compare its content, not its prototype.
  assert.ok(Array.isArray(win.platformMenuRows));
  const rows = [...win.platformMenuRows];
  assert.deepEqual(rows.map((row) => [row.id, row.label]), [
    ["help-rate", "Rate Me"],
    ["help-share", "Share Me"],
  ]);
  for (const row of rows) row.onClick();
  assert.deepEqual(asked, ["rateApp", "shareApp"]);
}

// ── Java bridge present: AndroidFileBridge exists at once and parses the Java strings ──
{
  const calls = [];
  const wrote = (step) => (base64, name, target) => {
    calls.push([step, base64, name, target]);
    return JSON.stringify({ ok: true, name });
  };
  const native = {
    save: wrote("save"),
    saveAs: wrote("saveAs"),
    autosave: (base64, name, target) => {
      calls.push(["autosave", base64, name, target]);
      return JSON.stringify({ ok: false, reason: "taken", name });
    },
    reclaimFile: (base64) => {
      calls.push(["reclaimFile", base64]);
      return JSON.stringify({ ok: true, name: "sudoku.sud" });
    },
    open: (target) => {
      calls.push(["open", target]);
      return JSON.stringify({ ok: false, cancelled: true });
    },
    importPuzzle: () => JSON.stringify({ ok: true, name: "p.txt", base64: "QQ==" }),
    exportPuzzle: wrote("exportPuzzle"),
    readCurrentFile: (target) => {
      calls.push(["readCurrentFile", target]);
      return JSON.stringify({ ok: true, name: "g.sud", base64: "QQ==" });
    },
    targetFileExists: (text) => text === heldText,
    defaultFileExists: (name) => name === "sudoku.sud",
    notifyWebBootReady: () => calls.push(["ready"]),
    hapticLongPress: () => calls.push(["haptic"]),
  };
  const win = runInWindow({ __SudokuAndroidBridge: native });
  const bridge = win.AndroidFileBridge;
  const held = { locator: "a.sud", is_default: false, scheme: "media_store", uri: "content://media/external/file/42" };
  const heldText = JSON.stringify(held);
  assert.deepEqual(bridge.save("QQ==", "a.sud", held), { ok: true, name: "a.sud" });
  assert.deepEqual(bridge.saveAs("QQ==", "b.sud", null), { ok: true, name: "b.sud" });
  assert.deepEqual(bridge.autosave("QQ==", "sudoku.sud", null), {
    ok: false,
    reason: "taken",
    name: "sudoku.sud",
  });
  assert.deepEqual(bridge.reclaimFile(undefined), { ok: true, name: "sudoku.sud" });
  assert.deepEqual(bridge.open(held), { ok: false, cancelled: true });
  assert.deepEqual(bridge.importPuzzle(), { ok: true, name: "p.txt", base64: "QQ==" });
  assert.deepEqual(bridge.exportPuzzle("QQ==", "sudoku.txt"), { ok: true, name: "sudoku.txt" });
  assert.deepEqual(bridge.readCurrentFile(held), { ok: true, name: "g.sud", base64: "QQ==" });
  assert.equal(bridge.targetFileExists(held), true);
  assert.equal(bridge.targetFileExists(null), false);
  assert.equal(bridge.defaultFileExists("sudoku.sud"), true);
  assert.equal(bridge.defaultFileExists(undefined), false);
  bridge.hapticLongPress();
  bridge.notifyWebBootReady();
  assert.deepEqual(calls, [
    ["save", "QQ==", "a.sud", heldText],
    ["saveAs", "QQ==", "b.sud", ""],
    ["autosave", "QQ==", "sudoku.sud", ""],
    ["reclaimFile", ""],
    ["open", heldText],
    ["exportPuzzle", "QQ==", "sudoku.txt", undefined],
    ["readCurrentFile", heldText],
    ["haptic"],
    ["ready"],
  ]);
}

/**
 * A page with an open dialog (`dialogButton`: its marked button, `"none"` for a dialog with no marked button) and
 * an open menu, as given; every click that reaches a button is logged.
 */
function fakePage({ dialogButton = null, menuOpen = false }) {
  const clicks = [];
  const button = (name, disabled = false) => ({ click: () => !disabled && clicks.push(name) });
  const marked = dialogButton && dialogButton !== "none" ? button(dialogButton.name, dialogButton.disabled) : null;
  const dialog = dialogButton ? { id: "dialog", querySelector: () => marked } : null;
  const doc = {
    querySelector(selector) {
      if (selector.includes('role="dialog"')) return dialog;
      if (selector.includes("data-expanded")) return menuOpen ? {} : null;
      if (selector === "#menu-toggle") return button("menu-toggle");
      return null;
    },
  };
  return { win: runInWindow({ __SudokuAndroidBridge: {}, document: doc }), clicks };
}

// ── Back presses the open dialog's marked button and says it handled Back ──
{
  const open = fakePage({ dialogButton: { name: "dismiss" } });
  assert.equal(open.win.__sudokuBack(), true);
  assert.deepEqual(open.clicks, ["dismiss"]);
}

// ── a dialog with no marked button, or a grey one, still owns Back but nothing happens ──
{
  const bare = fakePage({ dialogButton: "none" });
  assert.equal(bare.win.__sudokuBack(), true);
  assert.deepEqual(bare.clicks, []);
  const grey = fakePage({ dialogButton: { name: "cancel", disabled: true } });
  assert.equal(grey.win.__sudokuBack(), true);
  assert.deepEqual(grey.clicks, []);
}

// ── an open menu is closed through its hamburger; with nothing open Back is not handled ──
{
  const menu = fakePage({ menuOpen: true });
  assert.equal(menu.win.__sudokuBack(), true);
  assert.deepEqual(menu.clicks, ["menu-toggle"]);
  const none = fakePage({});
  assert.equal(none.win.__sudokuBack(), false, "no guard wired yet: the system goes back");
}

// ── nothing open: Back starts core's save_guard and reports handled; Java goes back only when the flow settles ──
{
  const events = [];
  const page = fakePage({});
  page.win.__SudokuAndroidBridge.saveGuardDone = () => events.push("saveGuardDone");
  /** @type {(value?: unknown) => void} */
  let settle = () => {};
  page.win.__sudokuSaveGuard = () => {
    events.push("guard");
    return new Promise((resolve) => (settle = resolve));
  };
  assert.equal(page.win.__sudokuBack(), true);
  assert.deepEqual(events, ["guard"], "Java is not told while the question is open");
  settle();
  await new Promise((resolve) => setImmediate(resolve));
  assert.deepEqual(events, ["guard", "saveGuardDone"]);
}

// ── a dialog or menu still owns Back: the guard is not started ──
{
  const events = [];
  const page = fakePage({ menuOpen: true });
  page.win.__sudokuSaveGuard = () => events.push("guard");
  assert.equal(page.win.__sudokuBack(), true);
  assert.deepEqual(events, []);
}

// ── every dialog in the page has a button Back can press ($prompt-dialog builds its own at run time) ──
{
  const html = readFileSync(new URL("./artifacts/page.html", import.meta.url), "utf8");
  const staticDialogs = html.match(/<div [^>]*role="dialog"/g) ?? [];
  const markers = [
    "settings-modal-dismiss",
    "about-modal-dismiss",
    "generating-modal-cancel",
    "new-difficulty-cancel",
    "help-viewer-close",
  ];
  assert.equal(staticDialogs.length, markers.length, "a new dialog needs its data-back button listed here");
  for (const id of markers) {
    assert.match(html, new RegExp(`id="${id}"[^>]* data-back`), `#${id} carries data-back`);
  }
}

// ── a page with the file bridge registers as Android, any other as web ──
{
  assert.equal(appWire.frontEndName(asFake({ AndroidFileBridge: {} })), "android");
  assert.equal(appWire.frontEndName(asFake({})), "web");
}

console.log("android_bridge.test.mjs OK");
