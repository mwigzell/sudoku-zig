# Editing the page CSS (`src/wasm/artifacts/page.html`)

How the layout CSS is built and how to change it safely. Vocabulary (shades A,M,F,B,C,D,P,E) is in `docs/layout-shades.md`.

## Structure
- One file: `<style>` block, then an inline board-size `<script>`, then the module script. Portrait rules first, then
  the one phone query (short side under 500px; the base rules are the tablet defaults it overrides), then `@media (orientation: landscape)` **last** so it overrides portrait.
- Landscape: `#app` becomes a grid; `#game-shell` and `#play-area` use `display: contents`. Board column 1 (rows 1-2),
  menubar column 2 row 1, pad column 2 row 2 (3 cols x `--pad-rows` 5), status bar spans row 3.
- Everything scales from `--board-size`, set by the inline script (`contentSize()`, `boardForWidth()`, `landscape`
  matchMedia). In landscape the room is `contentSize(document.body).height` minus box padding and status bar.

## Variables to change (not literals)
- Pad: `--pad-row-ratio` 0.103, `--pad-gap-ratio` 0.0163, `--pad-row-live`, `--pad-gap-live`, `--pad-space`.
- Pad font: `--pad-font` = `max(1rem, board * 0.0464)` portrait, `* 0.056` landscape. Menu titles and dropdown items use it too.
  "Region" clips at 0.7 of the board digit size on a 360px phone; keep portrait at 0.58.
- Landscape width: `--pad-width-ratio` 0.7 (right column = 0.7 x board). No aspect cap.
- Floors: `--board-floor` (0 in compact and landscape), `--board-min`. Compact zeroes `--page-inset`, `--game-margin`,
  `--pad-bottom`, `--board-floor`; `--shell-gutter-x` 0.5rem.
- Draft F sizes (doc only, no CSS yet): see `docs/layout-shades.md` "F size".

## Menubar
- `#menu-toggle` (hamburger), `#menu-titles` (zero-width overlay strip holding the four `.menu` titles; they spill over the label
  and gear, which get `visibility: hidden` while `#menu-bar[data-expanded="true"]`), `#current-file-desktop` (centred label),
  `#settings-gear` (presses File > Settings). Logic: `src/wasm/menus/menu_bar.js`, `settings.js`, wired in `app_wire.js`.
- Drag-to-slide needs the mouse button held from the first press; hover alone never switched menus (not a regression).
- `#menu-bar` has `min-width: var(--board-floor)`; may be redundant now.

## Workflow
1. Edit with a node script or `edit` (unique strings; assert uniqueness). No `&#NNNN;` entities (standards gate): use literal chars.
2. Look before refining: static server `node /tmp/serve.mjs` (port 8765, `/tmp/hostcfg.json`; not in repo, recreate if gone),
   then agent browser at 360x720 and 720x360 (also 1600x500). Open the menu: press and release at the `#menu-toggle` center.
3. Tests: `node --test src/wasm/artifacts/shell_fit.test.mjs src/wasm/menus/` (needs wasm artifact built). Probe other sizes by
   copying `shell_fit.test.mjs` to `_probe.test.mjs`, patching `VIEWPORTS`, running, deleting it.
4. Gate: `zig build verify` before push; Android scenarios (`zig build android-test`) only at the branch push, not earlier.

## Known gaps (issue #184)
The status bar is one line (`--status-lines: 1`) in both orientations; a longer message is cut off (not decided). Portrait has no
space between the menubar, board, status bar and pad (a three-gap split of the free height was tried and removed); the owner has
not chosen a fixed spacing. The portrait pad's last row still clips on the Android WebView below ~545px height.

## Game box (portrait) decisions
- `#app` is the box. It has no outline (owner, after seeing it on a device: the lines looked like the layout tool's). The pad keeps its own 1px outline.
- Parts (menubar, board, status bar, pad) are exactly box-wide and stacked with no gap. F (`--plate-bg`) shows beside the board on a tablet, short side 500px and up (`--f-side-ratio`, owner wants the side gutters). A, F, P are three distinct shades.
- Compact keeps the 8px phone side gutter (`--shell-gutter-x`) as window background A beside the box. Owner: keep it; it may be used for accessibility later.
- "Play bar" = the pad (`#play-pad`).
- Static-server check: the agent browser serves a stale page on the first load after an edit; load twice (new query string) and verify with computed styles.
- Shade colours (`--plate-bg` F, `--pad-bg` P, the pad and box line colours) are placeholders chosen to make the lines and layers visible; the owner will pick the real ones deliberately later. Do not change them unasked.
