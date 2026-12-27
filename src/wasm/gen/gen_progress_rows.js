// gen_progress_rows.js — progressive generating modal rows: the wire phase picks slot I–V, core supplies the text.

/** Row slots I–V are live: V shows the rating of the puzzle a try carved. */
export const GEN_PROGRESS_ROW_COUNT = 5;
export const GEN_PROGRESS_DOM_ROW_COUNT = 5;
/** The row (0-based) that holds the latest try's rating. */
export const GEN_RATING_ROW = 4;
export const GEN_PROGRESS_ROW_CLASS = "gen-progress-row";
export const GEN_PROGRESS_ATTEMPT_HINT_CLASS = "gen-progress-attempt-hint";
/** Which carving method is running; the dialog shows core's text for it. */
export const GEN_METHOD_FAST = "fast_strip";
export const GEN_METHOD_DIG_HOLE = "dig_hole";

/** @typedef {import("../types").GenProgressRowState} GenProgressRowState */
/** @typedef {import("../types").GenMethod} GenMethod */
/** @typedef {import("../types").CreateElement} CreateElement */

/**
 * Empty row slots before the first progress event.
 * @returns {GenProgressRowState}
 */
export function createGenProgressRowState() {
  return { rows: ["", "", "", "", ""], method: "" };
}

/**
 * @param {number} phase
 * @param {GenMethod} priorMethod
 * @returns {GenMethod}
 */
function methodForPhase(phase, priorMethod) {
  switch (phase) {
    case 0:
      return "";
    case 1:
      return GEN_METHOD_DIG_HOLE;
    case 2:
      return priorMethod === GEN_METHOD_DIG_HOLE ? priorMethod : GEN_METHOD_FAST;
    default:
      return priorMethod;
  }
}

/** @param {number} phase */
function rowIndexForPhase(phase) {
  switch (phase) {
    case 0:
      return 0;
    case 1:
    case 2:
      return 1;
    case 3:
    case 4:
      return 2;
    case 5:
    case 6:
      return 3;
    case 7:
      return GEN_RATING_ROW;
    default:
      return 0;
  }
}

/**
 * Apply one `(phase, text)` event; update the active row and clear deeper slots.
 * @param {GenProgressRowState} state
 * @param {number} phase
 * @param {string} text
 * @returns {GenProgressRowState}
 */
export function applyGenProgressRowEvent(state, phase, text) {
  const rows = state.rows.slice();
  const depth = rowIndexForPhase(phase);
  rows[depth] = text;
  // The rating row is not cleared by a shallower event: a rejected try is followed at once by the
  // next attempt, and the rating would be gone before the player could read it.
  for (let i = depth + 1; i < GEN_RATING_ROW; i += 1) {
    rows[i] = "";
  }
  const method = methodForPhase(phase, state.method ?? "");
  return { rows, method };
}

/** @type {CreateElement} */
function defaultCreateElement(tag) {
  return document.createElement(tag);
}

/**
 * @param {HTMLElement} containerEl
 * @param {CreateElement} createElement
 * @param {Element | undefined} firstRowEl
 * @param {Element | undefined} secondRowEl
 * @returns {HTMLElement}
 */
function ensureAttemptHintEl(containerEl, createElement, firstRowEl, secondRowEl) {
  const sel = `.${GEN_PROGRESS_ATTEMPT_HINT_CLASS}`;
  /** @type {HTMLElement | null} */
  let hintEl =
    typeof containerEl.querySelector === "function" ? containerEl.querySelector(sel) : null;
  if (hintEl) return hintEl;
  hintEl = createElement("div");
  hintEl.classList.add(GEN_PROGRESS_ATTEMPT_HINT_CLASS);
  hintEl.hidden = true;
  const anchor = secondRowEl ?? firstRowEl?.nextSibling ?? null;
  if (typeof containerEl.insertBefore === "function" && anchor) {
    containerEl.insertBefore(hintEl, anchor);
  } else {
    containerEl.appendChild(hintEl);
  }
  return hintEl;
}

/**
 * Create five row slot elements under the generating modal progress container.
 * @param {HTMLElement} containerEl
 * @param {CreateElement} [createElement]
 * @returns {HTMLElement[]}
 */
export function ensureProgressRowSlots(containerEl, createElement = defaultCreateElement) {
  /** @type {NodeListOf<HTMLElement> | HTMLElement[]} */
  const existing =
    typeof containerEl.querySelectorAll === "function"
      ? containerEl.querySelectorAll(`.${GEN_PROGRESS_ROW_CLASS}`)
      : [];
  if (existing.length === GEN_PROGRESS_DOM_ROW_COUNT) {
    ensureAttemptHintEl(containerEl, createElement, existing[0], existing[1]);
    return [...existing];
  }
  containerEl.replaceChildren?.();
  /** @type {HTMLElement[]} */
  const slots = [];
  for (let i = 0; i < GEN_PROGRESS_DOM_ROW_COUNT; i += 1) {
    const row = createElement("div");
    row.classList.add(GEN_PROGRESS_ROW_CLASS);
    row.hidden = true;
    containerEl.appendChild(row);
    slots.push(row);
  }
  ensureAttemptHintEl(containerEl, createElement, slots[0], slots[1]);
  return slots;
}

/**
 * Paint row model state; hide slot elements with no text.
 * @param {HTMLElement} containerEl
 * @param {GenProgressRowState} state
 * @param {CreateElement} createElement
 * @param {import("../types").GenText} genText core's text for the method label
 */
export function renderGenProgressRows(containerEl, state, createElement, genText) {
  const slots = ensureProgressRowSlots(containerEl, createElement);
  const hintEl = ensureAttemptHintEl(containerEl, createElement, slots[0], slots[1]);
  for (let i = 0; i < GEN_PROGRESS_DOM_ROW_COUNT; i += 1) {
    const text = state.rows[i] ?? "";
    slots[i].textContent = text;
    slots[i].hidden = text.length === 0;
  }
  const hint = state.method ? genText[state.method] : "";
  hintEl.textContent = hint;
  hintEl.hidden = hint.length === 0;
  holdTallestHeight(containerEl);
}

/** Grow the block to its tallest height so far, never shrinking: on narrow screens wrapped rows outgrow the CSS floor. */
/** @param {HTMLElement} containerEl */
function holdTallestHeight(containerEl) {
  const height = containerEl.offsetHeight;
  if (!containerEl.style || typeof height !== "number") return;
  const held = Number.parseFloat(containerEl.style.minHeight) || 0;
  if (height > held) containerEl.style.minHeight = `${height}px`;
}

/**
 * Show or hide the progress block (`#generating-progress-rows`); hiding releases its held height.
 * @param {HTMLElement} containerEl
 * @param {boolean} visible
 */
export function setProgressRowsVisible(containerEl, visible) {
  if (containerEl?.style) {
    containerEl.style.display = visible ? "block" : "none";
    if (!visible) containerEl.style.minHeight = "";
  }
}

/**
 * Feed `(phase, text)` wire events into a modal wired with `renderProgressRows`.
 * @param {{ renderProgressRows: (state: GenProgressRowState) => void }} modal
 */
export function createGenProgressModalSink(modal) {
  let state = createGenProgressRowState();
  return {
    /**
     * @param {number} phase
     * @param {string} text
     */
    push(phase, text) {
      state = applyGenProgressRowEvent(state, phase, text);
      modal.renderProgressRows(state);
    },
  };
}
