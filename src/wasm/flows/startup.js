// startup.js — web startup: host config into the engine, then core's startup flow (restore / new / idle).

import * as clientLog from "../client_log.js";
import * as hostApi from "../host_api.js";
import * as stepRunner from "./step_runner.js";

/** @typedef {import("../types").GameApi} GameApi */

/**
 * Throw unless `config` carries a value for every row of core's config table.
 * @param {import("../types").Config} config
 * @param {import("../types").ConfigTable} table
 */
export function assertWebBootConfig(config, table, label = "boot.config") {
  if (!config || typeof config !== "object") {
    throw new Error(`${label}: missing config object`);
  }
  for (const row of table.rows) {
    if (config[row.field] === undefined) {
      throw new Error(`${label}: missing ${row.field}`);
    }
  }
}

/**
 * Required keys from `/host-config.json` before engine bootstrap: the config object and the host's file facts.
 * @param {{ config?: unknown, default_save_filename?: string, startup_save_path?: string | null, startup_target?: import("../types").SaveTarget | null }} hostCfg
 * @param {string} [label]
 */
export function assertHostStartupConfig(hostCfg, label = "host-config") {
  if (!hostCfg?.config || typeof hostCfg.config !== "object") {
    throw new Error(`${label}: missing config object`);
  }
  if (hostCfg.default_save_filename === undefined) {
    throw new Error(`${label}: missing default_save_filename`);
  }
  if (hostCfg.startup_save_path === undefined) {
    throw new Error(`${label}: missing startup_save_path`);
  }
  if (hostCfg.startup_target === undefined) {
    throw new Error(`${label}: missing startup_target`);
  }
}

/**
 * Host config bootstrap + startup policy payload from /host-config.json.
 */
/**
 * @param {GameApi} game
 * @param {{ fetchFn?: typeof fetch }} [options]
 */
export async function initializeWebSession(game, { fetchFn } = {}) {
  // Phase 1: fetch host startup contract payload and validate required keys.
  const hostCfg = await hostApi.fetchHostStartupConfig(fetchFn);
  assertHostStartupConfig(hostCfg);
  // Phase 2: bootstrap engine config from host contract.
  const boot = game.bootstrapHostConfig(hostCfg.config);
  if (!boot.ok) return boot;
  game.setHostBuildInfo(await hostApi.fetchHostBuildInfo(fetchFn));
  clientLog.useCore(game);

  // Phase 3: return canonical boot/session shape for page entry wiring.
  return {
    ok: true,
    state: game.getState(),
    legend: game.getLegend(),
    config: game.getConfig(),
    config_table: game.getConfigTable(),
    msg: boot.msg ?? null,
    default_save_filename: hostCfg.default_save_filename,
    startup_save_path: hostCfg.startup_save_path ?? null,
    startup_target: hostCfg.startup_target ?? null,
  };
}

/**
 * Run the core startup flow on the host's current file (if any); `onShown` redraws the view.
 * @param {GameApi} game
 * @param {{ startup_save_path?: string | null, startup_target?: import("../types").SaveTarget | null }} boot
 * @param {import("../types").FlowHandlers} steps the platform's step handlers
 * @param {(step: import("../types").ShowGameStep) => void} [onShown]
 */
export function runStartupFlow(game, boot, steps, onShown) {
  /** @type {import("../types").FlowStart} */
  const start = boot.startup_save_path
    ? { flow: stepRunner.FLOW_STARTUP, path: boot.startup_save_path, target: boot.startup_target }
    : { flow: stepRunner.FLOW_STARTUP };
  return stepRunner.runFlow(game, start, steps, onShown);
}

/**
 * Tell the Android bridge which file the host remembers, so its next save goes there. Only a media store
 * target names such a file; any other target, or no bridge, leaves the bridge alone.
 * @param {import("../types").AndroidFileBridge | undefined} bridge
 * @param {import("../types").SaveTarget | null | undefined} target
 */
export function rememberStartupFile(bridge, target) {
  if (!bridge || target?.scheme !== "media_store") return;
  bridge.setCurrentFile(target.uri, target.locator);
}
