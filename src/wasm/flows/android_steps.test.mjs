// android_steps.test.mjs — the Android step handlers over a fake file bridge, driven by core flows.

import assert from "node:assert/strict";
import * as androidStepsMod from "./android_steps.js";
import * as saveHandle from "../save_handle.js";
import * as stepRunner from "./step_runner.js";
import * as support from "../test_support.mjs";

// The helpers take real game and session types; these fakes carry only the slice the flow reads.
const androidSteps = /** @type {any} */ (androidStepsMod);
const { coreText, noPromptDialog, promptDialogStub, moveWithAutosave, settleFlow, withCoreFlow } = /** @type {any} */ (support);

const okFetch = async () => ({ ok: true, status: 204 });
/** The alert's left button. */
const NEW_NAME_BUTTON = 0;

/**
 * Autosave session with nothing written yet, over a fake game whose saved bytes are [4, 2].
 * @returns {Promise<any>}
 */
async function autosaveGame(file = {}) {
  const game = await withCoreFlow({ toSaveFormat: () => ({ ok: true, bytes: new Uint8Array([4, 2]) }) }, { autoSave: true, config: { always_replace: false }, ...file });
  const session = { snapshot: { cells: [], legend: {} }, config: { auto_save: true } };
  return { game, session };
}

{
  // Nothing bound: autosave hands the bytes to the bridge's default file, then keeps the host restore copy.
  const { game, session } = await autosaveGame();
  const bridgeWrites = [];
  const hostNames = [];
  const bridge = {
    autosave(base64, suggestedName) {
      bridgeWrites.push([base64, suggestedName]);
      return { ok: true, name: suggestedName };
    },
    targetFileExists: (target) => target.scheme === "media_store",
    defaultFileExists: () => false,
  };
  const fetchFn = async (url, init) => {
    if (url === "./current-file") hostNames.push([init.headers["X-Sudoku-Filename"], init.headers["X-Sudoku-Folder"]]);
    return { ok: true, status: 204 };
  };
  await moveWithAutosave(game, session, { steps: androidSteps.androidSteps(game, session, bridge, { fetchFn }) });
  assert.deepEqual(bridgeWrites, [[Buffer.from([4, 2]).toString("base64"), "sudoku.sud"]]);
  assert.deepEqual(hostNames, [["sudoku.sud", "data_dir"]]);
}

{
  // A bound file is there: core's replace policy decides, and the replace write still goes through the bridge.
  const { game, session } = await autosaveGame({ opened: "bound.sud", openedUri: "content://media/external/file/7", newGame: true });
  const bridgeWrites = [];
  const bridge = {
    autosave(_b64, suggestedName) {
      bridgeWrites.push(suggestedName);
      return { ok: true, name: "bound.sud" };
    },
    targetFileExists: () => true,
    defaultFileExists: () => false,
  };
  const replace = promptDialogStub((step) => step.default);
  await moveWithAutosave(game, session, { steps: androidSteps.androidSteps(game, session, bridge, { fetchFn: okFetch, promptDialog: replace }) });
  assert.equal(bridgeWrites.length, 1, "one bridge write, after core allows replacing");
}

{
  // A bound file deleted outside the app is no file: nothing asks to replace it, and the write goes through.
  const { game, session } = await autosaveGame({ opened: "bound.sud", openedUri: "content://media/external/file/7", newGame: true });
  const bridgeWrites = [];
  const bridge = {
    autosave(_b64, suggestedName) {
      bridgeWrites.push(suggestedName);
      return { ok: true, name: "sudoku.sud" };
    },
    targetFileExists: () => false,
    defaultFileExists: () => false,
  };
  await moveWithAutosave(game, session, {
    steps: androidSteps.androidSteps(game, session, bridge, { fetchFn: okFetch, promptDialog: noPromptDialog("a gone file must not ask") }),
  });
  assert.equal(bridgeWrites.length, 1, "the write goes through without a question");
}

{
  // An unbound default file this install wrote earlier is there: core asks before the bridge replaces it.
  const { game, session } = await autosaveGame();
  const bridgeWrites = [];
  const bridge = {
    autosave(_b64, suggestedName) {
      bridgeWrites.push(suggestedName);
      return { ok: true, name: suggestedName };
    },
    targetFileExists: (target) => target.scheme === "media_store",
    defaultFileExists: (name) => name === "sudoku.sud",
  };
  const decline = promptDialogStub((step) => step.dismiss);
  await moveWithAutosave(game, session, { steps: androidSteps.androidSteps(game, session, bridge, { fetchFn: okFetch, promptDialog: decline }) });
  assert.deepEqual(decline.shown.map((step) => step.title), [coreText.REPLACE_CONFIRM_TITLE]);
  assert.deepEqual(bridgeWrites, [], "declining leaves the file alone");
}

{
  // Autosave adopts the file name the bridge actually wrote.
  const { game, session } = await autosaveGame();
  const hostNames = [];
  const bridge = { autosave: () => ({ ok: true, name: "game2.sud" }), targetFileExists: () => false, defaultFileExists: () => false };
  const fetchFn = async (url, init) => {
    if (url === "./current-file") hostNames.push(init.headers["X-Sudoku-Filename"]);
    return { ok: true, status: 204 };
  };
  await moveWithAutosave(game, session, { steps: androidSteps.androidSteps(game, session, bridge, { fetchFn }) });
  assert.equal(game.getCurrentTarget()?.locator, "game2.sud");
  assert.deepEqual(hostNames, ["game2.sud"]);
}

for (const bound of ["", "sudoku.sud"]) {
  // A file this install may not write, whether the default file or the bound one: the adapter asks choose-or-rename
  // with no way to dismiss; New name goes to the bridge's saveAs, Choose file to reclaimFile, and a
  // closed picker asks again. Core hears only the write that finally worked.
  const file = bound ? { opened: bound, openedUri: "content://media/external/file/7", newGame: true } : {};
  const { game, session } = await autosaveGame(file);
  const calls = [];
  const answers = [false, true];
  const prompts = promptDialogStub((step) => {
    if (step.title === coreText.REPLACE_CONFIRM_TITLE) return step.default;
    calls.push(["ask", step.type, step.title, step.text, step.buttons]);
    assert.equal(step.dismiss, null, "the alert has no cancel");
    return answers.shift() ? step.default : NEW_NAME_BUTTON;
  });
  const bridge = {
    autosave: () => {
      calls.push(["autosave"]);
      return { ok: false, reason: "taken", name: "sudoku.sud" };
    },
    saveAs: (_b64, name) => {
      calls.push(["save_as", name]);
      return { ok: false, cancelled: true };
    },
    reclaimFile: () => {
      calls.push(["reclaim_file"]);
      return { ok: true, name: "sudoku.sud" };
    },
    targetFileExists: (target) => target.scheme === "media_store",
    defaultFileExists: () => false,
  };
  await moveWithAutosave(game, session, { steps: androidSteps.androidSteps(game, session, bridge, { fetchFn: okFetch, promptDialog: prompts }) });
  const ask = ["ask", "error", androidSteps.TAKEN_TITLE, androidSteps.takenText("sudoku.sud"), [androidSteps.TAKEN_NEW_NAME_LABEL, androidSteps.TAKEN_PICK_LABEL]];
  assert.deepEqual(calls, [["autosave"], ask, ["save_as", "sudoku.sud"], ask, ["reclaim_file"]], `bound: "${bound}"`);
  assert.ok(prompts.shown.every((step) => step.buttons.length > 1), "no error shown");
  assert.equal(game.getCurrentTarget()?.locator, "sudoku.sud");
}

{
  // Save writes the bound file through the bridge; Save As always asks the bridge for a new file.
  const game = await withCoreFlow({ toSaveFormat: () => ({ ok: true, bytes: new Uint8Array([1]) }) }, { opened: "bound.sud" });
  const session = { snapshot: { cells: [], legend: { save: true, save_as: true } } };
  const saves = [];
  const bridge = {
    save: (_b64, name) => {
      saves.push(["save", name]);
      return { ok: true, name };
    },
    saveAs: (_b64, name) => {
      saves.push(["save_as", name]);
      return { ok: false, cancelled: true };
    },
    targetFileExists: () => false,
  };
  const steps = androidSteps.androidSteps(game, session, bridge, { fetchFn: okFetch });
  assert.equal((await stepRunner.runCommand(game, { action: "save" }, steps)).kind, "show_status");
  assert.deepEqual(await stepRunner.runCommand(game, { action: "save_as" }, steps), { kind: "done" }, "a closed picker ends quietly");
  assert.deepEqual(saves, [["save", "bound.sud"], ["save_as", "bound.sud"]]);
}

{
  // Open reads through the bridge's saved-game picker; closing it is a cancel.
  const bytes = new Uint8Array([2, 4, 6, 8]);
  const opened = { ok: true, name: "bridge.sud", base64: Buffer.from(bytes).toString("base64"), target: saveHandle.init("bridge.sud", true) };
  const answers = [opened, { ok: false, cancelled: true }];
  const bridge = { open: async () => answers.shift() };
  const steps = androidSteps.androidSteps({ getCurrentTarget: () => null }, {}, bridge);
  const picked = await steps.open(null);
  assert.equal(picked.ok, true);
  assert.deepEqual([...picked.bytes], [...bytes]);
  const expected = saveHandle.adopted(saveHandle.init("bridge.sud", true));
  assert.deepEqual(picked.source, expected, "the bridge's default flag rides on the read");
  assert.deepEqual(await steps.open(null), { ok: false, cancelled: true });
}

{
  // Import reads through the bridge's puzzle picker; Export hands the puzzle to the bridge under core's name.
  const puzzle = "puzzle line 1";
  const exported = [];
  const bridge = {
    importPuzzle: () => ({ ok: true, name: "picked.txt", base64: Buffer.from(puzzle).toString("base64") }),
    exportPuzzle: (b64, name) => {
      exported.push([Buffer.from(b64, "base64").toString(), name]);
      return { ok: true, name: "written.txt" };
    },
    open: () => assert.fail("Import must not use the saved-game picker"),
  };
  const game = { toPuzzle: () => ({ ok: true, bytes: new TextEncoder().encode(puzzle) }), getCurrentTarget: () => null };
  const steps = androidSteps.androidSteps(game, {}, bridge, { exportText: () => assert.fail("Export must not use the browser picker") });
  const picked = await steps.importPuzzle(null);
  assert.equal(new TextDecoder().decode(picked.bytes), puzzle);
  assert.deepEqual(picked.source, saveHandle.named("picked.txt"), "an import binds no file");
  assert.deepEqual(await steps.exportPuzzle("sudoku.txt"), { ok: true, name: "written.txt" });
  assert.deepEqual(exported, [[puzzle, "sudoku.txt"]]);
}

console.log("android_steps.test.mjs OK");

{
  // A bridge answer that names the file's Uri sends the host only the pointer, no bytes, and an open keeps it on the target.
  const { game, session } = await autosaveGame();
  const uri = "content://media/external/file/42";
  const hostUris = [];
  const hostBodies = [];
  const bridge = {
    autosave: (_b64, suggestedName) => ({ ok: true, name: suggestedName, target: saveHandle.init(suggestedName, false, uri) }),
    open: () => ({ ok: true, name: "bridge.sud", base64: Buffer.from([2]).toString("base64"), target: saveHandle.init("bridge.sud", false, uri) }),
    targetFileExists: (target) => target.scheme === "media_store",
    defaultFileExists: () => false,
  };
  const fetchFn = async (url, init) => {
    if (url === "./current-file") {
      hostUris.push(init.headers["X-Sudoku-Uri"]);
      hostBodies.push(init.body);
    }
    return { ok: true, status: 204 };
  };
  const steps = androidSteps.androidSteps(game, session, bridge, { fetchFn });
  await moveWithAutosave(game, session, { steps });
  assert.deepEqual(hostUris, [uri]);
  assert.deepEqual(hostBodies, [undefined], "the player's file is the only copy: the host is sent no bytes");
  const picked = await steps.open(null);
  assert.deepEqual(picked.source.target, saveHandle.init("bridge.sud", false, uri));
  assert.equal(picked.source.target.scheme, "media_store");
  assert.equal(picked.source.target.uri, uri);
}

{
  // Restore reads the current file through the bridge, so the host's copy is never fetched.
  const game = await withCoreFlow({});
  const session = { config: {} };
  const hostFetches = [];
  const fetchFn = async (url) => {
    hostFetches.push(url);
    return { ok: true, status: 200, arrayBuffer: async () => new Uint8Array([9]).buffer };
  };
  const stored = Buffer.from([4, 2]).toString("base64");
  const bridge = { readCurrentFile: () => ({ ok: true, name: "bound.sud", base64: stored }) };
  const steps = androidSteps.androidSteps(game, session, bridge, { fetchFn });
  const read = await steps.restore("./current-file");
  assert.deepEqual(read, support.plainRead(new Uint8Array([4, 2])));
  assert.deepEqual(hostFetches, []);
}

{
  // An open answer carries core's whole SaveHandle as `target`; the page hands it on unchanged.
  const target = { locator: "bridge.sud", is_default: false, scheme: "media_store", uri: "content://media/external/file/9" };
  const bridge = { open: () => ({ ok: true, name: "bridge.sud", base64: Buffer.from([2]).toString("base64"), target }) };
  const steps = androidSteps.androidSteps({ getCurrentTarget: () => null }, {}, bridge);
  const picked = await steps.open(null);
  assert.deepEqual(picked.source.target, target);
}

{
  // An Open writes nothing, so a loaded game's file is remembered for the next launch when the game is shown;
  // a game shown without a load remembers nothing.
  const target = { locator: "bridge.sud", is_default: false, scheme: "media_store", uri: "content://media/external/file/9" };
  const game = { getCurrentTarget: () => target, getCoreText: () => coreText };
  const session = { snapshot: { cells: [], legend: {} }, config: {} };
  const posts = [];
  const fetchFn = async (url, init) => {
    posts.push([url, init.headers["X-Sudoku-Filename"], init.headers["X-Sudoku-Folder"]]);
    return { ok: true, status: 204 };
  };
  const steps = androidSteps.androidSteps(game, session, {}, { fetchFn, statusEl: { textContent: "" } });
  const shown = { step: "show_game", text: null, file: "bridge.sud", snapshot: { cells: [] }, legend: {}, config: {} };
  await steps.showGame(shown);
  assert.deepEqual(posts, [], "a game shown without a load remembers nothing");
  await steps.showGame({ ...shown, loaded: true });
  assert.deepEqual(posts, [["./current-file", "bridge.sud", "data_dir"]], "a loaded game's file is remembered");
}

{
  // Core names the file another app handed over: it is read by its Uri, no picker opens, and the answer
  // names the file by its name alone (no Uri), so nothing is bound to the sender's file and the first
  // change writes a file of that name.
  const calls = [];
  const bridge = {
    open: () => calls.push("picker"),
    openIncoming: (uri) => {
      calls.push(uri);
      return { ok: true, name: "received.sud", base64: Buffer.from([7]).toString("base64") };
    },
  };
  const steps = androidSteps.androidSteps({ getCurrentTarget: () => null }, {}, bridge);
  const read = await steps.open("content://provider/received.sud");
  assert.deepEqual(calls, ["content://provider/received.sud"]);
  const expected = saveHandle.adopted({ locator: "received.sud", is_default: false, scheme: "path" });
  assert.deepEqual(read.source, expected);
}

{
  // Paste reads the clipboard through the bridge: the WebView refuses the page's own read, so the page's
  // clipboard is never asked.
  const refusing = { readText: () => Promise.reject(new Error("Read permission denied")), writeText: async () => {} };
  const bridge = { readClipboard: () => "copied text" };
  const steps = androidSteps.androidSteps({ getCurrentTarget: () => null }, {}, bridge, { clipboard: refusing });
  const read = await steps.pastePuzzle();
  assert.equal(read.ok, true);
  assert.equal(new TextDecoder().decode(read.bytes), "copied text");
}
