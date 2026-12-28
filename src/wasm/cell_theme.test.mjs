// cell_theme.test.mjs — given/player/conflict cell styling contract in page.html.
//
// Given vs player is carried by foreground color only; conflict is carried by
// background only. The two signals stay orthogonal so a given cell and a player
// cell keep their distinct digit colors even under a conflict tint.

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const html = readFileSync(new URL("./artifacts/page.html", import.meta.url), "utf8");

/** The `:root` (dark) or `[data-theme="light"]` variable block. */
function themeBlock(selector) {
  const block = html.match(new RegExp(`\\n\\s*${selector} \\{([\\s\\S]*?)\\n\\s*\\}`))?.[1];
  assert.ok(block, `page.html has the ${selector} block`);
  return block;
}

/** A `--name: value;` declaration inside a block. */
function varValue(block, name) {
  const decl = block.match(new RegExp(`--${name}:\\s*([^;]+);`))?.[1];
  assert.ok(decl, `${name} is declared`);
  return decl.trim();
}

/** The body of a `.cell.X { ... }` rule. */
function cellRule(className) {
  const rule = html.match(new RegExp(`\\.cell\\.${className} \\{([\\s\\S]*?)\\n\\s*\\}`))?.[1];
  assert.ok(rule, `page.html has the .cell.${className} rule`);
  return rule;
}

// The digit size scales with the board (container query unit), never a fixed size.
{
  const rule = html.match(/\n\s*\.cell \{([\s\S]*?)\n\s*\}/)?.[1];
  assert.ok(rule, "page.html has the .cell rule");
  assert.match(rule, /font-size:\s*[^;]*cqmin/, ".cell font-size uses a container query unit");
  assert.doesNotMatch(rule, /font-size:\s*clamp/, ".cell font-size has no fixed ceiling that would break the digit/cell proportion");
}

// Given is distinguished by foreground only: no given background, no extra weight.
{
  assert.ok(!/--given-bg\s*:/.test(html), "no --given-bg variable remains");
  const given = cellRule("given");
  assert.ok(!/background\s*:/.test(given), ".cell.given sets no background");
  assert.ok(!/font-weight\s*:/.test(given), ".cell.given sets no font-weight");
}

// Conflict is background-only: it must not repaint the digit.
{
  const rule = cellRule("conflict");
  assert.ok(/background\s*:\s*var\(--conflict-bg\)/.test(rule), ".cell.conflict sets the conflict background");
  assert.ok(!/color\s*:/.test(rule), ".cell.conflict sets no color");
  assert.ok(!/--conflict-fg\s*:/.test(html), "no --conflict-fg variable remains");
}

// Dark mode: givens light grey below full white, player light blue.
{
  const dark = themeBlock(":root");
  const given = varValue(dark, "given-fg");
  const player = varValue(dark, "player-fg");
  assert.notEqual(given, player, "dark given and player foregrounds differ");
  assert.equal(varValue(dark, "given-fg-lit"), "#ffffff", "dark lit givens are full white");
}

// Light mode: givens dark grey below full black, player medium dark blue.
{
  const light = themeBlock('\\[data-theme="light"\\]');
  const given = varValue(light, "given-fg");
  const player = varValue(light, "player-fg");
  assert.equal(given, "#262a33", "light givens rest below full black");
  assert.equal(varValue(light, "given-fg-lit"), "#000000", "light lit givens are full black");
  assert.notEqual(given, player, "light given and player foregrounds differ");
}

// Pencil marks get their own foreground variable, dimmer than the given color, so a
// mark never reads as a committed fill digit.
{
  const marksRule = html.match(/\n\s*\.marks \{([\s\S]*?)\n\s*\}/)?.[1];
  assert.ok(marksRule, "page.html has the .marks rule");
  assert.match(marksRule, /color:\s*var\(--mark-fg\)/, ".marks uses its own --mark-fg variable");
  assert.doesNotMatch(marksRule, /color:\s*var\(--player-fg\)/, ".marks does not reuse the player fill color");
  for (const selector of [":root", '\\[data-theme="light"\\]']) {
    const block = themeBlock(selector);
    const mark = varValue(block, "mark-fg");
    const given = varValue(block, "given-fg");
    assert.notEqual(mark, given, `${selector} --mark-fg differs from --given-fg`);
  }
}

// The dead-fill mark follows the Color Blind setting: its stroke is a theme variable, every theme
// defines it, and each Color Blind block overrides it with a colour that is not the standard red.
{
  const rule = html.match(/\.cell\.dead::after \{([\s\S]*?)\n\s*\}/)?.[1];
  assert.ok(rule, "page.html has the .cell.dead::after rule");
  assert.match(rule, /var\(--dead-stroke\)/, "the dead-fill stroke reads --dead-stroke");
  // `to bottom right` paints a stripe rising from the lower left to the upper right (checked in a browser).
  assert.match(rule, /linear-gradient\(to bottom right,/, "the dead-fill stroke is the rising diagonal");
  assert.match(rule, /var\(--dead-half-width\)/, "the stroke's thickness is the named variable");
  assert.doesNotMatch(rule, /#[0-9a-fA-F]{3,8}\b|rgb\(/, "the dead-fill stroke carries no literal colour");
  const colorBlind = {
    dark: html.match(/:root\[data-color-blind="on"\]:not\(\[data-theme="light"\]\) \{([\s\S]*?)\n\s*\}/)?.[1],
    light: html.match(/:root\[data-color-blind="on"\]\[data-theme="light"\] \{([\s\S]*?)\n\s*\}/)?.[1],
  };
  const standard = { dark: themeBlock(":root"), light: themeBlock('\\[data-theme="light"\\]') };
  for (const theme of ["dark", "light"]) {
    assert.ok(colorBlind[theme], `page.html has the ${theme} Color Blind block`);
    const plain = varValue(standard[theme], "dead-stroke");
    const blind = varValue(colorBlind[theme], "dead-stroke");
    assert.notEqual(blind, plain, `${theme} Color Blind overrides --dead-stroke`);
    assert.notEqual(blind, varValue(colorBlind[theme], "conflict-bg"), `${theme} --dead-stroke differs from the conflict colour`);
  }
}
