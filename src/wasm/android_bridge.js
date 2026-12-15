// android_bridge.js — Android WebView only: wraps the Java `__SudokuAndroidBridge` (string results)
// as `window.AndroidFileBridge` (JS objects). Loaded as a classic <head> script so the bridge exists
// before any app code looks for it; does nothing outside Android.
/** @param {Window} win the page's global object (`globalThis`, passed in below) */
(function (win) {
  const bridge = win.__SudokuAndroidBridge;
  if (!bridge) return;
  // The Java side returns strings, a boolean or nothing; each wrapper below knows which.
  const native = /** @type {Record<string, (...args: string[]) => any>} */ (bridge);
  /** @param {unknown} value */
  const text = (value) => String(value || "");
  /** The SaveHandle core holds, as the JSON the Java side reads its Uri from; "" when there is none. */
  const targetText = (/** @type {unknown} */ target) => (target ? JSON.stringify(target) : "");

  // Android is the platform that lists extra Help rows; the shell reads them when it builds the menu.
  // The labels are Android's own wording; each handler only asks the Java side to act.
  win.platformMenuRows = [
    { id: "help-rate", label: "Rate Me", onClick: () => native.rateApp() },
    { id: "help-share", label: "Share Me", onClick: () => native.shareApp() },
  ];

  /** @type {import("./types").AndroidFileBridge} */
  win.AndroidFileBridge = {
    save: (base64, suggestedName, target) =>
      JSON.parse(native.save(text(base64), text(suggestedName), targetText(target))),
    saveAs: (base64, suggestedName, target) =>
      JSON.parse(native.saveAs(text(base64), text(suggestedName), targetText(target))),
    autosave: (base64, suggestedName, target) =>
      JSON.parse(native.autosave(text(base64), text(suggestedName), targetText(target))),
    targetFileExists: (target) => native.targetFileExists(targetText(target)) === true,
    defaultFileExists: (suggestedName) => native.defaultFileExists(text(suggestedName)) === true,
    reclaimFile: (base64) => JSON.parse(native.reclaimFile(text(base64))),
    open: (target) => JSON.parse(native.open(targetText(target))),
    importPuzzle: () => JSON.parse(native.importPuzzle()),
    exportPuzzle: (base64, suggestedName) => JSON.parse(native.exportPuzzle(text(base64), text(suggestedName))),
    readCurrentFile: (target) => JSON.parse(native.readCurrentFile(targetText(target))),
    setSystemBars: (themeName) => native.setSystemBars(String(themeName || "dark")),
    // The one wrapper that passes a boolean: the Java method takes a boolean, not a string.
    setSystemBarsHidden: (hidden) => /** @type {any} */ (bridge).setSystemBarsHidden(hidden === true),
    notifyWebBootReady: () => native.notifyWebBootReady(),
    bootFailedText: () => text(native.bootFailedText()),
  };
})(globalThis);
