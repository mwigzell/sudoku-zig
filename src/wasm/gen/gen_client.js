// gen_client.js — start puzzle gen in a worker; testable via injected Worker mock.

import * as clientLog from "../client_log.js";

const WORKER_FAILED_REASON = "worker script fetch failed";

/** Module workers need a secure context (https or localhost). */
export function canUseGenWorker() {
  return typeof Worker !== "undefined" && globalThis.isSecureContext === true;
}

/**
 * Warm the worker module URL in HTTP cache before `new Worker()`.
 * @param {string} workerUrl
 * @param {{ fetchFn?: typeof fetch }} [options]
 * @returns {Promise<{ ok: true } | { ok: false, error: string }>}
 */
export async function prefetchWorkerScript(workerUrl, { fetchFn } = {}) {
  const fetchImpl = fetchFn ?? globalThis.fetch;
  if (!fetchImpl) return { ok: true };
  try {
    const res = await fetchImpl(workerUrl);
    if (!res.ok) return { ok: false, error: `${WORKER_FAILED_REASON}: HTTP ${res.status}` };
    await res.arrayBuffer();
    return { ok: true };
  } catch (err) {
    const message = /** @type {Error | undefined} */ (err)?.message;
    return { ok: false, error: `${WORKER_FAILED_REASON}: ${message ?? String(err)}` };
  }
}

const CANCEL_TERMINATE_MS = 500;

/**
 * Start one worker generate; `{ promise, cancel }` for abort (cooperative + terminate).
 * @param {{ workerUrl: string, wasmBytes: Uint8Array, difficulty: string | undefined, logLevel: string | undefined, onProgress?: import("../types").GenProgressFn, WorkerCtor?: typeof Worker, fetchFn?: typeof fetch }} options
 * @returns {{ promise: Promise<import("../types").GenerateResult>, cancel: () => void }}
 */
export function startGenInWorker({
  workerUrl,
  wasmBytes,
  difficulty,
  logLevel,
  onProgress,
  WorkerCtor,
  fetchFn,
}) {
  const WorkerImpl = WorkerCtor ?? globalThis.Worker;
  if (!WorkerImpl) {
    return {
      promise: Promise.resolve({ ok: false, error: "workers unavailable" }),
      cancel() {},
    };
  }

  let settled = false;
  let cancelling = false;
  /** @type {Worker | null} */
  let worker = null;
  /** @type {ReturnType<typeof setTimeout> | null} */
  let cancelTimer = null;
  let cancelImpl = () => {
    if (settled) return;
    cancelling = true;
  };

  /** @param {import("../types").GenerateResult} result */
  const finish = (result) => {
    if (settled) return;
    settled = true;
    if (cancelTimer != null) clearTimeout(cancelTimer);
    resolveOuter?.(result);
  };

  /** @type {((result: import("../types").GenerateResult) => void) | null} */
  let resolveOuter = null;
  /** @type {Promise<import("../types").GenerateResult>} */
  const promise = (async () => {
    if (!WorkerCtor) {
      const warm = await prefetchWorkerScript(workerUrl, { fetchFn });
      if (!warm.ok) return /** @type {import("../types").GenerateResult} */ (warm);
    }
    if (cancelling) return { ok: false, cancelled: true };

    return await new Promise((resolve) => {
      resolveOuter = resolve;

      const w = new WorkerImpl(workerUrl, { type: "module" });
      worker = w;

      cancelImpl = () => {
        if (settled) return;
        cancelling = true;
        worker?.postMessage({ type: "cancel" });
        cancelTimer = setTimeout(() => {
          if (!settled) {
            worker?.terminate();
            finish({ ok: false, cancelled: true });
          }
        }, CANCEL_TERMINATE_MS);
      };
      if (cancelling) {
        cancelImpl();
        return;
      }

      w.onmessage = (event) => {
        const msg = event.data;
        if (msg?.type === "log") {
          clientLog.coreLine(msg.level, msg.scope, msg.text);
          return;
        }
        if (msg?.type === "progress") {
          if (cancelling) return;
          onProgress?.(msg.phase, msg.text);
          return;
        }
        if (msg?.type === "cancelled") {
          w.terminate();
          finish({ ok: false, cancelled: true });
          return;
        }
        if (msg?.type === "done") {
          if (cancelling) return;
          w.terminate();
          finish({ ok: true, line: msg.line });
          return;
        }
        if (msg?.type === "error") {
          if (cancelling) return;
          w.terminate();
          finish({ ok: false, error: msg.error ?? "generate failed" });
        }
      };

      w.onerror = (ev) => {
        w.terminate();
        if (cancelling) finish({ ok: false, cancelled: true });
        else finish({ ok: false, error: ev?.message || "worker failed" });
      };

      w.postMessage({
        type: "run",
        wasmBytes,
        difficulty,
        logLevel,
      });
    });
  })();

  return { promise, cancel: () => cancelImpl() };
}
