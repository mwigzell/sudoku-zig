// theme.js — View menu light/dark theme via engine config.

import * as stepRunner from "../flows/step_runner.js";
import * as startup from "../flows/startup.js";
import * as settings from "./settings.js";

/** @typedef {import("../types").FlowHandlers} FlowHandlers */

const THEME_LIGHT = "light";
const THEME_DARK = "dark";
const THEME_SYSTEM = "system";
const MEDIA_DARK = "(prefers-color-scheme: dark)";

/** @param {import("../types").Config | null | undefined} config */
export function themeFromConfig(config) {
  if (config?.theme === THEME_LIGHT) return THEME_LIGHT;
  if (config?.theme === THEME_SYSTEM) return THEME_SYSTEM;
  return THEME_DARK;
}

/**
 * @param {string} theme
 * @param {typeof globalThis} [win]
 */
export function resolveEffectiveTheme(theme, win = globalThis) {
  if (theme === THEME_LIGHT) return THEME_LIGHT;
  if (theme === THEME_SYSTEM) {
    const prefersDark = typeof win?.matchMedia === "function" && win.matchMedia(MEDIA_DARK).matches === true;
    return prefersDark ? THEME_DARK : THEME_LIGHT;
  }
  return THEME_DARK;
}

/**
 * @param {string} effectiveTheme
 * @param {Window & typeof globalThis} [win]
 */
function publishAndroidSystemBars(effectiveTheme, win = /** @type {Window & typeof globalThis} */ (globalThis)) {
  const bridge = win?.AndroidFileBridge;
  if (!bridge || typeof bridge.setSystemBars !== "function") return;
  bridge.setSystemBars(effectiveTheme);
}

/** The page's CSS variable that says the system bars should be hidden: set to 1 by the phone block in landscape. */
export const SYSTEM_BARS_HIDDEN_PROPERTY = "--system-bars-hidden";

/** What the page last told Android, so the bridge is called only when the answer changes. */
/** @type {boolean | null} */
let lastBarsHidden = null;

/**
 * Tell Android to hide or show its system bars as the page's CSS asks. The page's one phone query decides; this only
 * reads the answer, so no second definition of "phone" exists. Does nothing outside the Android WebView.
 * @param {Window & typeof globalThis} [win]
 * @returns {boolean} whether the bridge was called
 */
export function syncSystemBarsHidden(win = /** @type {Window & typeof globalThis} */ (globalThis)) {
  const bridge = win?.AndroidFileBridge;
  if (!bridge || typeof bridge.setSystemBarsHidden !== "function") return false;
  const style = win.getComputedStyle(win.document.documentElement);
  const hidden = style.getPropertyValue(SYSTEM_BARS_HIDDEN_PROPERTY).trim() === "1";
  if (hidden === lastBarsHidden) return false;
  lastBarsHidden = hidden;
  bridge.setSystemBarsHidden(hidden);
  return true;
}

/**
 * @param {string} theme
 * @param {HTMLElement} root
 * @param {Window & typeof globalThis} [win]
 */
export function applyTheme(theme, root, win = /** @type {Window & typeof globalThis} */ (globalThis)) {
  const effectiveTheme = resolveEffectiveTheme(theme, win);
  if (effectiveTheme === THEME_LIGHT) root.dataset.theme = THEME_LIGHT;
  else delete root.dataset.theme;
  publishAndroidSystemBars(effectiveTheme, win);
}

/**
 * Mirror core's `color_blind` setting onto `html[data-color-blind]`, which the page's palette override keys on.
 * @param {boolean} on
 * @param {HTMLElement} root
 */
export function applyColorBlind(on, root) {
  if (on) root.dataset.colorBlind = "on";
  else delete root.dataset.colorBlind;
}

/**
 * Mirror core's `minimum_layout` setting onto `html[data-minimum-layout]`, which the page's phone block keys on.
 * @param {boolean} on
 * @param {HTMLElement} root
 */
export function applyMinimumLayout(on, root) {
  if (on) root.dataset.minimumLayout = "on";
  else delete root.dataset.minimumLayout;
}

/** The page's CSS variable that says the status bar is not shown: 1 on a phone in landscape with Minimum Layout on. */
export const STATUS_HIDDEN_PROPERTY = "--status-hidden";

/**
 * Core's legend with Hint off while the status bar is hidden, because a hint's reason shows there. The page's one
 * phone query decides, through the CSS variable; this only reads the answer.
 * @param {Record<string, boolean>} legend core's legend
 * @param {Window & typeof globalThis} [win]
 * @returns {Record<string, boolean>} the legend to draw the controls from
 */
export function legendForLayout(legend, win = /** @type {Window & typeof globalThis} */ (globalThis)) {
  const style = win?.getComputedStyle?.(win.document.documentElement);
  if (style?.getPropertyValue(STATUS_HIDDEN_PROPERTY).trim() !== "1") return legend;
  return { ...legend, hint: false };
}

/**
 * @param {import("../types").Config} config
 * @param {Document} [root]
 */
export function applyThemeFromConfig(config, root = document) {
  applyColorBlind(config?.color_blind === true, root.documentElement);
  applyMinimumLayout(config?.minimum_layout === true, root.documentElement);
  applyTheme(themeFromConfig(config), root.documentElement, root.defaultView ?? /** @type {Window & typeof globalThis} */ (globalThis));
}

/**
 * Host/engine config → `html[data-theme]` before modals (launch New runs before wireThemeMenu).
 * @param {{ ok?: boolean, snapshot?: import("../types").GameSnapshot } | null | undefined} boot
 * @param {Document} [root]
 */
export function applyBootTheme(boot, root = document) {
  if (boot?.ok && boot.snapshot?.config) applyThemeFromConfig(boot.snapshot.config, root);
}

/**
 * page.html boot order: full engine config, then theme on `<html>` before any modal; the first paint
 * reads the boot snapshot's config.
 * @param {{ ok?: boolean, config_table: import("../types").ConfigTable, snapshot: import("../types").GameSnapshot }} boot
 * @param {Document} [root]
 */
export function primeWebBootChrome(boot, root = document) {
  startup.assertWebBootConfig(boot.snapshot?.config, boot.config_table);
  applyBootTheme(boot, root);
}

/**
 * @param {import("../types").MenuBarControls} controls
 * @param {import("../types").Config} config
 */
export function syncThemeMenu(controls, config) {
  const theme = themeFromConfig(config);
  if (controls.viewSystem) {
    const on = theme === THEME_SYSTEM;
    controls.viewSystem.setAttribute("aria-checked", on ? "true" : "false");
    controls.viewSystem.classList.toggle("selected", on);
  }
  if (controls.viewLight) {
    const on = theme === THEME_LIGHT;
    controls.viewLight.setAttribute("aria-checked", on ? "true" : "false");
    controls.viewLight.classList.toggle("selected", on);
  }
  if (controls.viewDark) {
    const on = theme === THEME_DARK;
    controls.viewDark.setAttribute("aria-checked", on ? "true" : "false");
    controls.viewDark.classList.toggle("selected", on);
  }
}

/**
 * @param {import("../types").MenuBarControls} controls
 * @param {import("../types").GameApi} game
 * @param {import("../types").WebSession} session
 * @param {{ root?: Document, onChange?: () => void, steps: FlowHandlers }} options
 */
export function wireThemeMenu(
  controls,
  game,
  session,
  { root = document, onChange, steps },
) {
  const win = root.defaultView ?? globalThis;
  const mediaQuery = typeof win.matchMedia === "function" ? win.matchMedia(MEDIA_DARK) : null;
  const onSystemThemeChanged = () => {
    if (themeFromConfig(session.snapshot.config) !== THEME_SYSTEM) return;
    applyThemeFromConfig(session.snapshot.config, root);
  };
  // The page's theme is applied where every Config change lands (steps.js showGame) and at boot; the menu
  // only shows which choice is checked.
  const sync = () => syncThemeMenu(controls, session.snapshot.config);

  sync();

  /** @param {string} theme */
  const chooseTheme = async (theme) => {
    if (session.snapshot.config.theme === theme) return;
    await stepRunner.runCommand(game, settings.setConfigAction(settings.THEME_FIELD, theme), steps, () => {
      sync();
      onChange?.();
    });
  };

  controls.viewSystem?.addEventListener("click", () => void chooseTheme(THEME_SYSTEM));
  controls.viewLight?.addEventListener("click", () => void chooseTheme(THEME_LIGHT));
  controls.viewDark?.addEventListener("click", () => void chooseTheme(THEME_DARK));

  mediaQuery?.addEventListener?.("change", onSystemThemeChanged);

  return { sync, getTheme: () => themeFromConfig(session.snapshot.config) };
}
