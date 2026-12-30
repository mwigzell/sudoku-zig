// glue.test.mjs — wasm glue + shell session contract.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";
import * as glue from "./glue.js";
import * as saveHandle from "../save_handle.js";
import { boardCells, coreText, fillText, openBytes, runConfigCommand, startNewGame, withoutClock } from "../test_support.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const wasmBytes = readFileSync(join(here, "artifact.wasm"));

const game = await glue.loadArtifact(wasmBytes);

/** Fixed easy grid — live `init` gen is non-deterministic; unsolvable-move tests need this. */
const EASY_FIXTURE =
  "003020600900305001001806400008102900700000008006708200002609500800203009005010300";

assert.equal(game.exports.step, undefined, "REPL step export must be gone");

// ── host startup config (CLI / disk analogue) drives the Config ──
{
  const hostGame = await glue.loadArtifact(wasmBytes);
  const boot = hostGame.bootstrapHostConfig({
    difficulty: "hard",
    log_level: "warn",
    theme: "light",
    show_region: true,
    warn_solvability: true,
    auto_restore: true,
    auto_new: true,
    auto_save: true,
  });
  assert.equal(boot.ok, true, `bootstrapHostConfig failed: ${JSON.stringify(boot)}`);
  const cfg = hostGame.getSnapshot().config;
  assert.equal(cfg.difficulty, "hard", "the engine takes the host's difficulty by name");
  assert.equal(cfg.log_level, "warn", "the engine takes the host's log level by name");
  assert.equal(cfg.theme, "light");
  assert.equal(cfg.show_region, true);
  assert.equal(cfg.warn_solvability, true);
  assert.equal(cfg.auto_restore, true);
  assert.equal(cfg.auto_new, true);
  assert.equal(cfg.auto_save, true);
}

// ── host build info marks the About version on Debug hosts only ──
{
  const buildGame = await glue.loadArtifact(wasmBytes);
  assert.match(buildGame.getAbout().version, /^\d+\.\d+\.\d+$/, "no host build info shows the bare version");
  buildGame.setHostBuildInfo({ debug_build: true });
  assert.match(buildGame.getAbout().version, /^\d+\.\d+\.\d+ debug$/, "a Debug host marks the About version");
  assert.ok(buildGame.getAbout().summary.includes(buildGame.getAbout().version));
  buildGame.setHostBuildInfo({ debug_build: false });
  assert.match(buildGame.getAbout().version, /^\d+\.\d+\.\d+$/, "a release host shows the bare version");
}

// ── bootstrapHostConfig + generatePuzzle (worker handoff) ──
{
  const handoff = await glue.loadArtifact(wasmBytes);
  const boot = handoff.bootstrapHostConfig({
    difficulty: "easy",
    log_level: "info",
    theme: "dark",
    show_region: false,
    warn_solvability: false,
    auto_restore: false,
    auto_new: false,
    auto_save: false,
  });
  assert.equal(boot.ok, true, `bootstrapHostConfig failed: ${JSON.stringify(boot)}`);
  const empty = handoff.getSnapshot().cells.every((c) => c.value === 0);
  assert.equal(empty, true, "host bootstrap starts from an empty grid");
  const progress = [];
  handoff.setGenProgressListener((phase, text) => progress.push([phase, text]));
  // Easy: the wasm artifact generates live (no fixtures), and this checks the wire, not the levels.
  const gen = handoff.generatePuzzle({ difficulty: "easy", logLevel: "info" });
  handoff.setGenProgressListener(null);
  assert.equal(gen.ok, true, `generatePuzzle failed: ${JSON.stringify(gen)}`);
  assert.equal(gen.line.length, 81);
  // Progress text comes from core; the phase only places it in the dialog.
  assert.equal(progress[0][0], 0, "generation opens with a new attempt");
  assert.ok(progress.every(([, text]) => /^[A-Z].*\.$/.test(text)), "every progress line is a sentence from core");
  startNewGame(handoff, gen.line, "easy");
  assert.equal(handoff.getSnapshot().config.difficulty, "easy", "New takes the chosen difficulty");
}

// ── init (sync main-thread path; glue contract) ──
{
  const res = game.init();
  assert.equal(res.ok, true, `init failed: ${JSON.stringify(res)}`);
}

// ── legend flags ──
{
  const legend = game.getSnapshot().legend;
  assert.equal(legend.fill, true);
  assert.equal(legend.quit, true);
  assert.equal(legend.undo, false, "fresh game should not offer undo");
}

// ── clear dead-end cell then targeted hint → placement on restored grid ──
{
  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  assert.equal(startNewGame(fresh, EASY_FIXTURE).loaded, true);
  assert.equal(fresh.exec({ action: "fill", row: 1, col: 1, digit: 8 }).ok, true);
  assert.equal(fresh.exec({ action: "clear", row: 1, col: 1 }).ok, true);
  const hint = fresh.exec({ action: "hint", row: 1, col: 1 });
  assert.equal(hint.ok, true, JSON.stringify(hint));
  assert.match(hint.msg ?? "", /B2 takes [1-9]:/);
}

// ── hint (engine-pick placement must show ASCII digit, not control char) ──
{
  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  const res = fresh.exec({ action: "hint" });
  assert.equal(res.ok, true, `hint failed: ${JSON.stringify(res)}`);
  assert.match(res.msg ?? "", / takes [1-9]:/);
  assert.match(res.msg ?? "", /[1-9]/);
  assert.doesNotMatch(res.msg ?? "", /\x08/);
}

// ── hint on dead board: ok msg with no-solution tag (not error) ──
{
  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  assert.equal(startNewGame(fresh, EASY_FIXTURE).loaded, true);
  assert.equal(fresh.exec({ action: "fill", row: 1, col: 1, digit: 8 }).ok, true);
  const pick = fresh.exec({ action: "hint" });
  assert.equal(pick.ok, true, JSON.stringify(pick));
  assert.match(pick.msg ?? "", /no solution/i);
  assert.equal(pick.error, undefined);
  const targeted = fresh.exec({ action: "hint", row: 1, col: 1 });
  assert.equal(targeted.ok, true, JSON.stringify(targeted));
  assert.match(targeted.msg ?? "", /no solution/i);
  assert.match(targeted.msg ?? "", /B2/);
}

// ── about metadata ──
{
  const about = game.getAbout();
  assert.equal(about.name, "sudoku-zig");
  assert.match(about.version, /^\d+\.\d+\.\d+$/);
  assert.ok(about.commit.length >= 6);
  assert.match(about.build_date, /^\d{4}-\d{2}-\d{2}$/);
  assert.equal(about.licence, "MIT");
  assert.ok(Array.isArray(about.logo) && about.logo.length > 0);
  assert.ok(about.summary.includes(about.version));
  assert.ok(about.summary.includes(about.commit));
}

// ── config defaults, choices by name ──
{
  const config = game.getSnapshot().config;
  assert.equal(config.difficulty, "easy");
  assert.equal(config.log_level, "info");
  assert.equal(config.theme, "system");
  assert.equal(config.show_region, false);
}

// ── fill ──
{
  const snapshot = game.getSnapshot();
  const idx = snapshot.cells.findIndex((c) => c.value === 0 && !c.given);
  assert.ok(idx >= 0, "no fillable cell in initial state");
  const row = Math.floor(idx / 9);
  const col = idx % 9;

  const res = game.exec({ action: "fill", row, col, digit: 3 });
  assert.equal(res.ok, true, `fill failed: ${JSON.stringify(res)}`);
  assert.equal(res.is_quit, false);
  assert.equal(res.snapshot.cells[idx].value, 3);

  const legend = game.getSnapshot().legend;
  assert.equal(legend.undo, true, "fill should enable undo");
  assert.equal(legend.redo, false, "fill alone should not enable redo");
}

// ── undo / redo ──
{
  const before = game.getSnapshot();
  const idx = before.cells.findIndex((c) => c.value === 0 && !c.given);
  const row = Math.floor(idx / 9);
  const col = idx % 9;
  const digit = 5;

  const fill = game.exec({ action: "fill", row, col, digit });
  assert.equal(fill.ok, true, `fill failed: ${JSON.stringify(fill)}`);
  assert.equal(fill.snapshot.cells[idx].value, digit);

  const undo = game.exec({ action: "undo" });
  assert.equal(undo.ok, true, `undo failed: ${JSON.stringify(undo)}`);
  assert.equal(undo.snapshot.cells[idx].value, 0);

  let legend = game.getSnapshot().legend;
  assert.equal(legend.redo, true, "undo should enable redo");

  const redo = game.exec({ action: "redo" });
  assert.equal(redo.ok, true, `redo failed: ${JSON.stringify(redo)}`);
  assert.equal(redo.snapshot.cells[idx].value, digit);

  legend = game.getSnapshot().legend;
  assert.equal(legend.undo, true);
  assert.equal(legend.redo, false, "redo should consume redo availability");
}

// ── error_msg ──
{
  const res = game.exec(/** @type {any} */ ({ action: "xyzzy" }));
  assert.equal(res.ok, false);
  assert.ok(res.error, "expected error string");
}

// ── error_msg ──
{
  const snapshot = game.getSnapshot();
  const idx = snapshot.cells.findIndex((c) => c.given);
  assert.ok(idx >= 0, "no given cell in initial state");
  const row = Math.floor(idx / 9);
  const col = idx % 9;
  const res = game.exec({ action: "clear", row, col });
  assert.equal(res.ok, false, `expected error: ${JSON.stringify(res)}`);
  assert.match(res.error, /puzzle/i);
}

// ── view prefs via config ──
{
  let config = game.getSnapshot().config;
  assert.equal(config.theme, "system");
  assert.equal(config.show_region, false);
  assert.equal(config.warn_solvability, false);

  runConfigCommand(game, { action: "set_config", field: "theme", value: "light" });
  config = game.getSnapshot().config;
  assert.equal(config.theme, "light");

  runConfigCommand(game, { action: "set_config", field: "show_region", value: true });
  config = game.getSnapshot().config;
  assert.equal(config.show_region, true);
}

// ── core refuses a set_config it cannot apply and shows its own text ──
{
  for (const [action, msg] of [
    [{ action: "set_config", field: "no_such_field", value: true }, coreText.UNKNOWN_FIELD_MSG],
    [{ action: "set_config", field: "theme", value: "plaid" }, coreText.BAD_VALUE_MSG],
    [{ action: "set_config", field: "show_region", value: "plaid" }, coreText.BAD_VALUE_MSG],
  ]) {
    const before = game.getSnapshot().config;
    const step = game.commandStart(/** @type {any} */ (action));
    assert.equal(step.step, "prompt_message", JSON.stringify(step));
    assert.equal(step.text, msg);
    assert.equal(game.flowNext({ input: "pressed", index: step.dismiss }).step, "done");
    assert.deepEqual(game.getSnapshot().config, before, "a refused change leaves the Config");
  }
}

// ── the config table names every Config field, its label and its choices ──
{
  const table = game.getConfigTable();
  assert.deepEqual(table.rows.map((r) => r.field).sort(), Object.keys(game.getSnapshot().config).sort());
  const theme = table.rows.find((r) => r.field === "theme");
  assert.deepEqual(theme.choices.map((c) => c.name), ["system", "light", "dark"]);
  assert.equal(table.rows.find((r) => r.field === "show_region").choices, null);
  assert.ok(table.on.length > 0 && table.off.length > 0);
}

// ── toSaveFormat errors ──
{
  const fresh = await glue.loadArtifact(wasmBytes);
  const res = fresh.toSaveFormat();
  assert.equal(res.ok, false, `expected error before init: ${JSON.stringify(res)}`);
  assert.ok(res.error);
}

// ── toSaveFormat round-trip ──
{
  const before = game.getSnapshot();
  const saved = game.toSaveFormat();
  assert.equal(saved.ok, true, `toSaveFormat failed: ${JSON.stringify(saved)}`);
  assert.ok(saved.bytes.length > 16, "SUD0 blob too small");

  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  assert.equal(fresh.getCurrentTarget(), null, "a fresh session has no current file");

  const loaded = openBytes(fresh, saved.bytes, "round_trip.sud");
  assert.deepEqual(fresh.getCurrentTarget(), saveHandle.init("round_trip.sud", false), "core hands back the file it opened");
  // The open says it opened the file and appends no warning: a solvable load has nothing to add.
  assert.equal(loaded.text, coreText.OPENED_FMT.replace("{s}", "round_trip.sud"), "a solvable open warns about nothing");
  const opened = fresh.getSnapshot();
  assert.deepEqual(boardCells(opened), boardCells(before), "open did not restore the board");
  assert.deepEqual(opened.selected, before.selected, "open restores the selection");
  assert.equal(opened.region, null, "fresh has Show Region off, so nothing shades");
}

// ── open warns on dead puzzle (same as native open) ──
{
  const dead = await glue.loadArtifact(wasmBytes);
  assert.equal(dead.init().ok, true);
  runConfigCommand(dead, { action: "set_config", field: "warn_solvability", value: true });
  assert.equal(startNewGame(dead, EASY_FIXTURE).loaded, true);
  const bad = dead.exec({ action: "fill", row: 1, col: 1, digit: 8 });
  assert.equal(bad.ok, true);
  assert.match(bad.msg ?? "", /no solution/i);
  assert.doesNotMatch(bad.msg ?? "", / should be /);
  const saved = dead.toSaveFormat();
  assert.equal(saved.ok, true);

  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  runConfigCommand(fresh, { action: "set_config", field: "warn_solvability", value: true });
  const loaded = openBytes(fresh, saved.bytes);
  assert.match(loaded.text ?? "", /no solution/i);

  const named = await glue.loadArtifact(wasmBytes);
  assert.equal(named.init().ok, true);
  runConfigCommand(named, { action: "set_config", field: "warn_solvability", value: true });
  const opened = openBytes(named, saved.bytes, "dead.sud");
  assert.ok((opened.text ?? "").includes(fillText(coreText.OPENED_FMT, "dead.sud")));
  assert.match(opened.text ?? "", /no solution/i);
  assert.equal(opened.snapshot.file_label, "dead.sud");
}

// ── New shows the fresh game for re-render ──
{
  const before = game.getSnapshot();
  const idx = before.cells.findIndex((c) => c.value === 0 && !c.given);
  assert.ok(idx >= 0, "no fillable cell");
  const row = Math.floor(idx / 9);
  const col = idx % 9;

  const fill = game.exec({ action: "fill", row, col, digit: 7 });
  assert.equal(fill.ok, true);
  assert.equal(fill.snapshot.cells[idx].value, 7);

  const result = startNewGame(game, EASY_FIXTURE, "medium");
  assert.equal(result.loaded, true);
  assert.deepEqual(withoutClock(result.snapshot), withoutClock(game.getSnapshot()));
  // The autosave that bound the default file is followed by a show naming it.
  assert.equal(result.snapshot.file_label, coreText.DEFAULT_SAVE_FILE);
  assert.deepEqual(result.snapshot.legend, game.getSnapshot().legend);
  assert.deepEqual(result.snapshot.config, game.getSnapshot().config);
  assert.notEqual(result.snapshot.cells[idx].value, 7, "new clears player fill");
  assert.notDeepEqual(result.snapshot, fill.snapshot, "new replaces board");
  assert.equal(result.snapshot.legend.undo, false);
  assert.equal(result.snapshot.config.difficulty, "medium");
}

// ── shell session round-trip ──
{
  const before = game.getSnapshot();
  const configBefore = game.getSnapshot().config;
  const saved = game.toSaveFormat();
  assert.equal(saved.ok, true);
  assert.ok(saved.bytes.length > 16);

  openBytes(game, saved.bytes);
  assert.deepEqual(withoutClock(game.getSnapshot()), withoutClock(before));
  assert.deepEqual(game.getSnapshot().config, configBefore, "view config survives open on same instance");

  const fresh = await glue.loadArtifact(wasmBytes);
  assert.equal(fresh.init().ok, true);
  const started = startNewGame(fresh, EASY_FIXTURE, "medium");
  assert.equal(started.snapshot.config.theme, "system");
  assert.equal(started.snapshot.config.difficulty, "medium");
  openBytes(fresh, saved.bytes);
  // The snapshot carries the instance's own view config, which a save does not: compare the game.
  assert.deepEqual({ ...withoutClock(fresh.getSnapshot()), config: null }, { ...withoutClock(before), config: null });
  assert.equal(fresh.getSnapshot().config.theme, "system", "SUD0 does not carry view config");
}

// ── quit ──
{
  const res = game.exec({ action: "quit" });
  assert.equal(res.ok, true);
  assert.equal(res.is_quit, true);
}

// ── toPuzzle ──
{
  const fresh = await glue.loadArtifact(wasmBytes);
  const res = fresh.toPuzzle();
  assert.equal(res.ok, false, "export before init should fail");
  assert.ok(res.error);

  assert.equal(fresh.init().ok, true);
  let exported = fresh.toPuzzle();
  assert.equal(exported.ok, true, `toPuzzle failed: ${JSON.stringify(exported)}`);
  assert.equal(exported.bytes.length, 81);

  assert.equal(startNewGame(fresh, EASY_FIXTURE).loaded, true);
  exported = fresh.toPuzzle();
  assert.equal(new TextDecoder().decode(exported.bytes), EASY_FIXTURE);

  const idx = fresh.getSnapshot().cells.findIndex((c) => c.value === 0 && !c.given);
  assert.ok(idx >= 0);
  const row = Math.floor(idx / 9);
  const col = idx % 9;
  assert.equal(fresh.exec({ action: "fill", row, col, digit: 4 }).ok, true);
  const afterFill = fresh.toPuzzle();
  assert.equal(afterFill.ok, true);
  const line = new TextDecoder().decode(afterFill.bytes);
  assert.notEqual(line, EASY_FIXTURE);
  assert.equal(startNewGame(fresh, line).loaded, true);
}

console.log("glue.test.mjs OK");

// ── help catalog ──
{
  const help = await glue.loadArtifact(wasmBytes);
  const titles = () => help.getHelpContents().sections.map((section) => section.title);
  assert.deepEqual(
    titles(),
    ["Rules", "Menu", "Settings", "Play controls", "Techniques", "Game Generator", "Game Controls"],
    "web Help lists seven sections",
  );
  const entry = help.getHelpEntry("pencil");
  assert.equal(entry.ok, true);
  assert.match(entry.html ?? "", /^<p>/, "the entry body is core-rendered HTML");
  assert.equal(help.getHelpEntry("nope").ok, false, "an unknown id answers ok:false");
  help.setFrontEnd("android");
  const controls = help.getHelpEntry("game_controls");
  assert.match(controls.html ?? "", /Tap a cell/, "Android registers its own Game Controls text");
}

{
  // The dialog-text read is an export of the real artifact; the Time command pauses and leaves Play as the one
  // choice, whose text stands still, so there is none to read again.
  const timed = await glue.loadArtifact(wasmBytes);
  assert.equal(timed.init().ok, true);
  assert.equal(timed.getDialogText(), null, "no dialog, no text");
  let step = timed.commandStart({ action: "time" });
  // With Auto Save on the pause is written first; answer that write until the dialog comes up.
  while (step.step === "resolve_default_target" || step.step === "autosave") {
    step = timed.flowNext(
      step.step === "autosave" ? { input: "wrote", ok: true, target: step.target } : { input: "default_target", target: saveHandle.init("sudoku.sud", true) },
    );
  }
  assert.equal(step.step, "prompt_message");
  assert.equal(step.buttons.length, 1, "Play is the one choice");
  assert.equal(step.live, undefined, "a paused dialog's text stands still");
  assert.equal(timed.getDialogText(), null, "nothing to read again");
}
