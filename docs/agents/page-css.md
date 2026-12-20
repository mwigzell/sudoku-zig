# Editing the page CSS (`src/wasm/artifacts/page.html`)

How the layout CSS is built and how to change it safely. Vocabulary (shades A,M,F,B,C,D,P,E) is in `docs/layout-shades.md`.

## Structure
- One file: `<style>` block, then an inline board-size `<script>`, then the module script. Portrait rules first, then
  the one phone query (short side under 500px; the base rules are the tablet defaults it overrides), then `@media (orientation: landscape)` **last** so it overrides portrait.
- Landscape: `#app` becomes a grid; `#game-shell` and `#play-area` use `display: contents`. Columns: F, board, F (the
  separator), pad column, F. Rows: F, menubar, board/pad, F, status bar, F. The board is column 2 (rows 2-3), the menubar
  column 4 row 2, the pad column 4 row 3 (3 cols x `--pad-rows` 5), the status bar below.
- **One phone query**, the only place a phone is detected: `(orientation: portrait) and (max-width: 499.98px), (orientation:
  landscape) and (max-height: 499.98px)`. The base rules are the tablet defaults; this block overrides them. Do not repeat
  the detection in another rule: set a variable in this block and let the rule read it. The gate has one constant for it
  (`TABLET_MIN_SHORT_SIDE_PX`, 500). A test in `src/web_host/mod.zig` pins the query's text.
- **Phone vs tablet:** the phone block zeroes `--f-side-ratio`, `--f-h-ratio`, `--f-v-ratio` and the page margins, sets
  `--f-mid-ratio` to 0.15 (the landscape separator) and `--plate-bg` to `var(--page-bg)`, so F looks like the window.
  The one nested portrait rule in the block is the `.menu-trigger` padding (portrait phone only).
- Everything scales from `--board-size`, set by the inline script (`contentSize()`, `boardForWidth()`, `landscape`
  matchMedia). In landscape the room is `contentSize(document.body).height` minus box padding and status bar.

## Variables to change (not literals)
- Pad: `--pad-row-ratio` 0.103, `--pad-gap-ratio` 0.0163, `--pad-row-live`, `--pad-gap-live`, `--pad-space`.
- Pad font: `--pad-font` = `max(1rem, board * 0.0464)` portrait, `* 0.056` landscape. Menu titles and dropdown items use it too.
  "Region" clips at 0.7 of the board digit size on a 360px phone; keep portrait at 0.58.
- Landscape width: `--pad-width-ratio` 0.7 (right column = 0.7 x board). The box is `fit-content` wide (its columns) and
  centred; there is no aspect ratio or cap, the window's extra width is A.
- Floors: `--board-floor` (0 in compact and landscape), `--board-min`. Compact zeroes `--page-inset`, `--game-margin`,
  `--board-floor`; `--shell-gutter-x` 0.5rem.
- F: `--f-outer-ratio` 0.03 of the board, and `--f-side-ratio`, `--f-h-ratio`, `--f-mid-ratio`, `--f-v-ratio` start from it.
  The landscape px values (`--f-h`, `--f-mid`, `--f-v`) are derived in the landscape block; `boardForWidth()` reads
  the ratios. Table in `docs/layout-shades.md` "F size".
- Pressed state: `--key-pressed-bg` (`--key-bg` mixed 85/15 toward `--page-fg`; tune the 85) paints `.play-pad-btn:active:not(:disabled)`. Background only: a mode-on key keeps its border and weight. Cells have no pressed look (they are not buttons). Gate: `pressed.test.mjs`.
- Menu title size: `--menu-title-scale` (set by `title_fit.js`, default 1) multiplies `--pad-font` in `.menu-trigger`.

## Menubar
- `#menu-toggle` (hamburger), `#menu-titles` (zero-width overlay strip holding the four `.menu` titles; they spill over the label
  and gear, which get `visibility: hidden` while `#menu-bar[data-expanded="true"]`), `#current-file-desktop` (centred label),
  `#settings-gear` (presses File > Settings). Logic: `src/wasm/menus/menu_bar.js`, `settings.js`, wired in `app_wire.js`.
- Drag-to-slide needs the mouse button held from the first press; hover alone never switched menus (not a regression).
  Drag-release is a rule (`AGENTS.md`); do not replace the menus with another layout (stack, sheet, dialog) for tablet and
  desktop. A vertical stack and a slide-out sheet were tried for phones and removed: both need panel positions the title
  row cannot give, and the sheet covered the hamburger so a tap opened it and closed it at once.
- In landscape, left-handed only (`html[data-handedness="left"]`, set by `src/wasm/menus/handedness.js` from core's Config),
  the menubar is in the right-hand column and the Edit, View and Help panels open leftwards from their title's right edge
  (File opens from its left). Right-handed (the default) the menubar is at the page's left and every panel opens rightwards.
- **Title fit** (`src/wasm/menus/title_fit.js`): the page script calls `fitMenuTitles` after every board fit. It shows the
  titles invisibly, measures how far the last title ends past the page's right edge, and steps `--menu-title-scale` down by
  5% (floor 0.5) until the row fits. Emulator landscape (592x336) settles near 0.6; 720x360 near 0.85; 853x384 stays 1. Right-handed the row has the whole page to its right, so it measures 0 and the scale stays 1.
- **System bars (Android):** the phone block sets `--system-bars-hidden: 1` in landscape (0 everywhere else). `theme.js`
  `syncSystemBarsHidden()` reads it after each layout fit and calls the bridge's `setSystemBarsHidden` only when it
  changes; `MainActivity` just hides or shows the status and navigation bars (a swipe from the edge shows them briefly).
  The activity never decides what a phone is. Device scenario: `aPhoneInLandscapeHidesTheSystemBars`.
- A new web module needs entries in `src/web_host/embed.zig`, `router.zig` and `mod.zig` (8 edits). The host serves only
  its list: a missing entry fails the page import, no boot-ready signal arrives, and the app shows its generic "update
  WebView" text, which hides the cause. Check the log for the file.
- `#menu-bar` has no min-width of its own; the portrait and landscape blocks set `min-width: 0`.
- The status bar has a 1px outline (`--status-outline`) on all four sides. Its height includes the 2px the outline takes
  (the gate fails by 2px without it at 720x360).

## Workflow
1. Edit with a node script or `edit` (unique strings; assert uniqueness). No `&#NNNN;` entities (standards gate): use literal chars.
2. Look before refining: static server `node scripts/shot-server.mjs [host-config.json]` (port 8765; default config
   `scripts/shot-hostcfg-right.json`, the stand-in for the host's startup endpoints; run it detached, stop it with `pkill -f "[s]hot-server.mjs"`),
   then agent browser at 360x720 and 720x360 (also 1600x500). Open the menu: press and release at the `#menu-toggle` center.
   Reference images (`docs/assets/layout-*.png`): run `scripts/reshoot-references.sh`. Per image it starts the server with that image's host config, shoots
   (headless `chromium --window-size=W,H --screenshot`), copies over the file in `docs/assets/` and stops the server. Each line
   at the top of the script gives its size and host config (`shot-hostcfg-left.json` for the `-left` images, `-right` for the rest);
   add a line there for a new image. Headless shots draw no scrollbar. For another theme add a config copy with the value set.
3. Tests: `node --test src/wasm/artifacts/shell_fit.test.mjs src/wasm/menus/` (needs wasm artifact built). Probe other sizes by
   copying `shell_fit.test.mjs` to `_probe.test.mjs`, patching `VIEWPORTS`, running, deleting it.
4. Gate: `zig build verify` before push; Android scenarios (`zig build android-test`) only at the branch push, not earlier.

## Known gaps (issue #184)
The status bar is two lines in portrait when the spare height covers the second line, otherwise one (`--status-lines`, set by `applyFSpare` from the spare measured as if the bar were one line, so the choice cannot flip back and forth); in landscape it is one line.
A longer message scrolls inside the bar (`overflow-y: auto`). The gate measures with desktop Chromium's font, which is wider than Android's:
widths it reports (for example the portrait View panel at 360px) have not been confirmed on a device, and the emulator and
the OnePlus show no portrait overflow. Portrait has F below the menubar, board, status bar and pad,
each the cap (`--f-outer-ratio` of the board) or a quarter of the spare height (`--f-spare`, measured from the laid-out page by `applyFSpare` in the page script, since CSS cannot know the pad's live height), whichever is smaller; a window
with no spare height gets 0. A phone sets `--f-menu-ratio` to 0, so it has no F below the menubar.

## Game box (portrait) decisions
- `#app` is the box. It has no outline (owner, after seeing it on a device: the lines looked like the layout tool's). The pad keeps its own 1px outline (`--pad-outline`), a plain colour of its own like every element variable, so a settings UI can set it without moving another.
- Parts (menubar, board, status bar, pad) are exactly box-wide, with an F band between them (`--f-v`) and below the pad (the `#app` padding, also `--f-v`). F (`--plate-bg`) shows beside the board on a tablet, short side 500px and up (`--f-side-ratio`, owner wants the side gutters). A, F, P are three separate variables; the user may set them to the same colour or to three different ones.
- Compact keeps the 8px phone side gutter (`--shell-gutter-x`) as window background A beside the box. Owner: keep it; it may be used for accessibility later.
- "Play bar" = the pad (`#play-pad`).
- Static-server check: the agent browser serves a stale page on the first load after an edit; load twice (new query string) and verify with computed styles.
- Shade colours (`--plate-bg` F, `--pad-bg` P, the pad and box line colours) are placeholders chosen to make the lines and layers visible; the owner will pick the real ones deliberately later. Do not change them unasked.
