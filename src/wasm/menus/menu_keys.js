// menu_keys.js — arrow-key navigation for the menu bar: titles across, items down, as a menubar does.

/** A menu's title button. */
const TRIGGER = ".menu-trigger";
/** The items of a menu panel the player can run. */
export const MENU_ITEM_SELECTOR =
  ".menu-panel button[role=menuitem], .menu-panel button[role=menuitemradio], .menu-panel button[role=menuitemcheckbox]";

/** What each navigation key does: step along the titles, step through the items, or jump to an end. */
const KEY_MOVES = /** @type {Record<string, { axis: "across" | "down" | "end", step: number }>} */ ({
  ArrowLeft: { axis: "across", step: -1 },
  ArrowRight: { axis: "across", step: 1 },
  ArrowUp: { axis: "down", step: -1 },
  ArrowDown: { axis: "down", step: 1 },
  Home: { axis: "end", step: -1 },
  End: { axis: "end", step: 1 },
});

/** A submenu's title row (Import, Export): a div, not a button, whose panel opens while focus is inside. */
const SUB_TRIGGER = ".menu-sub-trigger";
/** A submenu's fly-out panel. */
const SUB_PANEL = ".menu-subpanel";
/** What a menu panel lists at its own level: its buttons and its submenu title rows, not the submenus' items. */
const TOP_ITEMS = `.menu-panel > button, .menu-panel > .menu-sub > ${SUB_TRIGGER}`;
/** The items inside one submenu panel. */
const SUB_ITEMS = "button";

/**
 * The focusable items of a menu level: a menu's own, or one submenu's.
 * @param {HTMLElement} scope a menu, or a submenu panel
 * @param {string} selector TOP_ITEMS or SUB_ITEMS
 * @returns {HTMLElement[]}
 */
function enabledItems(scope, selector) {
  const items = /** @type {HTMLButtonElement[]} */ ([...scope.querySelectorAll(selector)]);
  return items.filter((item) => !item.disabled);
}

/** @param {number} index @param {number} step @param {number} count @returns {number} index stepped, wrapping */
function wrapped(index, step, count) {
  return (index + step + count) % count;
}

/**
 * Move focus inside one list of items for Up/Down (stepping, wrapping) or Home/End.
 * @param {HTMLElement[]} items
 * @param {HTMLElement} from
 * @param {{ axis: string, step: number }} move
 */
function walk(items, from, move) {
  const here = items.indexOf(from);
  const last = items.length - 1;
  const next = move.axis === "end" ? (move.step > 0 ? last : 0) : wrapped(here, move.step, items.length);
  items[next]?.focus();
}

/**
 * A key inside a submenu panel: Up/Down/Home/End walk its items, Left goes back to the submenu's title row.
 * @param {HTMLElement} sub the submenu panel the key came from
 * @param {HTMLElement} target
 * @param {{ axis: string, step: number }} move
 */
function subpanelKey(sub, target, move) {
  if (move.axis !== "across") return walk(enabledItems(sub, SUB_ITEMS), target, move);
  if (move.step < 0) /** @type {HTMLElement | null} */ (sub.parentElement?.querySelector(SUB_TRIGGER))?.focus();
}

/**
 * Handle one key inside the menu bar. On a title: Left/Right move to the neighbour (opening it when a menu is
 * already open), Up/Down open the menu on its last/first item, Home/End jump to the first/last title. On an
 * item: Up/Down/Home/End walk the items, Left/Right open the neighbouring menu, Escape returns to the title.
 * On a submenu title row, Right enters its panel; inside the panel Left comes back out.
 * @param {HTMLElement[]} menus the menus in bar order
 * @param {(menu: HTMLElement) => void} openMenu opens a menu's panel and closes the others
 * @param {KeyboardEvent} event
 */
export function handleMenuKey(menus, openMenu, event) {
  const target = /** @type {HTMLElement | null} */ (event.target);
  const menu = /** @type {HTMLElement | null} */ (target?.closest?.(".menu") ?? null);
  const at = menu ? menus.indexOf(menu) : -1;
  if (!target || !menu || at < 0) return;
  const onTrigger = target.closest(TRIGGER) !== null;
  if (event.key === "Escape") {
    if (!onTrigger) /** @type {HTMLElement | null} */ (menu.querySelector(TRIGGER))?.focus();
    return;
  }
  const move = KEY_MOVES[event.key];
  if (!move) return;
  event.preventDefault();

  const sub = /** @type {HTMLElement | null} */ (target.closest(SUB_PANEL));
  if (sub) return subpanelKey(sub, target, move);
  if (move.axis === "across" && target.matches(SUB_TRIGGER) && move.step > 0) {
    /** @type {HTMLElement | null} */ (target.parentElement?.querySelector(`${SUB_PANEL} button:not([disabled])`))?.focus();
    return;
  }

  /** @param {HTMLElement} next @param {"first" | "last"} where */
  const enter = (next, where) => {
    openMenu(next);
    const items = enabledItems(next, TOP_ITEMS);
    items[where === "first" ? 0 : items.length - 1]?.focus();
  };
  /** @param {number} index */
  const triggerAt = (index) => /** @type {HTMLElement | null} */ (menus[index].querySelector(TRIGGER));
  const neighbour = menus[wrapped(at, move.step, menus.length)];

  if (move.axis === "across") {
    if (!onTrigger || menu.dataset.open === "true") enter(neighbour, "first");
    else triggerAt(wrapped(at, move.step, menus.length))?.focus();
  } else if (onTrigger && move.axis === "down") {
    enter(menu, move.step > 0 ? "first" : "last");
  } else if (onTrigger) {
    triggerAt(move.step > 0 ? menus.length - 1 : 0)?.focus();
  } else {
    walk(enabledItems(menu, TOP_ITEMS), target, move);
  }
}

/**
 * Give the menu bar its arrow keys.
 * @param {Document} root
 * @param {HTMLElement[]} menus the menus in bar order
 * @param {(menu: HTMLElement) => void} openMenu
 */
export function wireMenuKeys(root, menus, openMenu) {
  root.addEventListener("keydown", (event) => handleMenuKey(menus, openMenu, /** @type {KeyboardEvent} */ (event)));
}
