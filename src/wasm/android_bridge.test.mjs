// android_bridge.test.mjs — the head script wraps the Java bridge before app code runs.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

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
  bridge.notifyWebBootReady();
  assert.deepEqual(calls, [
    ["save", "QQ==", "a.sud", heldText],
    ["saveAs", "QQ==", "b.sud", ""],
    ["autosave", "QQ==", "sudoku.sud", ""],
    ["reclaimFile", ""],
    ["open", heldText],
    ["exportPuzzle", "QQ==", "sudoku.txt", undefined],
    ["readCurrentFile", heldText],
    ["ready"],
  ]);
}

console.log("android_bridge.test.mjs OK");
