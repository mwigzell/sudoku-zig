// theme.test.mjs — View theme toggle contract.

import assert from "node:assert/strict";
import * as themeMod from "./theme.js";
import * as webSteps from "../flows/web_steps.js";
import * as stepRunner from "../flows/step_runner.js";
import { asFake, loadGame, settleFlow } from "../test_support.mjs";

function makeThemeBtn() {
  return {
    className: "",
    attrs: {},
    classList: {
      _set: new Set(),
      toggle(name, on) {
        if (on) this._set.add(name);
        else this._set.delete(name);
      },
      contains(name) {
        return this._set.has(name);
      },
    },
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    addEventListener() {},
    click() {},
  };
}

{
  const html = { dataset: {} };
  themeMod.applyBootTheme(
    asFake({ ok: true, kind: "empty", snapshot: { config: { theme: "light", show_region: false } } }),
    asFake({ documentElement: html }),
  );
  assert.equal(html.dataset.theme, "light");
  themeMod.applyBootTheme({ ok: false }, asFake({ documentElement: html }));
  assert.equal(html.dataset.theme, "light");
}

{
  const html = { dataset: {} };
  themeMod.applyTheme("light", asFake(html), asFake({}));
  assert.equal(html.dataset.theme, "light");
  themeMod.applyThemeFromConfig({ theme: "light", show_region: false }, asFake({ documentElement: html, defaultView: {} }));
  assert.equal(html.dataset.theme, "light");
  themeMod.applyThemeFromConfig({ theme: "dark", show_region: false }, asFake({ documentElement: html, defaultView: {} }));
  assert.equal(html.dataset.theme, undefined);
  themeMod.applyThemeFromConfig(
    { theme: "system", show_region: false },
    asFake({ documentElement: html, defaultView: { matchMedia: () => ({ matches: false }) } }),
  );
  assert.equal(html.dataset.theme, "light");
}

{
  const html = { dataset: {} };
  const page = asFake({ documentElement: html, defaultView: {} });
  themeMod.applyThemeFromConfig({ theme: "dark", color_blind: true }, page);
  assert.equal(html.dataset.colorBlind, "on");
  themeMod.applyThemeFromConfig({ theme: "light", color_blind: true }, page);
  assert.equal(html.dataset.colorBlind, "on", "theme changes keep the palette");
  themeMod.applyThemeFromConfig({ theme: "light", color_blind: false }, page);
  assert.equal(html.dataset.colorBlind, undefined);
  themeMod.applyBootTheme(asFake({ ok: true, snapshot: { config: { theme: "dark", color_blind: true } } }), page);
  assert.equal(html.dataset.colorBlind, "on", "boot applies it before any modal");
}

{
  const controls = { viewSystem: makeThemeBtn(), viewLight: makeThemeBtn(), viewDark: makeThemeBtn() };
  themeMod.syncThemeMenu(asFake(controls), { theme: "light", show_region: false });
  assert.equal(controls.viewSystem.attrs["aria-checked"], "false");
  assert.equal(controls.viewLight.attrs["aria-checked"], "true");
  assert.equal(controls.viewDark.attrs["aria-checked"], "false");
}

{
  const html = { dataset: {} };
  const game = await loadGame({ theme: "dark" });
  const session = { legend: game.getLegend(), snapshot: game.getSnapshot() };
  const controls = {
    viewSystem: { ...makeThemeBtn(), addEventListener() {} },
    viewLight: { ...makeThemeBtn(), addEventListener(_, fn) { this.click = fn; } },
    viewDark: { ...makeThemeBtn(), addEventListener() {} },
  };
  const persistCalls = [];
  const page = asFake({
    documentElement: html,
    defaultView: { matchMedia: () => ({ matches: false, addEventListener() {} }) },
  });
  const steps = webSteps.webSteps(game, asFake(session), {
    doc: page,
    fetchFn: asFake(async (url, init) => {
      persistCalls.push(JSON.parse(init.body));
      return { ok: true, status: 204 };
    }),
  });
  themeMod.wireThemeMenu(asFake(controls), game, asFake(session), { root: page, steps });
  assert.equal(themeMod.themeFromConfig(session.snapshot.config), "dark");
  await controls.viewLight.click();
  await settleFlow();
  assert.equal(themeMod.themeFromConfig(session.snapshot.config), "light");
  assert.equal(html.dataset.theme, "light");
  assert.equal(persistCalls.length, 1, "core asks to persist after the theme change");
  assert.equal(persistCalls[0].theme, "light");
}

// A set_config for theme from any place (the Settings dialog sends one) reaches the page through the step runner.
{
  const game = await loadGame({});
  const html = { dataset: {} };
  const doc = asFake({ documentElement: html, getElementById: () => null });
  const handlers = { ...webSteps.webSteps(game, asFake({}), { doc }), persistConfig: () => ({ ok: true }) };
  await stepRunner.runCommand(game, { action: "set_config", field: "theme", value: "light" }, handlers);
  assert.equal(html.dataset.theme, "light");
  await stepRunner.runCommand(game, { action: "set_config", field: "theme", value: "dark" }, handlers);
  assert.equal("theme" in html.dataset, false);
}

// The page's CSS decides whether Android hides its bars; the bridge hears only the changes.
{
  /** @type {boolean[]} */
  const heard = [];
  let cssValue = "";
  const win = /** @type {any} */ ({
    AndroidFileBridge: { setSystemBarsHidden: (/** @type {boolean} */ hidden) => heard.push(hidden) },
    document: { documentElement: {} },
    getComputedStyle: () => ({ getPropertyValue: () => cssValue }),
  });
  cssValue = " 1";
  assert.equal(themeMod.syncSystemBarsHidden(win), true, "the first answer is sent");
  assert.equal(themeMod.syncSystemBarsHidden(win), false, "the same answer is not sent again");
  cssValue = "0";
  assert.equal(themeMod.syncSystemBarsHidden(win), true, "a changed answer is sent");
  assert.deepEqual(heard, [true, false]);
  assert.equal(themeMod.syncSystemBarsHidden(/** @type {any} */ ({})), false, "outside Android nothing is called");
}

// Minimum Layout is mirrored onto the page; Hint is off only while the page says the status bar is hidden.
{
  const html = { dataset: {} };
  const page = asFake({ documentElement: html, defaultView: {} });
  themeMod.applyThemeFromConfig({ theme: "dark", minimum_layout: true }, page);
  assert.equal(html.dataset.minimumLayout, "on");
  themeMod.applyThemeFromConfig({ theme: "dark", minimum_layout: false }, page);
  assert.equal(html.dataset.minimumLayout, undefined);

  let cssValue = "0";
  const win = /** @type {any} */ ({
    document: { documentElement: {} },
    getComputedStyle: () => ({ getPropertyValue: () => cssValue }),
  });
  const legend = { hint: true, undo: true };
  assert.equal(themeMod.legendForLayout(legend, win), legend, "status shown: core's legend as it is");
  cssValue = " 1";
  assert.deepEqual(themeMod.legendForLayout(legend, win), { hint: false, undo: true }, "status hidden: Hint off only");
  assert.equal(legend.hint, true, "core's legend is not changed");
}

console.log("theme.test.mjs OK");
