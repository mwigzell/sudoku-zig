// android_bridge.js — Android WebView only: wraps the Java `__SudokuAndroidBridge` (string results)
// as `window.AndroidFileBridge` (JS objects). Loaded as a classic <head> script so the bridge exists
// before any app code looks for it; does nothing outside Android.
/** @param {Window} win the page's global object (`globalThis`, passed in below) */
(function (win) {
  const bridge = win.__SudokuAndroidBridge;
  if (!bridge) return;
  /** A modal dialog that is showing. */
  const OPEN_DIALOG_SELECTOR = '[role="dialog"]:not([hidden]), [role="alertdialog"]:not([hidden])';
  /** The button inside a dialog that Back presses: its Close, OK or Cancel. */
  const BACK_BUTTON_SELECTOR = "[data-back]";
  /** The menu bar while its titles or a dropdown are shown, and the hamburger that closes them. */
  const OPEN_MENU_SELECTOR = '#menu-bar[data-expanded="true"]';
  const MENU_TOGGLE_SELECTOR = "#menu-toggle";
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

  // Back, for the activity's Back callback: press the open dialog's dismiss button (marked `data-back`, so a
  // new dialog needs only that marker), else close the open menu. True when something was open, so the
  // activity leaves Back to the system only when the player sees nothing to close.
  win.__sudokuBack = () => {
    const doc = win.document;
    const dialog = doc.querySelector(OPEN_DIALOG_SELECTOR);
    if (dialog) {
      const dismiss = /** @type {HTMLElement | null} */ (dialog.querySelector(BACK_BUTTON_SELECTOR));
      // No marked button (a prompt that offers no dismiss) or a disabled one: Back is still the dialog's, so it does nothing.
      dismiss?.click();
      return true;
    }
    if (doc.querySelector(OPEN_MENU_SELECTOR)) {
      /** @type {HTMLElement | null} */ (doc.querySelector(MENU_TOGGLE_SELECTOR))?.click();
      return true;
    }
    // Nothing open: core's save_guard decides whether to ask. `__sudokuSaveGuard` is the app's, set once it
    // holds the game; before that the system goes back. Java cannot wait for the flow, so it is told when it ends.
    const guard = win.__sudokuSaveGuard;
    if (!guard) return false;
    goBackWhenGuardEnds(guard);
    return true;
  };

  /**
   * Run the guard, then tell Java to go back. A guard that fails to run is logged and Back still goes, so it is never stuck.
   * @param {() => Promise<unknown>} guard
   */
  function goBackWhenGuardEnds(guard) {
    const goBack = () => native.saveGuardDone();
    Promise.resolve(guard()).then(goBack, (err) => {
      console.warn(`save_guard failed: ${err}`);
      goBack();
    });
  }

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
    takeIncomingFile: () => text(native.takeIncomingFile()),
    takeIncomingText: () => text(native.takeIncomingText()),
    readClipboard: () => text(native.readClipboard()),
    openIncoming: (uri) => JSON.parse(native.openIncoming(text(uri))),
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
