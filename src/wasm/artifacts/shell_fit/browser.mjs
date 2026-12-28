// Headless Chromium plumbing for the shell-fit gate: browser discovery, the static page server and a CDP client.
// Knows nothing about layout; `startSession` hands the runner a booted browser, a URL and a `close`.

import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, extname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const artifactsDir = dirname(dirname(fileURLToPath(import.meta.url))); // src/wasm/artifacts
const wasmSrc = dirname(artifactsDir); // src/wasm
const repoRoot = dirname(dirname(wasmSrc));

/** How often removing the browser's profile directory retries while its helper processes still write there. */
const PROFILE_RM_RETRIES = 10;

/** Pause between those retries, in milliseconds. */
const PROFILE_RM_RETRY_MS = 100;

/** Where Google Chrome installs on macOS; a Mac has no `google-chrome` on PATH. */
const MACOS_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

/** How long one browser command or one page boot may take before the gate calls it broken. */
const COMMAND_TIMEOUT_MS = 15_000;

/** The host startup contract the served page boots from (mirrors the serving host's `/host-config.json`). */
const HOST_CONFIG = {
  config: {
    difficulty: "easy",
    log_level: "info",
    theme: "dark",
    handedness: "right",
    show_region: false,
    warn_solvability: false,
    auto_restore: false,
    auto_new: false,
    auto_save: false,
    color_blind: false,
  },
  startup_save_path: null,
  startup_target: null,
};

/** File extension to the content type the static server answers with. */
const CONTENT_TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json",
  ".webmanifest": "application/manifest+json",
  ".wasm": "application/wasm",
  ".png": "image/png",
  ".svg": "image/svg+xml",
};

/**
 * Set the Handedness the served host config carries; it is read at each page boot.
 * @param {string} value the Config value the next page boots with
 */
export function setHandedness(value) {
  HOST_CONFIG.config.handedness = value;
}

/**
 * Set the color-blind palette the served host config carries; it is read at each page boot.
 * @param {boolean} on the Config value the next page boots with
 */
export function setColorBlind(on) {
  HOST_CONFIG.config.color_blind = on;
}

/**
 * Set Minimum Layout in the served host config; it is read at each page boot.
 * @param {boolean} on the Config value the next page boots with
 */
export function setMinimumLayout(on) {
  HOST_CONFIG.config.minimum_layout = on;
}

/**
 * Find an executable on PATH without shelling out.
 * @param {string} name file name to look for
 * @returns {string | null} absolute path when found and executable
 */
function findOnPath(name) {
  for (const dir of (process.env.PATH ?? "").split(":")) {
    if (!dir) continue;
    const candidate = join(dir, name);
    try {
      if (existsSync(candidate) && (statSync(candidate).mode & 0o111) !== 0) return candidate;
    } catch {
      // Unreadable PATH entry: keep looking.
    }
  }
  return null;
}

/**
 * Resolve the Chromium binary the gate drives. Fails loudly rather than skipping: a missing browser
 * is a broken gate, not a pass. The binary must answer `Emulation.setDeviceMetricsOverride`, which
 * desktop-brand browsers built on their own windowing (Vivaldi) do not — hence plain Chromium/Chrome.
 * @returns {string} absolute path to a Chromium executable
 */
function resolveBrowser() {
  const override = process.env.SUDOKU_TEST_BROWSER;
  if (override) {
    if (!existsSync(override)) {
      throw new Error(`SUDOKU_TEST_BROWSER is set to ${override}, which does not exist`);
    }
    return override;
  }
  const names = ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable"];
  for (const name of names) {
    const found = findOnPath(name);
    if (found) return found;
  }
  const cached = chromeForTestingBuild();
  if (cached) return cached;
  if (process.platform === "darwin" && existsSync(MACOS_CHROME)) return MACOS_CHROME;
  throw new Error(
    `no Chromium binary for the measured-layout gate; looked for ${names.join(", ")} on PATH, a ` +
      `Chrome-for-Testing build under ${join(homedir(), ".agent-browser", "browsers")} and ${MACOS_CHROME} on macOS. ` +
      `Install chromium, or set SUDOKU_TEST_BROWSER to a Chromium executable.`,
  );
}

/**
 * A Chrome-for-Testing build parked by local browser tooling, used when no Chromium is on PATH.
 * @returns {string | null} executable path
 */
function chromeForTestingBuild() {
  const root = join(homedir(), ".agent-browser", "browsers");
  if (!existsSync(root)) return null;
  const builds = readdirSync(root)
    .filter((entry) => entry.startsWith("chrome-"))
    .sort()
    .reverse();
  for (const build of builds) {
    const executable = join(root, build, "chrome");
    if (existsSync(executable)) return executable;
  }
  return null;
}

/** Every file under `src/wasm`, keyed by base name, for the page's flat URL namespace (`/board.js`, `/menus/menu.js`, …). */
const assetIndex = new Map();

/**
 * Index `src/wasm` recursively so the server can answer the page's flat module URLs.
 * @param {string} dir directory to walk
 */
function indexDir(dir) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      indexDir(full);
      continue;
    }
    const list = assetIndex.get(entry.name) ?? [];
    list.push(full);
    assetIndex.set(entry.name, list);
  }
}

/**
 * Map a request URL path onto a file on disk.
 * @param {string} urlPath request path, e.g. `/flows/steps.js`
 * @returns {string | null} file path, or null when nothing matches
 */
function resolveAsset(urlPath) {
  if (urlPath === "/" || urlPath === "/index.html") return join(artifactsDir, "page.html");
  const bare = urlPath.replace(/^\/+/, "");
  const direct = [join(wasmSrc, bare), join(artifactsDir, bare)].find(
    (path) => existsSync(path) && statSync(path).isFile(),
  );
  if (direct) return direct;

  const matches = assetIndex.get(bare.split("/").pop() ?? "") ?? [];
  if (matches.length === 1) return matches[0];
  if (matches.length > 1) {
    throw new Error(`asset ${urlPath} is ambiguous: ${matches.map((m) => relative(repoRoot, m)).join(", ")}`);
  }
  return null;
}

/**
 * Static server for the shell, plus the host startup endpoints the page fetches at boot.
 * @returns {Promise<{ server: import("node:http").Server, port: number }>} listening server and its port
 */
async function startServer() {
  indexDir(wasmSrc);
  const server = createServer((req, res) => {
    const urlPath = (req.url ?? "/").split("?")[0];
    if (urlPath === "/host-config.json" || urlPath === "/build-info.json") {
      const body = urlPath === "/host-config.json" ? HOST_CONFIG : { debug_build: false };
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify(body));
      return;
    }
    // The page posts its client log here; a 404 would make it log a console error on every line.
    if (urlPath === "/client-log") {
      res.writeHead(204);
      res.end();
      return;
    }
    let file;
    try {
      file = resolveAsset(urlPath);
    } catch (err) {
      res.writeHead(500, { "content-type": "text/plain" });
      res.end(String(err && err.message ? err.message : err));
      return;
    }
    if (!file) {
      res.writeHead(404, { "content-type": "text/plain" });
      res.end(`not found: ${urlPath}`);
      return;
    }
    res.writeHead(200, { "content-type": CONTENT_TYPES[extname(file)] ?? "application/octet-stream" });
    res.end(readFileSync(file));
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(undefined)));
  const address = /** @type {import("node:net").AddressInfo} */ (server.address());
  return { server, port: address.port };
}

/**
 * Minimal CDP client: JSON-RPC over one page-target WebSocket. Every command times out, so a browser
 * that stops answering fails the gate instead of hanging it.
 * @param {string} wsUrl DevTools websocket URL of the page target
 */
async function connectCdp(wsUrl) {
  const socket = new WebSocket(wsUrl);
  const pending = new Map();
  /** Events arrive unsolicited (no id); listeners collect them, e.g. page crashes and console errors. */
  const eventListeners = [];
  let nextId = 1;
  await new Promise((resolve, reject) => {
    socket.addEventListener("open", resolve, { once: true });
    socket.addEventListener("error", () => reject(new Error(`CDP socket failed: ${wsUrl}`)), { once: true });
  });
  socket.addEventListener("message", (event) => {
    const message = JSON.parse(event.data);
    if (message.method) {
      for (const listener of eventListeners) listener(message);
      return;
    }
    const entry = pending.get(message.id);
    if (!entry) return;
    pending.delete(message.id);
    if (message.error) entry.reject(new Error(`${entry.method}: ${message.error.message}`));
    else entry.resolve(message.result);
  });
  return {
    /**
     * @param {string} method CDP method
     * @param {object} [params] method parameters
     * @returns {Promise<any>} method result
     */
    send(method, params = {}) {
      const id = nextId++;
      const answered = new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject, method });
        socket.send(JSON.stringify({ id, method, params }));
      });
      let timer;
      const timeout = new Promise((_, reject) => {
        timer = setTimeout(
          () => reject(new Error(`${method} did not answer within ${COMMAND_TIMEOUT_MS}ms`)),
          COMMAND_TIMEOUT_MS,
        );
      });
      // A watchdog, not a wait: clear it so a finished run exits at once.
      return Promise.race([answered, timeout]).finally(() => clearTimeout(timer));
    },
    close() {
      socket.close();
    },
    /**
     * Subscribe to CDP events such as `Runtime.exceptionThrown`.
     * @param {(message: any) => void} listener called for every event
     */
    on(listener) {
      eventListeners.push(listener);
    },
  };
}

/** The CDP client `startSession` hands out. */
/** @typedef {Awaited<ReturnType<typeof connectCdp>>} Cdp */

/**
 * Start a headless browser and attach to a fresh page target.
 * @param {string} binary Chromium executable
 * @returns {Promise<{ cdp: Cdp, child: import("node:child_process").ChildProcess, profile: string }>}
 */
async function launchBrowser(binary) {
  const profile = mkdtempSync(join(tmpdir(), "sudoku-shell-fit-"));
  const child = spawn(
    binary,
    [
      "--headless",
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-gpu",
      "--disable-extensions",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`,
      "about:blank",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  let stderr = "";
  child.stderr.on("data", (chunk) => {
    stderr += String(chunk);
  });

  const portFile = join(profile, "DevToolsActivePort");
  const deadline = Date.now() + 30_000;
  while (!existsSync(portFile)) {
    if (child.exitCode !== null) throw new Error(`browser exited (${child.exitCode}) before CDP was ready:\n${stderr}`);
    if (Date.now() > deadline) throw new Error(`browser did not open CDP on ${portFile}:\n${stderr}`);
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const port = readFileSync(portFile, "utf8").split("\n")[0];
  // A page target of our own: the browser's first window may be its own UI, not an empty page.
  const target = await (
    await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: "PUT" })
  ).json();
  const cdp = await connectCdp(target.webSocketDebuggerUrl);
  return { cdp, child, profile };
}

/**
 * Evaluate an expression in the page and return its value.
 * @param {Cdp} cdp client
 * @param {string} expression JavaScript expression
 * @returns {Promise<any>} evaluated value
 */
export async function evaluate(cdp, expression) {
  const result = await cdp.send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
  if (result.exceptionDetails) {
    throw new Error(`page evaluation failed: ${result.exceptionDetails.text} ${expression}`);
  }
  return result.result.value;
}

/** Id of the script that scales the root font on every new document, or null when none is installed. */
let fontScaleScriptId = null;

/**
 * Scale the root font of every document the page loads next, replacing any earlier scale.
 * @param {Cdp} cdp client
 * @param {number} scale 1 leaves the page alone; 1.3 is Android's largest font size
 */
async function applyFontScale(cdp, scale) {
  if (fontScaleScriptId !== null) {
    await cdp.send("Page.removeScriptToEvaluateOnNewDocument", { identifier: fontScaleScriptId });
    fontScaleScriptId = null;
  }
  if (scale === 1) return;
  // A root font percentage moves every rem, as the system font size does in the Android WebView.
  const rule = `html { font-size: ${scale * 100}%; }`;
  const source = `document.addEventListener("DOMContentLoaded", () => {
    const style = document.createElement("style");
    style.textContent = ${JSON.stringify(rule)};
    document.head.append(style);
  });`;
  const added = await cdp.send("Page.addScriptToEvaluateOnNewDocument", { source });
  fontScaleScriptId = added.identifier;
}

/**
 * Load the shell at one viewport and wait until the grid has rendered.
 * @param {Cdp} cdp client
 * @param {string} url page URL
 * @param {{ width: number, height: number, label: string, fontScale?: number }} viewport target viewport in CSS
 *   pixels; `fontScale` stands in for Android's font size setting by scaling the root font before the page boots
 */
export async function openShell(cdp, url, viewport) {
  await cdp.send("Page.enable");
  await cdp.send("Runtime.enable");
  await applyFontScale(cdp, viewport.fontScale ?? 1);
  await cdp.send("Emulation.setDeviceMetricsOverride", {
    width: viewport.width,
    height: viewport.height,
    deviceScaleFactor: 1,
    mobile: false,
  });
  await cdp.send("Page.navigate", { url });

  const deadline = Date.now() + 30_000;
  for (;;) {
    const ready = await evaluate(
      cdp,
      "({ done: document.readyState === 'complete', cells: document.querySelectorAll('#board [role=\"gridcell\"]').length })",
    );
    if (ready.done && ready.cells === 81) break;
    if (Date.now() > deadline) {
      throw new Error(
        `${url} did not finish booting at ${viewport.width}x${viewport.height}: ` +
          `readyState complete=${ready.done}, grid cells=${ready.cells} (expected 81)`,
      );
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  await evaluate(cdp, "document.fonts.ready.then(() => true)");
}

/**
 * Boot the server and a headless browser for one gate run.
 * @returns {Promise<{ browserPath: string, url: string, cdp: Cdp, close: () => void }>} `close` tears everything down
 */
export async function startSession() {
  const browserPath = resolveBrowser();
  const { server, port } = await startServer();
  const url = `http://127.0.0.1:${port}/`;
  const { cdp, child, profile } = await launchBrowser(browserPath);
  const close = () => {
    cdp.close();
    child.kill("SIGKILL");
    server.close();
    // The browser's helper processes can outlive the killed main process and still write into the profile.
    rmSync(profile, { recursive: true, force: true, maxRetries: PROFILE_RM_RETRIES, retryDelay: PROFILE_RM_RETRY_MS });
  };
  return { browserPath, url, cdp, close };
}
