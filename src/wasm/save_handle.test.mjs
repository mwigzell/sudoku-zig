// save_handle.test.mjs — the ReadSource constructors build the tagged shapes core's wire parses.
import assert from "node:assert/strict";
import * as saveHandle from "./save_handle.js";

{
  const target = saveHandle.init("a.sud", false);
  assert.deepEqual(saveHandle.adopted(target), { kind: "adopted", target });
  assert.deepEqual(saveHandle.named("b.sud"), { kind: "named", name: "b.sud" });
  assert.deepEqual(saveHandle.unlabelled(), { kind: "unlabelled" });
}

{
  // An empty name names no file.
  assert.deepEqual(saveHandle.named(""), saveHandle.unlabelled());
}

console.log("save_handle.test.mjs OK");
