// menu_keys.test.mjs — arrow keys walk the menu bar: titles across, items down, with wrapping and Escape back.

import assert from "node:assert/strict";
import * as menuKeys from "./menu_keys.js";

/** Two menus of three items each; the middle item of the first is disabled. Focus is recorded in `state`. */
function makeBar() {
  const state = { focused: /** @type {any} */ (null), opened: /** @type {any[]} */ ([]), prevented: 0 };
  const focusable = (/** @type {string} */ name, /** @type {any} */ extra = {}) => ({
    name,
    disabled: false,
    matches: () => false,
    focus() {
      state.focused = this;
    },
    closest: (/** @type {string} */ sel) => (sel === ".menu-trigger" && name.endsWith("-title") ? this : null),
    ...extra,
  });
  const menu = (/** @type {string} */ id, /** @type {boolean[]} */ disabled) => {
    const trigger = focusable(`${id}-title`);
    const items = disabled.map((off, i) => focusable(`${id}-${i}`, { disabled: off }));
    const el = {
      id,
      dataset: { open: "false" },
      querySelector: () => trigger,
      querySelectorAll: () => items,
    };
    for (const part of [trigger, ...items]) {
      const original = part.closest;
      part.closest = (/** @type {string} */ sel) => (sel === ".menu" ? el : original.call(part, sel));
    }
    return { el, trigger, items };
  };
  const file = menu("file", [false, true, false]);
  const edit = menu("edit", [false, false, false]);
  const menus = [file, edit];
  const openMenu = (/** @type {any} */ m) => {
    state.opened.push(m.id);
    for (const each of menus) each.el.dataset.open = each.el === m ? "true" : "false";
  };
  const press = (/** @type {string} */ key, /** @type {any} */ target) =>
    menuKeys.handleMenuKey(
      /** @type {any} */ (menus.map((m) => m.el)),
      openMenu,
      /** @type {any} */ ({ key, target, preventDefault: () => state.prevented++ }),
    );
  return { file, edit, state, press };
}

{
  const { file, edit, state, press } = makeBar();
  press("ArrowRight", file.trigger);
  assert.equal(state.focused, edit.trigger, "Right on a closed title moves to the next title");
  assert.deepEqual(state.opened, [], "and does not open it");
  press("ArrowRight", edit.trigger);
  assert.equal(state.focused, file.trigger, "titles wrap");
  press("ArrowLeft", file.trigger);
  assert.equal(state.focused, edit.trigger);
  press("Home", edit.trigger);
  assert.equal(state.focused, file.trigger);
  press("End", file.trigger);
  assert.equal(state.focused, edit.trigger);
}

{
  const { file, state, press } = makeBar();
  press("ArrowDown", file.trigger);
  assert.deepEqual(state.opened, ["file"]);
  assert.equal(state.focused, file.items[0], "Down on a title opens it on the first item");
  press("ArrowDown", file.items[0]);
  assert.equal(state.focused, file.items[2], "Down skips a disabled item");
  press("ArrowDown", file.items[2]);
  assert.equal(state.focused, file.items[0], "items wrap");
  press("ArrowUp", file.items[0]);
  assert.equal(state.focused, file.items[2]);
  press("Home", file.items[2]);
  assert.equal(state.focused, file.items[0]);
  press("End", file.items[0]);
  assert.equal(state.focused, file.items[2]);
}

{
  const { file, edit, state, press } = makeBar();
  press("ArrowUp", file.trigger);
  assert.equal(state.focused, file.items[2], "Up on a title opens it on the last item");
  press("ArrowRight", file.items[2]);
  assert.equal(state.opened.at(-1), "edit", "Right on an item opens the next menu");
  assert.equal(state.focused, edit.items[0]);
  press("ArrowRight", edit.trigger);
  assert.equal(state.focused, file.items[0], "Right on a title of an open menu opens its neighbour");
  press("Escape", file.items[0]);
  assert.equal(state.focused, file.trigger, "Escape on an item returns to its title");
}

{
  const { file, state, press } = makeBar();
  press("a", file.trigger);
  press("ArrowDown", { closest: () => null });
  assert.equal(state.prevented, 0, "other keys and targets outside the menus are left alone");
}

{
  // A submenu (Import): its title row is a stop at menu level; Right enters its panel, Left leaves it.
  const state = { focused: /** @type {any} */ (null) };
  const part = (/** @type {any} */ extra) => ({ disabled: false, matches: () => false, focus() { state.focused = this; }, ...extra });
  const menuEl = { dataset: { open: "true" }, querySelector: () => title };
  const title = part({ closest: (/** @type {string} */ s) => (s === ".menu-trigger" ? title : s === ".menu" ? menuEl : null) });
  const before = part({});
  const after = part({});
  const subTrigger = part({ matches: (/** @type {string} */ s) => s === ".menu-sub-trigger" });
  const first = part({});
  const second = part({});
  const subpanel = { querySelectorAll: () => [first, second], parentElement: { querySelector: () => subTrigger } };
  const wrapper = { querySelector: (/** @type {string} */ s) => (s.includes(".menu-subpanel") ? first : subTrigger) };
  subTrigger.parentElement = wrapper;
  for (const item of [before, after, subTrigger]) {
    item.closest = (/** @type {string} */ s) => (s === ".menu" ? menuEl : null);
  }
  for (const item of [first, second]) {
    item.closest = (/** @type {string} */ s) => (s === ".menu" ? menuEl : s === ".menu-subpanel" ? subpanel : null);
  }
  menuEl.querySelectorAll = () => [before, subTrigger, after];
  const press = (/** @type {string} */ key, /** @type {any} */ target) =>
    menuKeys.handleMenuKey(/** @type {any} */ ([menuEl]), () => {}, /** @type {any} */ ({ key, target, preventDefault() {} }));

  press("ArrowDown", before);
  assert.equal(state.focused, subTrigger, "Down reaches the submenu's title row");
  press("ArrowDown", subTrigger);
  assert.equal(state.focused, after, "and goes on to the item after the submenu");
  press("ArrowUp", after);
  press("ArrowRight", subTrigger);
  assert.equal(state.focused, first, "Right on the title row enters the submenu");
  press("ArrowDown", first);
  assert.equal(state.focused, second);
  press("ArrowDown", second);
  assert.equal(state.focused, first, "the submenu's items wrap among themselves");
  press("ArrowLeft", first);
  assert.equal(state.focused, subTrigger, "Left leaves the submenu");
}

console.log("menu_keys.test.mjs OK");
