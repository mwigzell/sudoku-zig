// glue.js — wasm/JS boundary for structured JSON exports.
// Browser + node compatible: no fetch, no DOM. The page owns fetch and
// presentation; this module loads the artifact and marshals JSON through
// linear memory.

const SCRATCH = 4096;
const TARGET_SCRATCH = 65536;

// Read NUL-terminated JSON/error payloads emitted by wasm exports.
/**
 * @param {WebAssembly.Memory} memory
 * @param {number} ptr
 */
const readCString = (memory, ptr) => {
  const view = new Uint8Array(memory.buffer);
  let end = ptr;
  while (view[end] !== 0) end += 1;
  return new TextDecoder().decode(view.subarray(ptr, end));
};

// Write request payloads into wasm linear memory scratch space.
/**
 * @param {WebAssembly.Memory} memory
 * @param {number} ptr
 * @param {Uint8Array} bytes
 */
const writeBytes = (memory, ptr, bytes) => {
  const view = new Uint8Array(memory.buffer);
  while (memory.buffer.byteLength < ptr + bytes.length) memory.grow(1);
  view.set(bytes, ptr);
};

/** @type {import("../types").GenProgressFn | null} */
let genProgressListener = null;

// Core's `logger.Severity` names, in rank order.
/** @type {import("../types").LogLevel[]} */
export const LOG_LEVELS = ["debug", "info", "warn", "err", "fatal"];

function randomSeed32() {
  try {
    const c = globalThis.crypto;
    if (c?.getRandomValues) {
      const a = new Uint32Array(1);
      c.getRandomValues(a);
      return a[0] >>> 0;
    }
  } catch (err) {
    console.info(`expected: crypto unavailable, using a time-based seed (${/** @type {import("../types").ErrorLike} */ (err)?.message ?? String(err)})`);
  }
  const t = Date.now() >>> 0;
  const r = Math.floor(Math.random() * 0x100000000) >>> 0;
  return (t ^ r) >>> 0;
}

/**
 * @param {BufferSource} wasmBytes the compiled artifact
 * @param {{ now?: () => number, cancelRequested?: () => boolean }} [options] `now`: the stopwatch's clock in ms; tests inject a fixed one.
 *   `cancelRequested`: whether the player cancelled the running task; the Worker reads it from the host.
 */
export async function loadArtifact(wasmBytes, { now = () => Date.now(), cancelRequested = () => false } = {}) {
  /** @type {{ memory: WebAssembly.Memory } & Record<string, (...args: number[]) => number>} */
  let exports;
  /** @type {((level: import("../types").LogLevel, scope: string, text: string) => void) | null} */
  let logListener = null;
  /** @param {number} ptr @param {number} len */
  const decodeText = (ptr, len) => new TextDecoder().decode(new Uint8Array(exports.memory.buffer, ptr, len));
  const imports = {
    env: {
      /** @param {number} phase @param {number} textPtr @param {number} textLen */
      sudoku_gen_progress(phase, textPtr, textLen) {
        genProgressListener?.(phase, decodeText(textPtr, textLen));
      },
      // The stopwatch's clock: core reads time only through this import.
      sudoku_now_ms() {
        return now();
      },
      // Core's cancel poll reads the player's Cancel through this import.
      sudoku_cancel_requested() {
        return cancelRequested() ? 1 : 0;
      },
      /** @param {number} level @param {number} scopePtr @param {number} scopeLen @param {number} textPtr @param {number} textLen */
      sudoku_log(level, scopePtr, scopeLen, textPtr, textLen) {
        logListener?.(LOG_LEVELS[level] ?? LOG_LEVELS[LOG_LEVELS.length - 1], decodeText(scopePtr, scopeLen), decodeText(textPtr, textLen));
      },
    },
  };
  const { instance } = await WebAssembly.instantiate(wasmBytes, imports);
  // WebAssembly.Exports is untyped; the artifact exports numbers-in, number-out functions plus memory.
  exports = /** @type {typeof exports} */ (/** @type {unknown} */ (instance.exports));
  const memory = exports.memory;

  // Most wasm exports return an out-pointer to a JSON string response.
  /** @param {number} ptr */
  const readJson = (ptr) => JSON.parse(readCString(memory, ptr));
  // JSON payload in at SCRATCH, JSON out.
  /**
   * @param {(ptr: number, len: number) => number} fn
   * @param {unknown} payload
   */
  const callJsonPayload = (fn, payload) => {
    const bytes = new TextEncoder().encode(JSON.stringify(payload));
    writeBytes(memory, SCRATCH, bytes);
    return readJson(fn(SCRATCH, bytes.length));
  };

  return {
    /**
     * Worker and main-thread generators share one progress callback contract.
     * @param {import("../types").GenProgressFn | null} fn
     */
    setGenProgressListener(fn) {
      genProgressListener = fn ?? null;
    },

    /**
     * Where core's log lines go; core has already filtered them.
     * @param {((level: import("../types").LogLevel, scope: string, text: string) => void) | null} fn
     */
    setLogListener(fn) {
      logListener = fn ?? null;
    },

    /**
     * Whether core emits a line at `level` (its log level and the host's build mode decide).
     * @param {import("../types").LogLevel} level
     */
    logEnabled(level) {
      const rank = LOG_LEVELS.indexOf(level);
      return rank >= 0 && exports.logEnabled(rank) !== 0;
    },

    // Engine startup entry (same semantics as native new-game init), at the Config's difficulty.
    init() {
      return readJson(exports.init());
    },

    /**
     * Host-resolved startup config (native disk+CLI analogue), in `config.json`'s shape.
     * @param {import("../types").Config} config
     */
    bootstrapHostConfig(config) {
      return callJsonPayload(exports.bootstrapHostConfig, config);
    },

    /**
     * The serving host's build facts; About marks the version when the host is a Debug build.
     * @param {import("../types").HostBuildInfo} info
     */
    setHostBuildInfo({ debug_build }) {
      exports.setHostBuildInfo(debug_build ? 1 : 0);
    },

    /**
     * Run `generateForPlay` in this instance; returns `{ ok, line }` JSON for worker handoff.
     * @param {{ difficulty: string, logLevel: import("../types").LogLevel, seed?: number }} request choices by name
     */
    generatePuzzle({ difficulty, logLevel, seed }) {
      const entropy = typeof seed === "number" && Number.isInteger(seed) ? (seed >>> 0) : randomSeed32();
      return callJsonPayload(exports.generatePuzzle, { difficulty, log_level: logLevel, seed: entropy });
    },

    /** Ask in-flight `generatePuzzle` to stop at the next progress boundary. */
    requestGenAbort() {
      exports.requestGenAbort?.();
    },

    /**
     * Generic command bridge: JSON action in, JSON event out.
     * @param {import("../types").ExecAction} action
     */
    exec(action) {
      const json = JSON.stringify(action);
      writeBytes(memory, SCRATCH, new TextEncoder().encode(json));
      return readJson(exports.exec(SCRATCH, json.length));
    },

    getAbout() {
      return readJson(exports.getAbout());
    },

    /**
     * Register this page's front end ("web" or "android"); core picks its Help content from it.
     * @param {import("../types").FrontEndName} name
     */
    setFrontEnd(name) {
      const bytes = new TextEncoder().encode(name);
      writeBytes(memory, SCRATCH, bytes);
      exports.setFrontEnd(SCRATCH, bytes.length);
    },

    /**
     * @param {string | null} [focus] Help entry id of the control the player named; core lists its entry first
     * @returns {import("../types").HelpContents} core's Help sections and entry titles
     */
    getHelpContents(focus = null) {
      return callJsonPayload(exports.helpQuery, { query: "contents", focus });
    },

    /**
     * @param {string} id entry id from the contents
     * @returns {import("../types").HelpEntry} the entry's HTML rendered by core
     */
    getHelpEntry(id) {
      return callJsonPayload(exports.helpQuery, { query: "entry", id });
    },

    /** @returns {import("../types").GenText} */
    getGenText() {
      return readJson(exports.getGenText());
    },

    /** @returns {Record<string, string>} */
    getCoreText() {
      return readJson(exports.getCoreText());
    },

    /** @returns {import("../types").ConfigTable} */
    getConfigTable() {
      return readJson(exports.getConfigTable());
    },

    /** @returns {import("../types").CommandTable} each command's typed word, label, icon, aria name and Help link */
    getCommandTable() {
      return readJson(exports.getCommandTable());
    },

    /** @returns {import("../types").StepTable} the steps core's handler interface covers */
    getStepTable() {
      return readJson(exports.getStepTable());
    },

    getSnapshot() {
      return readJson(exports.getSnapshot());
    },

    /** The stopwatch alone, for the per-second tick: no board is built. */
    getStopwatch() {
      return readJson(exports.getStopwatch());
    },

    /** @returns {{ text: string } | null} the open dialog's text as core words it now; null when it has none that changes */
    getDialogText() {
      return readJson(exports.getDialogText());
    },

    /** @returns {import("../types").SaveHandle | null} core's current file, null when there is none */
    getCurrentTarget() {
      return readJson(exports.getCurrentTarget());
    },

    // SUD0 snapshot path: either JSON error (pointer unchanged) or raw bytes.
    toSaveFormat() {
      const ret = exports.toSaveFormat();
      const base = exports.outPtr();
      if (ret === base) return readJson(base);
      return { ok: true, bytes: new Uint8Array(memory.buffer, base, ret).slice() };
    },

    // One-line export path used by copy/export UI actions.
    toPuzzle() {
      const ret = exports.toPuzzle();
      const base = exports.outPtr();
      if (ret === base) return readJson(base);
      return { ok: true, bytes: new Uint8Array(memory.buffer, base, ret).slice() };
    },

    /**
     * Start a core flow; returns its first step.
     * @param {import("../types").FlowStart} start
     */
    flowStart(start) {
      return callJsonPayload(exports.flowStart, start);
    },

    /**
     * Run one player command end to end (same action JSON as `exec`); returns the first step.
     * @param {import("../types").ExecAction} action
     */
    commandStart(action) {
      return callJsonPayload(exports.commandStart, action);
    },

    /**
     * Report one step result to the running flow; returns the next step.
     * @param {Record<string, unknown>} input
     */
    flowNext(input) {
      return callJsonPayload(exports.flowNext, input);
    },

    /**
     * End the running flow because the web side could not carry it on; core logs `reason` and returns its error step.
     * @param {string | null | undefined} reason
     */
    flowFail(reason) {
      const bytes = new TextEncoder().encode(reason ?? "");
      writeBytes(memory, SCRATCH, bytes);
      return readJson(exports.flowFail(SCRATCH, bytes.length));
    },

    /**
     * Answer a reading step with what was read and the file it came from; returns the next step.
     * @param {Uint8Array} bytes the file's bytes
     * @param {import("../types").ReadSource} source the file the read came from: adopted, only named, or none
     * @returns {import("../types").FlowStep}
     */
    flowRead(bytes, source) {
      writeBytes(memory, SCRATCH, bytes);
      const sourceBytes = new TextEncoder().encode(JSON.stringify(source));
      writeBytes(memory, TARGET_SCRATCH, sourceBytes);
      return readJson(exports.flowRead(SCRATCH, bytes.length, TARGET_SCRATCH, sourceBytes.length));
    },
    get exports() {
      return exports;
    },
  };
}
