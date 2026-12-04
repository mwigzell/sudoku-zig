// help.js — Help menu: About dialog from wasm getAbout metadata.

/**
 * Fill and show the About modal from wasm About JSON.
 * @param {import("../types").AboutModal} modal
 * @param {import("../types").AboutInfo} info
 */
export function showAboutModal(modal, info) {
  const summaryTop =
    typeof info.name === "string" &&
    typeof info.version === "string" &&
    typeof info.commit === "string"
      ? `${info.name} ${info.version} (${info.commit})`
      : String(info.summary ?? "");
  const buildLine =
    typeof info.build_date === "string" && info.build_date.length > 0 ? `built ${info.build_date}` : "";
  modal.titleEl.textContent = info.name ?? null;
  modal.summaryEl.textContent = buildLine.length > 0 ? `${summaryTop}\n${buildLine}` : summaryTop;
  modal.copyrightEl.textContent = `${info.copyright} ${info.licence}`;
  modal.el.hidden = false;
}

/**
 * Wire Help → About to fetch metadata and open the modal.
 * @param {HTMLElement | null} aboutBtn
 * @param {import("../types").GameApi} game
 * @param {import("../types").AboutModal} modal
 */
export function wireHelpAbout(aboutBtn, game, modal) {
  if (!aboutBtn) return;
  aboutBtn.addEventListener("click", () => {
    const info = game.getAbout();
    showAboutModal(modal, info);
  });
}

/**
 * Bind dismiss control on the About modal.
 * @param {HTMLElement} el
 * @param {HTMLElement} dismissEl
 */
export function wireAboutModal(el, dismissEl) {
  const close = () => {
    el.hidden = true;
  };
  dismissEl.addEventListener("click", close);
  return { el, close };
}
