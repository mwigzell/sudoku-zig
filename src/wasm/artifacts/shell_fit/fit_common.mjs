// The fit checks both orientations share: document scroll, regions visible, pad keys, menubar icons, scroll on demand.

import { EDGE_TOLERANCE_PX, REGION_SELECTORS } from "./measure.mjs";

/**
 * The menubar's hamburger and gear are drawn icons of one size: a missing one, or a pair that differ, is a failure.
 * @param {{ menu: { width: number, height: number } | null, gear: { width: number, height: number } | null }} icons
 * @returns {string[]} human-readable failures
 */
function menubarIconFailures(icons) {
  const { menu, gear } = icons;
  if (!menu || !gear) return [`the menubar icons are not both drawn as SVG (menu ${!!menu}, gear ${!!gear})`];
  if (Math.abs(menu.width - gear.width) > EDGE_TOLERANCE_PX || Math.abs(menu.height - gear.height) > EDGE_TOLERANCE_PX) {
    return [`the menubar icons differ in size (menu ${menu.width}x${menu.height}, gear ${gear.width}x${gear.height})`];
  }
  return [];
}

/**
 * The orientation-free part of the fit: the document does not scroll, every region is visible inside the viewport,
 * the pad is not clipped, the icons match.
 * @param {import("./measure.mjs").Layout} layout measured layout
 * @param {number} scrollY document scroll offset after a downward scroll
 * @param {(selector: string) => string[]} [regionExtras] orientation-specific failures for one region, reported
 *   before that region's own visibility checks
 * @returns {string[]} human-readable failures
 */
export function sharedFitFailures(layout, scrollY, regionExtras = () => []) {
  const failures = [];
  const { innerWidth, innerHeight } = layout;
  if (layout.scrollHeight > innerHeight + EDGE_TOLERANCE_PX) {
    failures.push(`document scrolls vertically (scrollHeight ${layout.scrollHeight} > innerHeight ${innerHeight})`);
  }
  if (layout.scrollWidth > innerWidth + EDGE_TOLERANCE_PX) {
    failures.push(`document scrolls horizontally (scrollWidth ${layout.scrollWidth} > innerWidth ${innerWidth})`);
  }
  for (const selector of REGION_SELECTORS) {
    failures.push(...regionExtras(selector));
    const rect = layout.regions[selector];
    if (!rect) {
      failures.push(`${selector} is missing from the page`);
      continue;
    }
    if (rect.height <= 0 || rect.width <= 0) {
      failures.push(`${selector} has no rendered size (${rect.width}x${rect.height})`);
      continue;
    }
    if (rect.top < -EDGE_TOLERANCE_PX) failures.push(`${selector} starts above the viewport (top ${rect.top})`);
    if (rect.bottom > innerHeight + EDGE_TOLERANCE_PX) {
      failures.push(`${selector} runs past the viewport bottom (bottom ${rect.bottom} > ${innerHeight})`);
    }
    if (rect.left < -EDGE_TOLERANCE_PX) failures.push(`${selector} starts left of the viewport (left ${rect.left})`);
    if (rect.right > innerWidth + EDGE_TOLERANCE_PX) {
      failures.push(`${selector} runs past the viewport right (right ${rect.right} > ${innerWidth})`);
    }
  }
  if (layout.padOverflow > EDGE_TOLERANCE_PX) {
    failures.push(`the pad's keys hang ${layout.padOverflow.toFixed(1)}px below the pad's box: its last row is clipped`);
  }
  failures.push(...menubarIconFailures(layout.icons));
  if (scrollY !== 0) failures.push(`document scrolls on demand (scrollY ${scrollY} after scrollTo(0, 40))`);
  return failures;
}
