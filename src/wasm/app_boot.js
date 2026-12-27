// app_boot.js — startup phases for web shell, delegates UI wiring to app_wire.js.

// @ts-ignore -- the host serves artifacts/glue.js at the site root, so this path exists only at run time
import * as glue from "./glue.js";
import * as clientLog from "./client_log.js";
import * as sessionMod from "./flows/session.js";
import * as startupMod from "./flows/startup.js";
import * as genClient from "./gen/gen_client.js";
import * as generating from "./dialogs/generating.js";
import * as board from "./board.js";
import * as theme from "./menus/theme.js";
import * as handedness from "./menus/handedness.js";
import * as appWire from "./app_wire.js";

const requireElement = appWire.requireElement;

/**
 * Entry point used by `page.html` module script.
 * @param {Document} root
 * @returns {Promise<void>}
 */
export async function bootSudokuWebApp(root = document) {
  const boardEl = requireElement(root, "board");
  /** @type {import("./types").GameApi | null} */
  let game = null;

  try {
    clientLog.startLine("startup", "module_start", {
      platform: globalThis.AndroidFileBridge ? "android" : "web",
      user_agent: globalThis.navigator?.userAgent ?? "",
    });
    // Boot phase 1: ensure first paint/splash is visible before wasm/network work. Android holds the window's
    // draws behind its launch splash until boot-ready, so a frame would never come there.
    if (!globalThis.AndroidFileBridge) await new Promise((resolve) => requestAnimationFrame(resolve));
    clientLog.clientLog("startup", "debug", "after_first_paint");

    // Boot phase 2: fetch + instantiate wasm artifact.
    const res = await fetch("./artifact.wasm");
    clientLog.clientLog("startup", "debug", "artifact_fetch_response", { status: res.status });
    if (!res.ok) throw new Error(`fetch failed: ${res.status} ${res.statusText}`);
    const bytes = new Uint8Array(await res.arrayBuffer());
    clientLog.clientLog("startup", "debug", "artifact_bytes", { bytes: bytes.length });

    const loaded = await glue.loadArtifact(bytes);
    game = loaded;
    loaded.setLogListener(clientLog.coreLine);
    loaded.setFrontEnd(appWire.frontEndName());
    clientLog.clientLog("startup", "debug", "wasm_loaded");

    // Boot phase 3: wire generation modal and optional worker generation context.
    const generatingModal = generating.wireGeneratingModal({
      genText: loaded.getGenText(),
      el: requireElement(root, "generating-modal"),
      titleEl: requireElement(root, "generating-modal-title"),
      continueBtn: /** @type {HTMLButtonElement} */ (root.getElementById("generating-modal-continue")),
      cancelBtn: /** @type {HTMLButtonElement} */ (root.getElementById("generating-modal-cancel")),
      retryBtn: /** @type {HTMLButtonElement} */ (root.getElementById("generating-modal-retry")),
      spinnerEl: requireElement(root, "generating-spinner"),
      msgEl: requireElement(root, "generating-modal-msg"),
      progressRowsEl: requireElement(root, "generating-progress-rows"),
    });
    const genWorker = genClient.canUseGenWorker()
      ? { workerUrl: new URL("./gen_worker.js", import.meta.url).href, wasmBytes: bytes }
      : undefined;

    // Boot phase 4: fetch host startup contract + bootstrap engine config.
    const boot = await startupMod.initializeWebSession(loaded);
    clientLog.clientLog("startup", "info", "host_config_loaded", { log_level: boot?.snapshot?.config?.log_level ?? null });
    if (!boot.ok) throw new Error(boot.error ?? "session init failed");
    theme.primeWebBootChrome(boot, root);
    handedness.applyHandednessFromConfig(boot.snapshot.config, root);

    // Boot phase 5: wire the UI around the idle session.
    const session = sessionMod.createWebSessionFromStartup(boot);
    sessionMod.showCurrentFileLabel(null, loaded.getCoreText().UNSAVED_FILE_LABEL, root);
    board.renderBoard(boardEl, session.snapshot);
    const app = appWire.wireSudokuApp({
      game: loaded,
      session,
      generatingModal,
      genWorker,
      root,
    });

    await globalThis.__hideSudokuBootSplash?.();
    globalThis.__sudokuSignalAndroidBootReady?.();
    clientLog.logUncaughtErrors(globalThis);
    clientLog.clientLog("startup", "info", "ready");

    // Boot phase 6: core startup flow decides restore / new / idle; its dialogs need the splash gone.
    const outcome = await startupMod.runStartupFlow(loaded, boot, app.steps, app.showGame);
    clientLog.clientLog("startup", "info", "startup_flow_complete", { kind: outcome.kind });
    // Android: a file another app handed over before the page booted opens now; absent elsewhere.
    app.startupFinished();
    void globalThis.__sudokuIncoming?.();
  } catch (err) {
    const thrown = /** @type {import("./types").ErrorLike} */ (err);
    const errorText = thrown && thrown.message ? thrown.message : String(err);
    clientLog.clientLog("startup", "err", "boot_failed", { error: errorText });
    if (game) clientLog.useCore(game);
    else clientLog.writeWaitingWithoutCore();
    globalThis.__sudokuSignalAndroidBootReady?.();
    clientLog.logUncaughtErrors(globalThis);
    globalThis.__sudokuShowBootFailure?.();
  }
}
