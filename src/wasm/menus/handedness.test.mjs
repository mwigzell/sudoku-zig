// handedness.test.mjs — core's handedness value drives html[data-handedness].

import assert from "node:assert/strict";
import * as handedness from "./handedness.js";
import { asFake } from "../test_support.mjs";

{
  const html = { dataset: {} };
  const root = asFake({ documentElement: html });
  handedness.applyHandednessFromConfig({ handedness: "left" }, root);
  assert.equal(html.dataset.handedness, "left");
  handedness.applyHandednessFromConfig({ handedness: "right" }, root);
  assert.equal("handedness" in html.dataset, false);
  handedness.applyHandednessFromConfig({ handedness: "left" }, root);
  handedness.applyHandednessFromConfig(undefined, root);
  assert.equal("handedness" in html.dataset, false);
}

// A set_config through the real step runner flips the attribute; the page keeps no copy.
{
  const { webSteps } = await import("../flows/web_steps.js");
  const stepRunner = await import("../flows/step_runner.js");
  const { loadGame } = await import("../test_support.mjs");
  const game = await loadGame({});
  const html = { dataset: {} };
  const doc = asFake({ documentElement: html, getElementById: () => null });
  const handlers = { ...webSteps(game, asFake({}), { doc }), persistConfig: () => ({ ok: true }) };
  await stepRunner.runCommand(game, { action: "set_config", field: "handedness", value: "left" }, handlers);
  assert.equal(html.dataset.handedness, "left");
  await stepRunner.runCommand(game, { action: "set_config", field: "handedness", value: "right" }, handlers);
  assert.equal("handedness" in html.dataset, false);
}
