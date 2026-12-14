// handedness.js — core's `handedness` Config value → `html[data-handedness]`, which the landscape CSS keys on.

const HANDEDNESS_LEFT = "left";

/**
 * Left-handed sets `html[data-handedness="left"]`; any other value removes it (no attribute = right-handed, core's default).
 * @param {import("../types").Config | null | undefined} config
 * @param {{ documentElement: { dataset: DOMStringMap } }} [root]
 */
export function applyHandednessFromConfig(config, root = document) {
  const dataset = root.documentElement.dataset;
  if (config?.handedness === HANDEDNESS_LEFT) dataset.handedness = HANDEDNESS_LEFT;
  else delete dataset.handedness;
}
