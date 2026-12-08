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

  /** @type {import("./types").AndroidFileBridge} */
  win.AndroidFileBridge = {
    save: (base64, suggestedName) => JSON.parse(native.save(text(base64), text(suggestedName))),
    saveAs: (base64, suggestedName) => JSON.parse(native.saveAs(text(base64), text(suggestedName))),
    autosave: (base64, suggestedName) => JSON.parse(native.autosave(text(base64), text(suggestedName))),
    defaultFileExists: (suggestedName) => native.defaultFileExists(text(suggestedName)) === true,
    reclaimFile: (base64) => JSON.parse(native.reclaimFile(text(base64))),
    open: () => JSON.parse(native.open()),
    importPuzzle: () => JSON.parse(native.importPuzzle()),
    exportPuzzle: (base64, suggestedName) => JSON.parse(native.exportPuzzle(text(base64), text(suggestedName))),
    setCurrentFile: (uri, name) => native.setCurrentFile(text(uri), text(name)),
    readCurrentFile: () => JSON.parse(native.readCurrentFile()),
    currentSudokuFileName: () => text(native.currentSudokuFileName()),
    currentFileUri: () => text(native.currentFileUri()),
    currentBoundKind: () => /** @type {import("./types").Folder | ""} */ (text(native.currentBoundKind())),
    setSystemBars: (themeName) => native.setSystemBars(String(themeName || "dark")),
    notifyWebBootReady: () => native.notifyWebBootReady(),
    bootFailedText: () => text(native.bootFailedText()),
  };
})(globalThis);
