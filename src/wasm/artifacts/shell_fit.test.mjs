// shell_fit.test.mjs — measured layout: the shipped shell must fit the viewport without the document scrolling.
// Drives headless Chromium over CDP against a local static server of the real page + wasm artifact.

import { spawn } from "node:child_process";
import { createServer } from "node:http";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
} from "node:fs";
import { homedir, tmpdir } from "node:os";
import { dirname, extname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";

const here = dirname(fileURLToPath(import.meta.url));
const wasmSrc = dirname(here); // src/wasm
const repoRoot = dirname(dirname(wasmSrc));

/** The one gate size for menus, dialogs and the key text: the smallest landscape window. */
const LANDSCAPE_FLOOR = { width: 720, height: 360, label: "landscape floor" };

/** The smallest portrait window (ADR-0027): the portrait menu and dialog check measures at this size. */
const PORTRAIT_FLOOR = { width: 360, height: 720, label: "portrait floor" };

/** Two platform Help rows, as Android lists them, so the gate measures Help with its longest content. */
const PLATFORM_ROWS = [
  { id: "gate-rate", label: "Rate Me" },
  { id: "gate-share", label: "Share Me" },
];

/** Viewports the shell must fit, in CSS pixels. `bands` (portrait only) is what the F bands must be: the cap when the
 *  window has room for it, some (non-zero, under the cap) when it has less, none when it has none. `device` is the Agent_API_30 emulator's page: 720x1280 at dpr 2,
 *  less 24px for the status bar and 48px for the navigation bar. */
const VIEWPORTS = [
  { width: 360, height: 720, label: "smallest supported", bands: "cap" },
  { width: 393, height: 560, label: "small phone", bands: "none" },
  { width: 360, height: 568, label: "device", bands: "none" },
  { width: 360, height: 590, label: "just under 600" },
  { width: 393, height: 700, label: "tall phone", bands: "cap" },
  { width: 600, height: 900, label: "small tablet", bands: "some" },
  { width: 720, height: 1280, label: "large", bands: "cap" },
  { width: 1280, height: 800, label: "desktop" },
  LANDSCAPE_FLOOR,
  { width: 720, height: 520, label: "landscape tablet" },
  { width: 1600, height: 500, label: "wide landscape, capped" },
];

/** Shell regions that must stay fully visible: menubar, status bar, board and play pad. */
const REGION_SELECTORS = ["#app", "#menu-bar", "#status-bar", "#board", "#play-pad"];

/** Regions that share the board's column and must be centred on it. */
const BAR_SELECTORS = ["#status-bar", "#play-pad"];

/** Subpixel slack for layout rounding; anything larger is a real overflow. */
const EDGE_TOLERANCE_PX = 1;

/** How often removing the browser's profile directory retries while its helper processes still write there. */
const PROFILE_RM_RETRIES = 10;

/** Pause between those retries, in milliseconds. */
const PROFILE_RM_RETRY_MS = 100;

/** Where Google Chrome installs on macOS; a Mac has no `google-chrome` on PATH. */
const MACOS_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

/** Phone detection, as in the page's one phone media query: a window whose short side is under this is a phone. */
const TABLET_MIN_SHORT_SIDE_PX = 500;

/** Side gutter phones keep between the screen edge and the board, status bar and pad. */
const COMPACT_GUTTER_PX = 8;

/**
 * Portrait has an F band below the menubar, the board, the status bar and the pad. Each is the cap (a share of the
 * board) when the window has spare height and 0 when it has none; a phone never has the one below the menubar.
 * @param {Awaited<ReturnType<typeof measure>>} layout measured layout
 * @param {{ bottom: number, top: number, width: number }} board the board's box
 * @param {"cap" | "some" | "none" | undefined} bands what the viewport is known to give: the cap, some spare-limited
 *   share of it, or 0 (undefined: only check the cap)
 * @returns {string[]} human-readable failures
 */
function portraitGapFailures(layout, board, bands) {
  const app = layout.regions["#app"];
  const bar = layout.regions["#menu-bar"];
  const status = layout.regions["#status-bar"];
  const pad = layout.regions["#play-pad"];
  if (!app || !bar || !status || !pad) return [];
  const cap = F_PER_BOARD * board.width;
  const phone = layout.innerWidth < TABLET_MIN_SHORT_SIDE_PX;
  // "some" bands are checked as non-zero below; `full` is only the expected size for "cap" and "none".
  const full = bands === "cap" ? cap : bands === "some" ? EDGE_TOLERANCE_PX + 1 : 0;
  /** @type {Array<[string, number, number]>} */
  const gaps = [
    ["menubar and board", board.top - bar.bottom, phone ? 0 : full],
    ["board and status bar", status.top - board.bottom, full],
    ["status bar and play pad", pad.top - status.bottom, full],
  ];
  const failures = [];
  for (const [parts, gap, expected] of gaps) {
    if (gap > cap + EDGE_TOLERANCE_PX) failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; the cap is ${cap.toFixed(1)}px`);
    else if (bands === "some") {
      if (expected > 0 && gap <= EDGE_TOLERANCE_PX) failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; expected some`);
    } else if (bands && Math.abs(gap - expected) > EDGE_TOLERANCE_PX) {
      failures.push(`F between the ${parts} is ${gap.toFixed(1)}px; expected ${expected.toFixed(1)}px`);
    }
  }
  const below = app.bottom - pad.bottom;
  if (below > cap + EDGE_TOLERANCE_PX) {
    failures.push(`F below the play pad is ${below.toFixed(1)}px; the cap is ${cap.toFixed(1)}px`);
  } else if (bands === "some") {
    if (below <= EDGE_TOLERANCE_PX) failures.push(`F below the play pad is ${below.toFixed(1)}px; expected some`);
  } else if (bands && Math.abs(below - full) > EDGE_TOLERANCE_PX) {
    failures.push(`F below the play pad is ${below.toFixed(1)}px; expected ${full.toFixed(1)}px`);
  }
  return failures;
}

/** Share of the room a landscape board must take, in the dimension that limits it. */
const LANDSCAPE_FILL_MIN = 0.8;

/** Right column's width as a multiple of the board (--pad-width-ratio in the page's CSS). */
const LANDSCAPE_PAD_RATIO = 0.7;

/** An F band on a tablet as a fraction of the board (--f-outer-ratio in the page's CSS). */
const F_PER_BOARD = 0.03;

/** The F between the board and the pad column in compressed landscape, as a share of the board. */
const LANDSCAPE_MID_COMPRESSED_PER_BOARD = 0.15;

/** How long a resize gets to settle before its page errors are read. */
const RESIZE_SETTLE_MS = 350;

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
    show_marks: true,
  },
  startup_save_path: null,
  startup_target: null,
};

/** The two Handedness values core offers; the whole gate runs once for each. */
const HANDEDNESS_VALUES = ["right", "left"];

/** The value the served host config carries now: `HOST_CONFIG` is read at each page boot. */
let activeHandedness = "right";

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
  if (urlPath === "/" || urlPath === "/index.html") return join(here, "page.html");
  const bare = urlPath.replace(/^\/+/, "");
  const direct = [join(wasmSrc, bare), join(here, bare)].find(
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

/**
 * Start a headless browser and attach to a fresh page target.
 * @param {string} binary Chromium executable
 * @returns {Promise<{ cdp: Awaited<ReturnType<typeof connectCdp>>, child: import("node:child_process").ChildProcess, profile: string }>}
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
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} expression JavaScript expression
 * @returns {Promise<any>} evaluated value
 */
async function evaluate(cdp, expression) {
  const result = await cdp.send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
  if (result.exceptionDetails) {
    throw new Error(`page evaluation failed: ${result.exceptionDetails.text} ${expression}`);
  }
  return result.result.value;
}

/**
 * Load the shell at one viewport and wait until the grid has rendered.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} url page URL
 * @param {{ width: number, height: number, label: string }} viewport target viewport in CSS pixels
 */
async function openShell(cdp, url, viewport) {
  await cdp.send("Page.enable");
  await cdp.send("Runtime.enable");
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
 * Measure the shell in the loaded page.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @returns {Promise<{ scrollHeight: number, padOverflow: number, scrollWidth: number, innerWidth: number, innerHeight: number, icons: { menu: { width: number, height: number } | null, gear: { width: number, height: number } | null }, regions: Record<string, { top: number, left: number, bottom: number, right: number, width: number, height: number } | null> }>}
 */
async function measure(cdp) {
  const expression = `(() => {
    const scrolling = document.scrollingElement || document.documentElement;
    const regions = {};
    for (const selector of ${JSON.stringify(REGION_SELECTORS)}) {
      const el = document.querySelector(selector);
      if (!el) { regions[selector] = null; continue; }
      const r = el.getBoundingClientRect();
      regions[selector] = { top: r.top, left: r.left, bottom: r.bottom, right: r.right, width: r.width, height: r.height };
    }
    // The menubar's two icons are drawn, not typed, so one size means one look on every font.
    const iconSize = (selector) => {
      const icon = document.querySelector(selector + ' svg');
      if (!icon) return null;
      const r = icon.getBoundingClientRect();
      return { width: r.width, height: r.height };
    };
    const icons = { menu: iconSize('#menu-toggle'), gear: iconSize('#settings-gear') };
    const padBox = document.querySelector('#play-pad').getBoundingClientRect();
    const keyBottoms = [...document.querySelectorAll('#play-pad .play-pad-btn')].map((el) => el.getBoundingClientRect().bottom);
    return {
      // How far the lowest key hangs below the pad's own box: positive means the pad clips its last row.
      padOverflow: Math.max(...keyBottoms) - padBox.bottom,
      scrollHeight: scrolling.scrollHeight,
      scrollWidth: scrolling.scrollWidth,
      innerWidth: window.innerWidth,
      innerHeight: window.innerHeight,
      icons,
      regions,
    };
  })()`;
  return evaluate(cdp, expression);
}

/**
 * Scroll the document and report where it came to rest.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @returns {Promise<number>} `window.scrollY` after scrolling down 40px
 */
async function scrollDownAndRead(cdp) {
  return evaluate(
    cdp,
    `new Promise((resolve) => {
      window.scrollTo(0, 40);
      requestAnimationFrame(() => requestAnimationFrame(() => resolve(window.scrollY)));
    })`,
  );
}

/**
 * Read the board's CSS floor and its drawn width, so the two can be compared.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @returns {Promise<{ width: number, floor: number }>} board width in px and its min-width
 */
async function measureBoardFloor(cdp) {
  return evaluate(
    cdp,
    `(() => {
      const board = document.getElementById("board");
      const style = getComputedStyle(board);
      return { width: board.getBoundingClientRect().width, floor: parseFloat(style.minWidth) || 0 };
    })()`
  );
}

/**
 * Landscape arrangement: the board on one side; the menubar over the pad on the other, both flush with the board's top and
 * bottom; the status bar spans below them, no wider than the aspect cap. Right-handed puts the board right, left-handed left.
 * @param {Awaited<ReturnType<typeof measure>>} layout measured layout
 * @param {{ top: number, left: number, bottom: number, right: number, width: number, height: number }} board the board's box
 * @returns {string[]} human-readable failures
 */
function landscapeFailures(layout, board, handedness) {
  const failures = [];
  const rightHanded = handedness === "right";
  const bar = layout.regions["#menu-bar"];
  const pad = layout.regions["#play-pad"];
  const status = layout.regions["#status-bar"];
  if (!bar || !pad || !status) return ["menubar, play pad or status bar is missing from the layout"];
  const slack = 2 * EDGE_TOLERANCE_PX;
  // The controls column sits left of the board when right-handed, right of it when left-handed.
  const besideBoard = (box) => (rightHanded ? box.right <= board.left + EDGE_TOLERANCE_PX : box.left >= board.right - EDGE_TOLERANCE_PX);
  if (!besideBoard(pad)) failures.push(`play pad is not on the ${rightHanded ? "left" : "right"} of the board`);
  if (!besideBoard(bar)) failures.push(`menubar is not on the ${rightHanded ? "left" : "right"} of the board`);
  if (Math.abs(bar.top - board.top) > slack) failures.push(`menubar top is ${(bar.top - board.top).toFixed(1)}px off the board's top`);
  if (Math.abs(pad.bottom - board.bottom) > slack) {
    failures.push(`play pad bottom is ${(pad.bottom - board.bottom).toFixed(1)}px off the board's bottom`);
  }
  if (Math.abs(bar.right - pad.right) > slack || Math.abs(bar.left - pad.left) > slack) {
    failures.push("menubar and play pad edges differ");
  }
  if (bar.bottom > pad.top + EDGE_TOLERANCE_PX) failures.push("menubar overlaps the play pad");
  const below = Math.max(board.bottom, pad.bottom);
  if (status.top < below - EDGE_TOLERANCE_PX) failures.push("status bar overlaps the board or the pad");
  // F columns: left of the board, between it and the pad column, and right of the pad; the status bar runs from the board's left to the pad's right.
  // A phone (under 500px high) is compressed on both axes: no F columns and no F rows; from 500px up, one F band each.
  const tablet = layout.innerHeight >= TABLET_MIN_SHORT_SIDE_PX;
  const band = tablet ? F_PER_BOARD * board.width : 0;
  // The F between the board and the pad stays while compressed, wider so the pad reads as its own container.
  const midBand = (tablet ? F_PER_BOARD : LANDSCAPE_MID_COMPRESSED_PER_BOARD) * board.width;
  if (Math.abs(status.top - below - band) > slack) {
    failures.push(`gap between the board and the status bar is ${(status.top - below).toFixed(1)}px; expected ${band.toFixed(1)}px`);
  }
  const between = rightHanded ? board.left - pad.right : pad.left - board.right;
  if (Math.abs(between - midBand) > slack) {
    failures.push(`band between the board and the pad is ${between.toFixed(1)}px; it must be F (${midBand.toFixed(1)}px)`);
  }
  const app = layout.regions["#app"];
  const outerLeft = (rightHanded ? pad.left : board.left) - app.left;
  const outerRight = app.right - (rightHanded ? board.right : pad.right);
  if (Math.abs(outerLeft - band) > slack) failures.push("band left of the box's first column is not F");
  if (Math.abs(outerRight - band) > slack) failures.push("band right of the box's last column is not F");
  const first = rightHanded ? pad : board;
  const last = rightHanded ? board : pad;
  if (Math.abs(status.left - first.left) > slack || Math.abs(status.right - last.right) > slack) {
    failures.push("status bar is not flush with the first column's left and the last column's right");
  }
  // The board takes the room it has: either the height above the status bar or the width its column split leaves.
  // A board far short of both means the fit shrank it (a fit loop settling on the minimum).
  const heightRoom = layout.innerHeight - status.height;
  const heightFilled = board.height >= LANDSCAPE_FILL_MIN * heightRoom;
  const boxWidth = status.right - status.left;
  const widthFilled = board.width + pad.width >= LANDSCAPE_FILL_MIN * boxWidth && board.width * (1 + LANDSCAPE_PAD_RATIO) >= LANDSCAPE_FILL_MIN * boxWidth;
  if (!heightFilled && !widthFilled) {
    failures.push(`board is ${board.width.toFixed(0)}px: it fills neither the height nor the width it was given`);
  }
  return failures;
}

/**
 * The menubar's hamburger and gear are drawn icons of one size: a missing one, or a pair that differ, is a failure.
 * @param {{ menu: { width: number, height: number } | null, gear: { width: number, height: number } | null }} icons
 * @returns {string[]} human-readable failures
 */
function menubarIconFailures(icons) {
  const { menu, gear } = icons;
  if (!menu || !gear) return [`the menubar icons are not both drawn as SVG (menu ${!!menu}, gear ${!!gear})`];
  if (Math.abs(menu.width - gear.width) > EDGE_TOLERANCE_PX || Math.abs(menu.height - gear.height) > EDGE_TOLERANCE_PX) {
    return [`the menubar icons differ in size (menu ${menu.width}x${menu.height}, gear ${gear.width}x${gear.height})`];
  }
  return [];
}

/**
 * Report every way the shell fails to fit one viewport — empty means it fits.
 * @param {Awaited<ReturnType<typeof measure>>} layout measured layout
 * @param {number} scrollY document scroll offset after a downward scroll
 * @param {"cap" | "some" | "none" | undefined} bands portrait F bands the viewport is known to give
 * @returns {string[]} human-readable failures
 */
function fitFailures(layout, scrollY, bands) {
  const failures = [];
  const { innerWidth, innerHeight } = layout;
  if (layout.scrollHeight > innerHeight + EDGE_TOLERANCE_PX) {
    failures.push(`document scrolls vertically (scrollHeight ${layout.scrollHeight} > innerHeight ${innerHeight})`);
  }
  if (layout.scrollWidth > innerWidth + EDGE_TOLERANCE_PX) {
    failures.push(`document scrolls horizontally (scrollWidth ${layout.scrollWidth} > innerWidth ${innerWidth})`);
  }
  const portraitPhone = innerWidth < innerHeight && innerWidth < TABLET_MIN_SHORT_SIDE_PX;
  for (const selector of REGION_SELECTORS) {
    if (portraitPhone && selector === "#menu-bar") {
      // The menubar is the top of the game box, which is as wide as the board.
      const bar = layout.regions[selector];
      const board = layout.regions["#board"];
      if (bar && board && (Math.abs(bar.left - board.left) > EDGE_TOLERANCE_PX ||
        Math.abs(bar.right - board.right) > EDGE_TOLERANCE_PX)) {
        failures.push(`menubar is not as wide as the board (bar ${bar.left.toFixed(1)}..${bar.right.toFixed(1)}, board ${board.left.toFixed(1)}..${board.right.toFixed(1)})`);
      }
    }
    if (portraitPhone && selector !== "#menu-bar") {
      const inset = layout.regions[selector];
      if (inset && inset.left < COMPACT_GUTTER_PX - EDGE_TOLERANCE_PX) {
        failures.push(`${selector} touches the screen edge on a phone (left ${inset.left.toFixed(1)})`);
      }
      if (inset && innerWidth - inset.right < COMPACT_GUTTER_PX - EDGE_TOLERANCE_PX) {
        failures.push(`${selector} touches the screen edge on a phone (right gap ${(innerWidth - inset.right).toFixed(1)})`);
      }
    }
    const rect = layout.regions[selector];
    if (!rect) {
      failures.push(`${selector} is missing from the page`);
      continue;
    }
    if (rect.height <= 0 || rect.width <= 0) {
      failures.push(`${selector} has no rendered size (${rect.width}x${rect.height})`);
      continue;
    }
    if (rect.top < -EDGE_TOLERANCE_PX) failures.push(`${selector} starts above the viewport (top ${rect.top})`);
    if (rect.bottom > innerHeight + EDGE_TOLERANCE_PX) {
      failures.push(`${selector} runs past the viewport bottom (bottom ${rect.bottom} > ${innerHeight})`);
    }
    if (rect.left < -EDGE_TOLERANCE_PX) failures.push(`${selector} starts left of the viewport (left ${rect.left})`);
    if (rect.right > innerWidth + EDGE_TOLERANCE_PX) {
      failures.push(`${selector} runs past the viewport right (right ${rect.right} > ${innerWidth})`);
    }
  }
  if (layout.padOverflow > EDGE_TOLERANCE_PX) {
    failures.push(`the pad's keys hang ${layout.padOverflow.toFixed(1)}px below the pad's box: its last row is clipped`);
  }
  failures.push(...menubarIconFailures(layout.icons));
  if (scrollY !== 0) failures.push(`document scrolls on demand (scrollY ${scrollY} after scrollTo(0, 40))`);
  // Below the board the status bar owns the space: it is centred on it, and centred on the board's column.
  const board = layout.regions["#board"];
  if (board && innerWidth > innerHeight) {
    failures.push(...landscapeFailures(layout, board, activeHandedness));
  } else if (board) {
    for (const selector of BAR_SELECTORS) {
      const rect = layout.regions[selector];
      if (!rect) continue;
      const leftGap = rect.left - board.left;
      const rightGap = board.right - rect.right;
      if (Math.abs(leftGap) > EDGE_TOLERANCE_PX || Math.abs(rightGap) > EDGE_TOLERANCE_PX) {
        failures.push(`${selector} is not centred on the board (left gap ${leftGap}, right gap ${rightGap})`);
      }
    }
    failures.push(...portraitGapFailures(layout, board, bands));
  }
  return failures;
}

/**
 * Resize a live page instead of reloading it: a fit loop between observer and layout shows up here.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
async function resizeFailures(cdp, url) {
  const failures = [];
  const sizes = [[1100, 760], [900, 700], [1280, 800], [1600, 900]];
  drainPageErrors();
  await openShell(cdp, url, { width: 1280, height: 800, label: "desktop" });
  for (const [width, height] of sizes) {
    await cdp.send("Emulation.setDeviceMetricsOverride", { width, height, deviceScaleFactor: 1, mobile: false });
    await new Promise((resolve) => setTimeout(resolve, RESIZE_SETTLE_MS));
  }
  for (const error of drainPageErrors()) failures.push(`page error while resizing: ${error}`);
  return failures;
}

async function boardFloorFailures(cdp, url) {
  const failures = [];
  // Portrait windows: landscape has no width floor, the window height limits the board there.
  const sizes = [
    { width: 700, height: 760, label: "roomy" },
    { width: 520, height: 600, label: "cramped" },
    // The narrowest portrait window that is not a phone: a phone has no floor, the screen is its limit.
    { width: TABLET_MIN_SHORT_SIDE_PX, height: 520, label: "tiny" },
    { width: 1100, height: 1200, label: "wide again" },
  ];
  const widths = [];
  let floor = 0;
  for (const size of sizes) {
    await openShell(cdp, url, size);
    const board = await measureBoardFloor(cdp);
    floor = board.floor;
    widths.push({ label: size.label, width: board.width });
  }
  const [roomy, cramped, tiny, wide] = widths;
  if (!(floor > 0)) failures.push("the board declares no minimum size; it can shrink into nothing");
  if (tiny.width < floor - EDGE_TOLERANCE_PX) {
    failures.push(`board shrank to ${tiny.width.toFixed(0)}px, below its ${floor.toFixed(0)}px minimum`);
  }
  if (Math.abs(cramped.width - tiny.width) > EDGE_TOLERANCE_PX) {
    failures.push(`board keeps shrinking past its minimum (${cramped.width.toFixed(0)}px then ${tiny.width.toFixed(0)}px)`);
  }
  if (!(wide.width > tiny.width + EDGE_TOLERANCE_PX)) {
    failures.push(`board does not grow back with the window (${tiny.width.toFixed(0)}px stayed ${wide.width.toFixed(0)}px)`);
  }
  if (!(roomy.width >= floor - EDGE_TOLERANCE_PX)) {
    failures.push(`board drew ${roomy.width.toFixed(0)}px in a roomy window, below its minimum`);
  }
  return failures;
}

/** Smallest pad key text, in px: 1rem. */
const PAD_FONT_FLOOR_PX = 16;

/** Rounding slack when comparing the measured pad key text with its floor, in px. */
const PAD_FONT_TOLERANCE_PX = 0.5;

/** Height the status bar keeps for its two rule lines, on or off (the `+ 2px` in the page's CSS). */
const STATUS_RULE_RESERVE_PX = 2;

/** Smallest scale `title_fit.js` may give the menu titles. */
const MENU_TITLE_SCALE_FLOOR = 0.5;

/** Dialog wrappers opened by unhiding them: their content comes from a flow the gate does not drive. */
const UNHIDDEN_DIALOGS = ["prompt-dialog", "about-modal", "new-difficulty-modal", "generating-modal"];

/** The dialog box inside a wrapper, whichever of the four dialog classes it uses. */
const DIALOG_BOX_SELECTOR = ".prompt-dialog, .about-dialog, .settings-dialog, .generating-dialog";

/**
 * Open the shell at a viewport, open every menu dropdown and dialog (Help with the platform rows) and measure each box.
 * Layout-agnostic: the caller picks the viewport and judges the result.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} url shell page url
 * @param {{ width: number, height: number, label: string }} viewport window to measure at
 * @returns {Promise<any>} the measured boxes, title row, viewport and key text sizes
 */
async function measureOverlays(cdp, url, viewport) {
  drainPageErrors();
  await openShell(cdp, url, viewport);
  const expression = `(async () => {
    const out = { boxes: [], padFont: 0, viewport: { width: innerWidth, height: innerHeight } };
    const settle = () => new Promise((resolve) => setTimeout(resolve, 100));
    // Help gets the platform rows the way the shell appends them, so its panel is measured with them.
    const menuBar = await import(new URL("../menus/menu_bar.js", location.href).href);
    const platformRows = ${JSON.stringify(PLATFORM_ROWS)}.map((row) => ({ ...row, onClick() {} }));
    menuBar.appendPlatformRows(document.getElementById("menu-help-panel"), platformRows, document);
    const record = async (name, box) => {
      const r = box.getBoundingClientRect();
      const overflowY = getComputedStyle(box).overflowY;
      out.boxes.push({
        name, top: r.top, bottom: r.bottom, left: r.left, right: r.right,
        scrolls: box.scrollHeight > box.clientHeight + ${EDGE_TOLERANCE_PX}, overflowY,
      });
    };
    document.getElementById("menu-toggle").click();
    await settle();
    const triggers = [...document.querySelectorAll(".menu-trigger")];
    out.titles = {
      right: Math.max(...triggers.map((t) => t.getBoundingClientRect().right)),
      scale: parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--menu-title-scale")) || 1,
    };
    for (const trigger of triggers) {
      // The menubar opens a title on mousedown (drag-release), so the gate presses it the way a pointer does.
      trigger.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true, button: 0 }));
      await settle();
      const panel = document.getElementById(trigger.getAttribute("aria-controls"));
      if (panel && !panel.hidden) await record("menu " + trigger.textContent.trim(), panel);
      if (trigger.textContent.trim() === "File") {
        const item = document.getElementById("file-settings");
        out.settingsInFileMenu = !!item && !!panel && panel.contains(item) && item.getBoundingClientRect().height > 0;
      }
    }
    document.getElementById("settings-gear").click();
    await settle();
    const settings = document.getElementById("settings-modal");
    if (settings && !settings.hidden) {
      await record("settings", settings.querySelector(${JSON.stringify(DIALOG_BOX_SELECTOR)}));
      settings.hidden = true;
    }
    for (const id of ${JSON.stringify(UNHIDDEN_DIALOGS)}) {
      const wrapper = document.getElementById(id);
      wrapper.hidden = false;
      await settle();
      await record(id, wrapper.querySelector(${JSON.stringify(DIALOG_BOX_SELECTOR)}));
      wrapper.hidden = true;
    }
    const keyFonts = [...document.querySelectorAll("#play-pad .play-pad-btn")].map((k) => parseFloat(getComputedStyle(k).fontSize));
    out.padFont = keyFonts.length > 0 ? Math.min(...keyFonts) : 0;
    const cell = document.querySelector("#board .cell");
    out.cellFont = cell ? parseFloat(getComputedStyle(cell).fontSize) : 0;
    return out;
  })()`;
  return evaluate(cdp, expression);
}

/**
 * Every menu and dialog must open and lie inside the viewport, scrolling inside itself when taller than it.
 * @param {{ viewport: { width: number, height: number }, boxes: any[] }} result from measureOverlays
 * @returns {string[]} human-readable failures
 */
function overlayBoxFailures(result) {
  const failures = [];
  const { width, height } = result.viewport;
  const opened = new Set(result.boxes.map((box) => box.name));
  for (const expected of ["menu File", "menu Edit", "menu View", "menu Help", "settings", ...UNHIDDEN_DIALOGS]) {
    if (!opened.has(expected)) failures.push(`${expected} did not open at the gate size`);
  }
  for (const box of result.boxes) {
    const outside =
      box.top < -EDGE_TOLERANCE_PX || box.left < -EDGE_TOLERANCE_PX ||
      box.bottom > height + EDGE_TOLERANCE_PX || box.right > width + EDGE_TOLERANCE_PX;
    if (outside) {
      failures.push(`${box.name} is outside the ${width}x${height} viewport (left ${box.left.toFixed(0)}, right ${box.right.toFixed(0)}, top ${box.top.toFixed(0)}, bottom ${box.bottom.toFixed(0)})`);
    }
    if (box.scrolls && box.overflowY !== "auto" && box.overflowY !== "scroll") {
      failures.push(`${box.name} is taller than its box but does not scroll inside itself`);
    }
  }
  return failures;
}

/**
 * Portrait: menus and dialogs at the portrait floor must lie inside the viewport. The title-row, Settings-placement and
 * key-text checks are landscape's own and are not repeated here.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
async function portraitOverlayFailures(cdp, url) {
  const result = await measureOverlays(cdp, url, PORTRAIT_FLOOR);
  const { width, height } = result.viewport;
  if (width >= height) throw new Error(`portraitOverlayFailures ran at a landscape viewport (${width}x${height})`);
  const failures = overlayBoxFailures(result);
  for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
  return failures;
}

/**
 * LANDSCAPE ONLY: the menus, dialogs, title row and key text at the landscape floor. Do not call it at a portrait size;
 * portrait has portraitOverlayFailures.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {string} url shell page url
 * @returns {Promise<string[]>} human-readable failures
 */
async function landscapeOverlayFailures(cdp, url) {
  const result = await measureOverlays(cdp, url, LANDSCAPE_FLOOR);
  const failures = [];
  const { width, height } = result.viewport;
  // Guard against reuse at a portrait size: fail loudly instead of reporting a false overflow.
  if (width < height) throw new Error(`landscapeOverlayFailures ran at a portrait viewport (${width}x${height})`);
  if (!result.settingsInFileMenu) failures.push("Settings is not in the File menu (the gear is a shortcut, not a replacement)");
  if (result.titles.right > width + EDGE_TOLERANCE_PX) {
    failures.push(`menu titles end at ${result.titles.right.toFixed(0)}px, past the ${width}px viewport (title scale ${result.titles.scale})`);
  }
  // Right-handed the menubar is at the page's left edge, so the title row never runs past the right edge: nothing to fit.
  if (activeHandedness === "right" && result.titles.scale !== 1) {
    failures.push(`menu title scale is ${result.titles.scale} right-handed; the row has room, so it must be 1`);
  }
  if (result.titles.scale < MENU_TITLE_SCALE_FLOOR || result.titles.scale > 1) {
    failures.push(`menu title scale ${result.titles.scale} is outside ${MENU_TITLE_SCALE_FLOOR} to 1`);
  }
  failures.push(...overlayBoxFailures(result));
  if (result.padFont < PAD_FONT_FLOOR_PX - PAD_FONT_TOLERANCE_PX) {
    failures.push(`a pad key's text is ${result.padFont}px, below the ${PAD_FONT_FLOOR_PX}px floor`);
  }
  if (result.cellFont < result.padFont - PAD_FONT_TOLERANCE_PX) {
    failures.push(`board digits are ${result.cellFont.toFixed(1)}px, smaller than the ${result.padFont}px pad key text`);
  }
  for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
  return failures;
}

/**
 * Read what the page decided at the current viewport: the status bar's line count, the system-bars flag, the colours
 * of the plate F and the window, and the pad outline with the colour it should have.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @returns {Promise<{ lines: number, systemBarsHidden: string, appBg: string, bodyBg: string }>} the page's state
 */
async function readPageState(cdp) {
  return evaluate(
    cdp,
    `(() => {
      const status = document.getElementById("status-bar");
      const s = getComputedStyle(status);
      const padY = parseFloat(s.paddingTop) + parseFloat(s.paddingBottom);
      const lines = Math.round((status.getBoundingClientRect().height - ${STATUS_RULE_RESERVE_PX} - padY) / parseFloat(s.lineHeight));
      return {
        lines,
        systemBarsHidden: getComputedStyle(document.documentElement).getPropertyValue("--system-bars-hidden").trim(),
        appBg: getComputedStyle(document.getElementById("app")).backgroundColor,
        bodyBg: getComputedStyle(document.body).backgroundColor,
      };
    })()`,
  );
}

/** The viewport facts the page-state checks depend on. */
function viewportKind(layout) {
  const { innerWidth, innerHeight } = layout;
  return {
    size: `${innerWidth}x${innerHeight}`,
    innerHeight,
    landscape: innerWidth > innerHeight,
    phone: Math.min(innerWidth, innerHeight) < TABLET_MIN_SHORT_SIDE_PX,
  };
}

/** The status bar shows two lines in a portrait window with spare height for the second (bands not "none"), else one.
 *  The 590px viewport has room for the second line and only a sliver for the bands, so it leaves `bands` unset. */
function statusLineFailures(state, kind, bands) {
  const expected = !kind.landscape && bands !== "none" ? 2 : 1;
  if (state.lines === expected) return [];
  return [`status bar shows ${state.lines} line(s), expected ${expected} at ${kind.size}`];
}

/** Only a phone in landscape asks Android to hide its system bars. */
function systemBarsFailures(state, kind) {
  const expected = kind.phone && kind.landscape ? "1" : "0";
  if (state.systemBarsHidden === expected) return [];
  return [`--system-bars-hidden is ${state.systemBarsHidden}, expected ${expected} at ${kind.size}`];
}

/** A phone draws F as the window colour; a tablet draws it as a plate. */
function plateFailures(state, kind) {
  const plateIsWindow = state.appBg === state.bodyBg;
  if (plateIsWindow === kind.phone) return [];
  const drawn = plateIsWindow ? "the window color" : "a plate color";
  return [`F is ${drawn} on a ${kind.phone ? "phone" : "tablet"}; a phone draws F as the window`];
}

/**
 * Check what the page's one phone query and its status-line rule decide at the current viewport.
 * @param {Awaited<ReturnType<typeof connectCdp>>} cdp client
 * @param {Awaited<ReturnType<typeof measure>>} layout measured layout of the same viewport
 * @param {"cap" | "some" | "none" | undefined} bands the viewport's known F bands
 * @returns {Promise<string[]>} human-readable failures
 */
async function pageStateFailures(cdp, layout, bands) {
  const state = await readPageState(cdp);
  const kind = viewportKind(layout);
  return [
    ...statusLineFailures(state, kind, bands),
    ...systemBarsFailures(state, kind),
    ...plateFailures(state, kind),
  ];
}

const browserPath = resolveBrowser();
const { server, port } = await startServer();
const url = `http://127.0.0.1:${port}/`;
const { cdp, child, profile } = await launchBrowser(browserPath);

/** Page errors raised since the last drain: a broken page is as much a failure as a scrolling one. */
const pageErrors = [];
cdp.on((message) => {
  if (message.method === "Runtime.exceptionThrown") {
    const details = message.params?.exceptionDetails ?? {};
    const text = details.exception?.description ?? details.text ?? "uncaught page error";
    pageErrors.push(text.split("\n")[0].trim());
    return;
  }
  // The page handles window error events itself, so a swallowed error still has to fail the gate.
  if (message.method === "Runtime.consoleAPICalled" && message.params?.type === "error") {
    const said = (message.params.args ?? []).map((arg) => arg.value ?? arg.description ?? arg.type).join(" ");
    pageErrors.push(said.split("\n")[0].trim());
  }
});

/**
 * Take the page errors seen so far, deduplicated, and clear the buffer.
 * @returns {string[]} distinct error messages
 */
function drainPageErrors() {
  const seen = [...new Set(pageErrors)];
  pageErrors.length = 0;
  return seen;
}

/** Per-viewport outcome lines, printed together so one run shows every broken size. */
const report = [];
let failedViewports = 0;
/**
 * Run every check once with the host serving `handedness`.
 * @param {string} handedness the Config value this pass boots with
 * @param {Record<string, Record<string, string>>} portraitBoxes portrait layouts seen so far, by viewport label then handedness
 */
async function runPass(handedness, portraitBoxes) {
  activeHandedness = handedness;
  HOST_CONFIG.config.handedness = handedness;
  const tag = `[${handedness}-handed] `;
  /** @param {string} line */
  const note = (line) => report.push(line.startsWith("  - ") ? line : tag + line);
  for (const viewport of VIEWPORTS) {
    drainPageErrors();
    await openShell(cdp, url, viewport);
    const layout = await measure(cdp);
    const scrollY = await scrollDownAndRead(cdp);
    const failures = fitFailures(layout, scrollY, viewport.bands);
    failures.push(...await pageStateFailures(cdp, layout, viewport.bands));
    for (const error of drainPageErrors()) failures.push(`page error: ${error}`);
    const name = `${viewport.width}x${viewport.height} (${viewport.label})`;
    if (failures.length > 0) failedViewports += 1;
    note(`${name}: ${failures.length === 0 ? "fits" : "FAILS"}`);
    for (const failure of failures) note(`  - ${failure}`);
    if (layout.innerWidth < layout.innerHeight) {
      portraitBoxes[name] = { ...(portraitBoxes[name] ?? {}), [handedness]: JSON.stringify(layout.regions) };
    }
  }
  const later = [
    await resizeFailures(cdp, url),
    await boardFloorFailures(cdp, url),
    await landscapeOverlayFailures(cdp, url),
    await portraitOverlayFailures(cdp, url),
  ];
  for (const failure of later.flat()) {
    failedViewports += 1;
    note(`  - ${tag}${failure}`);
  }
}

try {
  /** @type {Record<string, Record<string, string>>} */
  const portraitBoxes = {};
  for (const handedness of HANDEDNESS_VALUES) await runPass(handedness, portraitBoxes);
  // Portrait ignores handedness: every region is where it was with the other value.
  for (const [name, byValue] of Object.entries(portraitBoxes)) {
    if (new Set(Object.values(byValue)).size > 1) {
      failedViewports += 1;
      report.push(`  - ${name}: portrait layout differs between right- and left-handed`);
    }
  }
} finally {
  cdp.close();
  child.kill("SIGKILL");
  server.close();
  // The browser's helper processes can outlive the killed main process and still write into the profile.
  rmSync(profile, { recursive: true, force: true, maxRetries: PROFILE_RM_RETRIES, retryDelay: PROFILE_RM_RETRY_MS });
}

console.log(report.join("\n"));
assert.equal(
  failedViewports,
  0,
  `the shell does not fit ${failedViewports} of ${VIEWPORTS.length} viewports (see the report above) with ${browserPath}`,
);

console.log("shell_fit.test.mjs OK");
