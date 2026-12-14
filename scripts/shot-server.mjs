// shot-server.mjs — static server for looking at the web page and shooting the reference images in docs/assets.
// Serves src/wasm on 127.0.0.1:8765 with a stand-in for the host's startup endpoints; see docs/agents/page-css.md.
// Usage: node scripts/shot-server.mjs [host-config.json]   (default: scripts/shot-hostcfg-right.json)

import { createServer } from "node:http";
import { readFileSync, existsSync, statSync } from "node:fs";
import { join, extname, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const SCRIPTS_DIR = dirname(fileURLToPath(import.meta.url));
const WASM_ROOT = join(SCRIPTS_DIR, "..", "src", "wasm");
const HOST_CONFIG_PATH = process.argv[2] ?? join(SCRIPTS_DIR, "shot-hostcfg-right.json");
const PORT = 8765;
const HOST = "127.0.0.1";
const NOT_FOUND = 404;
const OK = 200;
const NO_CONTENT = 204;
const JSON_TYPE = "application/json";

/** Content type by file extension; anything else is served as raw bytes. */
const TYPES = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".mjs": "text/javascript",
  ".wasm": "application/wasm",
  ".json": JSON_TYPE,
  ".png": "image/png",
  ".css": "text/css",
  ".svg": "image/svg+xml",
};

/**
 * The file a URL path names: under src/wasm, then under src/wasm/artifacts; null when neither has it.
 * @param {string} urlPath
 * @returns {string | null}
 */
function fileFor(urlPath) {
  const direct = join(WASM_ROOT, urlPath === "/" ? "artifacts/page.html" : urlPath);
  if (existsSync(direct) && !statSync(direct).isDirectory()) return direct;
  const inArtifacts = join(WASM_ROOT, "artifacts", urlPath);
  if (existsSync(inArtifacts) && !statSync(inArtifacts).isDirectory()) return inArtifacts;
  return null;
}

createServer((req, res) => {
  const urlPath = (req.url ?? "/").split("?")[0];
  if (urlPath === "/host-config.json") {
    res.writeHead(OK, { "content-type": JSON_TYPE });
    res.end(readFileSync(HOST_CONFIG_PATH));
    return;
  }
  if (urlPath === "/build-info.json") {
    res.writeHead(OK, { "content-type": JSON_TYPE });
    res.end('{"debug_build":false}');
    return;
  }
  if (urlPath === "/client-log") {
    res.writeHead(NO_CONTENT);
    res.end();
    return;
  }
  const file = fileFor(urlPath);
  if (!file) {
    res.writeHead(NOT_FOUND);
    res.end("not found");
    return;
  }
  res.writeHead(OK, { "content-type": TYPES[extname(file)] ?? "application/octet-stream" });
  res.end(readFileSync(file));
}).listen(PORT, HOST);
