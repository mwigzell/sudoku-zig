// session.test.mjs — web session: startup shape, outcomes and the current-file label.

import assert from "node:assert/strict";
import * as sessionModule from "./session.js";
import { asFake, coreText } from "../test_support.mjs";

// Fake sessions and roots carry only the slice each function reads, so the module is loosened here.
const sessionMod = /** @type {any} */ (sessionModule);

{
  const ready = {
    snapshot: { cells: [], config: { auto_save: true }, legend: { new: true } },
    config_table: [],
  };
  const session = sessionMod.createWebSessionFromStartup(ready);
  assert.equal(session.snapshot, ready.snapshot);
  assert.equal(session.legend, ready.snapshot.legend);
  assert.equal(session.snapshot.config, ready.snapshot.config);
  assert.equal(session.configTable, ready.config_table);
}

{
  const session = {
    snapshot: { cells: [], config: { theme: "dark" } },
    legend: { save: false },
  };
  const nextSnapshot = { cells: [{ value: 2, given: false, conflict: false }] };
  const nextLegend = { save: true };
  nextSnapshot.config = session.snapshot.config;
  sessionMod.applySessionOutcome(session, { snapshot: nextSnapshot, legend: nextLegend });
  assert.equal(session.snapshot, nextSnapshot);
  assert.equal(session.legend, nextLegend);
  assert.equal(session.snapshot.config.theme, "dark");
}

{
  const status = { textContent: "old", className: "" };
  const labels = { [sessionMod.CURRENT_FILE_DESKTOP_ID]: { textContent: "" } };
  const root = {
    getElementById(id) {
      return labels[id] ?? null;
    },
  };
  const session = {
    snapshot: { cells: [] },
    legend: {},
  };
  const nextSnapshot = { cells: [{ value: 7, given: false, conflict: false }] };
  sessionMod.applySessionOutcomeStatus(session, status, { snapshot: nextSnapshot, msg: "updated" });
  sessionMod.showCurrentFileLabel(null, coreText.UNSAVED_FILE_LABEL, root);
  assert.equal(session.snapshot, nextSnapshot);
  assert.equal(status.textContent, "updated");
  assert.equal(labels[sessionMod.CURRENT_FILE_DESKTOP_ID].textContent, coreText.UNSAVED_FILE_LABEL);
}

{
  const nodes = {
    [sessionMod.CURRENT_FILE_DESKTOP_ID]: { textContent: "" },
  };
  const root = {
    getElementById(id) {
      return nodes[id] ?? null;
    },
  };
  sessionMod.showCurrentFileLabel("alpha.sud", coreText.UNSAVED_FILE_LABEL, root);
  assert.equal(nodes[sessionMod.CURRENT_FILE_DESKTOP_ID].textContent, "alpha.sud");
}

// The same name again is not written: the slot is a live region and a rewrite is announced.
{
  let writes = 0;
  let text = "";
  const node = {
    get textContent() {
      return text;
    },
    set textContent(value) {
      writes += 1;
      text = value;
    },
  };
  const root = { getElementById: () => node };
  sessionMod.showCurrentFileLabel("alpha.sud", coreText.UNSAVED_FILE_LABEL, asFake(root));
  sessionMod.showCurrentFileLabel("alpha.sud", coreText.UNSAVED_FILE_LABEL, asFake(root));
  assert.equal(writes, 1);
  sessionMod.showCurrentFileLabel("beta.sud", coreText.UNSAVED_FILE_LABEL, asFake(root));
  assert.equal(writes, 2, "a different name is written");
}
