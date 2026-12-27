// hint_flow.test.mjs — web seam: new game → select C1, Hint → select C2, Hint (real wasm; Hint targets core's selection).

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";
import * as glue from "../artifacts/glue.js";
import * as menu from "./menu.js";
import * as boardMod from "../board.js";
import * as webSteps from "../flows/web_steps.js";
import { asFake, coreText, fillText, startNewGame } from "../test_support.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const wasmBytes = readFileSync(join(here, "../artifacts/artifact.wasm"));

function makeMockCell(row, col) {
  return {
    dataset: { row: String(row), col: String(col) },
    attrs: {},
    textContent: "",
    setAttribute(name, value) {
      this.attrs[name] = value;
    },
    appendChild() {},
    // Assigning className rewrites the class set, as the DOM does.
    set className(value) {
      this.classList._set = new Set(value.split(" ").filter(Boolean));
    },
    classList: {
      _set: new Set(),
      add(...names) {
        names.forEach((n) => this._set.add(n));
      },
      remove(...names) {
        names.forEach((n) => this._set.delete(n));
      },
      contains(name) {
        return this._set.has(name);
      },
    },
  };
}

function makeFakeBoard() {
  const cells = [];
  for (let row = 0; row < 9; row += 1) {
    for (let col = 0; col < 9; col += 1) {
      cells.push(makeMockCell(row, col));
    }
  }
  const play = {
    children: cells,
    tabIndex: undefined,
    _listeners: {},
    _docListeners: {},
    classList: {
      _set: new Set(["board-play"]),
      contains(name) {
        return this._set.has(name);
      },
    },
    addEventListener(type, fn) {
      this._listeners[type] = fn;
    },
    contains(node) {
      return this.children.includes(node);
    },
    querySelector(sel) {
      if (sel !== ".selected[data-row][data-col]") return null;
      return cells.find((c) => c.classList.contains("selected")) ?? null;
    },
    replaceChildren(...nodes) {
      this.children.length = 0;
      this.children.push(...nodes);
    },
    ownerDocument: null,
  };
  play.ownerDocument = {
    addEventListener(type, fn) {
      play._docListeners[type] = fn;
    },
  };
  return {
    classList: {
      _set: new Set(["board-frame"]),
      contains(name) {
        return this._set.has(name);
      },
    },
    querySelector(sel) {
      return sel === ".board-play" ? play : null;
    },
    get tabIndex() {
      return play.tabIndex;
    },
    set tabIndex(value) {
      play.tabIndex = value;
    },
    play,
  };
}

function makeFakeRenderElement() {
  return (tag) => {
    const el = {
      tag,
      className: "",
      textContent: "",
      dataset: {},
      attrs: {},
      appendChild() {},
      setAttribute(name, value) {
        el.attrs[name] = value;
      },
      classList: {
        _set: new Set(),
        add(...names) {
          names.forEach((n) => this._set.add(n));
          el.className = [...this._set].join(" ");
        },
        remove(...names) {
          names.forEach((n) => this._set.delete(n));
          el.className = [...this._set].join(" ");
        },
        contains(name) {
          return this._set.has(name);
        },
      },
    };
    return el;
  };
}

/** @returns {HTMLElement} */
function makeMockBoard() {
  return asFake(makeFakeBoard());
}

/** @returns {(tag: string) => HTMLElement} */
function makeRenderElement() {
  return asFake(makeFakeRenderElement());
}

async function runHint(game, board, selection, session, status) {
  const outcome = menu.handleEditAction(
    "hint",
    game,
    board,
    selection,
    asFake(session),
    makeRenderElement(),
    { steps: webSteps.webSteps(game, asFake(session), { statusEl: asFake(status) }) },
  );
  assert.equal(outcome.handled, true);
  await outcome.done;
}

{
  /** @type {any} Core wasm game; init takes options the glue typedef omits. */
  const game = await glue.loadArtifact(wasmBytes);
  assert.equal(game.init({ difficulty: 1, logLevel: 1 }).ok, true);
  startNewGame(game);

  const board = makeMockBoard();
  boardMod.renderBoard(board, game.getSnapshot(), makeRenderElement());
  const session = {
    snapshot: game.getSnapshot(),
    legend: game.getLegend(),
  };
  const status = { textContent: coreText.NEW_GAME_STARTED_MSG, className: "" };
  const steps = webSteps.webSteps(game, asFake(session), { statusEl: asFake(status) });
  const selection = boardMod.wireSelection(board, { game, session: asFake(session), steps, createElement: makeRenderElement() });

  await selection.navigateTo(0, 2);
  assert.deepEqual(selection.getSelection(), { row: 0, col: 2 });
  await runHint(game, board, selection, session, status);
  assert.equal(status.textContent, fillText(coreText.HINT_SOLVE_FMT, "C1", 4));
  const msgC1 = status.textContent;

  await selection.navigateTo(1, 2);
  assert.deepEqual(selection.getSelection(), { row: 1, col: 2 });
  await runHint(game, board, selection, session, status);
  assert.equal(status.textContent, fillText(coreText.HINT_SOLVE_FMT, "C2", 2));
  assert.notEqual(status.textContent, msgC1);

  await selection.navigateTo(0, 5);
  await runHint(game, board, selection, session, status);
  assert.equal(status.textContent, fillText(coreText.HINT_HIDDEN_COL_FMT, "F1", 8, 8, "F"));
}

{
  /** @type {any} Core wasm game; init takes options the glue typedef omits. */
  const game = await glue.loadArtifact(wasmBytes);
  assert.equal(game.init({ difficulty: 1, logLevel: 1 }).ok, true);

  const board = makeMockBoard();
  boardMod.renderBoard(board, game.getSnapshot(), makeRenderElement());
  const session = {
    snapshot: game.getSnapshot(),
    legend: game.getLegend(),
  };
  const modal = { el: { hidden: true }, msgEl: { textContent: "" } };
  const status = { textContent: "", className: "" };
  const steps = webSteps.webSteps(game, asFake(session), { statusEl: asFake(status) });
  const selection = boardMod.wireSelection(board, { game, session: asFake(session), steps, createElement: makeRenderElement() });

  const deadFill = game.exec({ action: "fill", row: 1, col: 1, digit: 8 });
  assert.equal(deadFill.ok, true);
  session.snapshot = deadFill.snapshot;

  await runHint(game, board, selection, session, status);
  assert.match(status.textContent, /no solution/i);
  assert.equal(modal.el.hidden, true);
}

console.log("hint_flow.test.mjs OK");
