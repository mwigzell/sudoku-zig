// page_variables.test.mjs — one CSS variable per element: each element in the layout-shades tables paints only with
// its own variable, and the variable is defined in the page's :root. See docs/layout-shades.md ("CSS variables").

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import assert from "node:assert/strict";

const here = dirname(fileURLToPath(import.meta.url));
const pageCss = readFileSync(join(here, "page.html"), "utf8");

/** Properties that paint: the colour of a fill, a line or text. */
const PAINT_PROPERTY = /^(background|background-color|color|border|border-color|border-top|border-bottom|border-left|border-right|outline)$/;

/**
 * One element's painted colours: the variable each paint property must use, from the layout-shades tables.
 * @type {Array<{ element: string, selector: string, paints: Record<string, string> }>}
 */
const ELEMENTS = [
  { element: "M background and rule", selector: "#menu-bar", paints: { background: "--menu-bg", "border-bottom": "--menubar-rule" } },
  {
    element: "D outline, background and text",
    selector: "#status-bar",
    paints: { border: "--status-outline", background: "--status-bg", color: "--status-fg" },
  },
  { element: "P outline", selector: "#play-pad", paints: { background: "--pad-bg", border: "--pad-outline" } },
  {
    element: "E key",
    selector: ".play-pad-btn",
    paints: { border: "--key-border", background: "--key-bg", color: "--key-fg" },
  },
];

/** The six variables the tables mark "to add"; each must be defined in :root. */
const REQUIRED_VARIABLES = ["--menu-bg", "--key-bg", "--menubar-rule", "--pad-outline", "--status-outline", "--key-border", "--key-fg"];

/**
 * Every declaration of every rule whose selector is exactly `selector`, wherever it sits in the sheet.
 * @param {string} selector selector text, for example `#menu-bar`
 * @returns {Array<[string, string]>} property and value pairs
 */
function declarationsOf(selector) {
  const declarations = [];
  const blocks = pageCss.matchAll(/([^{}]+)\{([^{}]*)\}/g);
  for (const [, head, body] of blocks) {
    // A head can carry the comments and markup before it; keep the selector text after the last comment or tag.
    const selectorText = head.replace(/\/\*[\s\S]*?\*\//g, "").split(/[>;]/).pop() ?? "";
    const selectors = selectorText.split(",").map((part) => part.trim());
    if (!selectors.includes(selector)) continue;
    for (const line of body.replace(/\/\*[\s\S]*?\*\//g, "").split(";")) {
      const colon = line.indexOf(":");
      if (colon > 0) declarations.push([line.slice(0, colon).trim(), line.slice(colon + 1).trim()]);
    }
  }
  return declarations;
}

test("the six shade variables are defined in :root", () => {
  const root = declarationsOf(":root").map(([property]) => property);
  for (const variable of REQUIRED_VARIABLES) {
    assert.ok(root.includes(variable), `${variable} is not defined in :root`);
  }
});

for (const { element, selector, paints } of ELEMENTS) {
  test(`${element} (${selector}) paints with its own variables`, () => {
    const declarations = declarationsOf(selector);
    for (const [property, variable] of Object.entries(paints)) {
      const own = declarations.filter(([name]) => name === property);
      assert.ok(own.length > 0, `${selector} has no ${property} rule`);
      for (const [, value] of own) {
        assert.ok(value.includes(`var(${variable})`), `${selector} ${property} is "${value}", expected var(${variable})`);
      }
    }
    for (const [property, value] of declarations) {
      if (!PAINT_PROPERTY.test(property) || property in paints) continue;
      const borrowed = [...value.matchAll(/var\((--[a-z-]+)\)/g)].map((match) => match[1]);
      const foreign = borrowed.filter((name) => Object.values(paints).includes(name) === false);
      assert.deepEqual(foreign, [], `${selector} ${property} paints with ${foreign.join(", ")}; use the element's own variable`);
    }
  });
}
