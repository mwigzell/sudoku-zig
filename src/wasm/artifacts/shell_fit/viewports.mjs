// The viewports the shell must fit, the gate sizes, and the orientation / phone facts derived from a viewport.

/** The one gate size for menus, dialogs and the key text: the smallest landscape window. */
export const LANDSCAPE_FLOOR = { width: 720, height: 360, label: "landscape floor" };

/** The smallest portrait window (ADR-0027): the portrait menu and dialog check measures at this size. */
export const PORTRAIT_FLOOR = { width: 360, height: 720, label: "portrait floor" };

/** Two platform Help rows, as Android lists them, so the gate measures Help with its longest content. */
export const PLATFORM_ROWS = [
  { id: "gate-rate", label: "Rate Me" },
  { id: "gate-share", label: "Share Me" },
];

/** Android's largest font size setting as a share of the default; the gate scales the root font by it. */
export const ANDROID_LARGEST_FONT_SCALE = 1.3;

/** Viewports the shell must fit, in CSS pixels. `bands` (portrait only) is what the F bands must be: the cap when the
 *  window has room for it, some (non-zero, under the cap) when it has less, none when it has none. `fontScale` scales the root font. `device` is the Agent_API_30 emulator's page: 720x1280 at dpr 2,
 *  less 24px for the status bar and 48px for the navigation bar. */
export const VIEWPORTS = [
  { width: 360, height: 720, label: "smallest supported", bands: "cap" },
  { width: 393, height: 560, label: "small phone", bands: "none" },
  { width: 360, height: 568, label: "device", bands: "none" },
  { width: 360, height: 568, label: "device, largest Android font size", bands: "none", fontScale: ANDROID_LARGEST_FONT_SCALE },
  { width: 360, height: 590, label: "just under 600" },
  { width: 393, height: 700, label: "tall phone", bands: "cap" },
  { width: 600, height: 900, label: "small tablet", bands: "some" },
  { width: 720, height: 1280, label: "large", bands: "cap" },
  { width: 1280, height: 800, label: "desktop" },
  LANDSCAPE_FLOOR,
  { width: 720, height: 520, label: "landscape tablet" },
  { width: 1600, height: 500, label: "wide landscape, capped" },
];

/** Phone detection, as in the page's one phone media query: a window whose short side is under this is a phone. */
export const TABLET_MIN_SHORT_SIDE_PX = 500;

/** An F band on a tablet as a fraction of the board (--f-outer-ratio in the page's CSS). */
export const F_PER_BOARD = 0.03;

/** The thin F a phone keeps above and below the game, as a fraction of the board (--f-edge-ratio in the page's CSS). */
export const PHONE_EDGE_PER_BOARD = 0.01;

/**
 * Whether a window is landscape; a square window counts as portrait, as the page does.
 * @param {{ width: number, height: number }} viewport window size
 * @returns {boolean} true when wider than tall
 */
export function isLandscape(viewport) {
  return viewport.width > viewport.height;
}

/**
 * The viewport facts the page-state checks depend on.
 * @param {{ innerWidth: number, innerHeight: number }} layout measured layout
 * @returns {{ size: string, innerHeight: number, landscape: boolean, phone: boolean }} orientation and phone flags
 */
export function viewportKind(layout) {
  const { innerWidth, innerHeight } = layout;
  return {
    size: `${innerWidth}x${innerHeight}`,
    innerHeight,
    landscape: innerWidth > innerHeight,
    phone: Math.min(innerWidth, innerHeight) < TABLET_MIN_SHORT_SIDE_PX,
  };
}
